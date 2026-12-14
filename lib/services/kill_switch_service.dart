// lib/services/kill_switch_service.dart
//
// خدمة التحكم المركزي في أجهزة العمال (Remote Kill Switch)
//
// المسؤوليات:
//   1. startListening() — يستمع لتغييرات سجل العامل الحالي في Supabase Realtime
//      ويُشغّل الطرد القسري عند اكتشاف فك الارتباط من الـ Admin.
//   2. stopListening() — يُغلق القناة عند تسجيل الخروج.
//   3. unlinkDevice(workerId) — للـ Admin: يُحدّث device_id=null و is_device_linked=false.
//   4. registerDevice(email, deviceId) — يُسجّل جهاز العامل في Supabase عند الربط.
//
// الاستخدام:
//   - بدء الاستماع: KillSwitchService.instance.startListening(...)
//   - إيقافه:       KillSwitchService.instance.stopListening()
//   - فك الارتباط:  KillSwitchService.instance.unlinkDevice(workerId)

import 'dart:async';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smart_sheet/services/safe_secure_storage.dart';
import 'package:smart_sheet/utils/device_manager.dart';
import 'package:smart_sheet/services/push_notification_service.dart';
import 'dart:io';
import 'package:path_provider/path_provider.dart';
import 'package:path/path.dart' as p;
import 'package:smart_sheet/utils/permission_helper.dart';
import 'package:smart_sheet/services/sync_service.dart';
import 'package:smart_sheet/utils/ui_utils.dart';
import 'package:flutter/material.dart';
import 'package:smart_sheet/models/worker_model.dart';
import 'package:smart_sheet/models/worker_action_model.dart';
import 'package:smart_sheet/models/flexo_production_report.dart';
import 'package:smart_sheet/models/die_cutting_production_report.dart';
import 'package:smart_sheet/models/maintenance_record_model.dart';
import 'package:smart_sheet/models/store_entry_model.dart';
import 'package:smart_sheet/models/live_session.dart';
import 'package:smart_sheet/models/flexo_machine.dart';
import 'package:smart_sheet/models/die_cutting_form.dart';
import 'package:smart_sheet/models/finished_product_model.dart';
import 'package:smart_sheet/models/day_schedule.dart';

class KillSwitchService {
  // ─── Singleton ─────────────────────────────────────────────────────────────
  static final KillSwitchService instance = KillSwitchService._internal();
  KillSwitchService._internal();

  // ─── حقول داخلية ───────────────────────────────────────────────────────────
  final SupabaseClient _supabase = Supabase.instance.client;
  static const _storage = SafeSecureStorage();

  RealtimeChannel? _workerChannel;
  RealtimeChannel? _factoryChannel;
  RealtimeChannel? _profileChannel;

  // Callback يُستدعى عند اكتشاف الطرد القسري مع سبب الطرد (يُمرَّر من main.dart)
  Function(String message)? _onForcedLogout;

  // ==============================================================================
  // Public API
  // ==============================================================================

  /// بدء الاستماع لتغييرات جهاز العامل المحدد عبر Supabase Realtime.
  ///
  /// [workerId]        : معرّف سجل العامل في جدول workers
  /// [onForcedLogout]  : callback يُستدعى فور اكتشاف فك الارتباط
  Future<void> startListening({
    required String factoryId,
    String? workerId,
    required Function(String message) onForcedLogout,
  }) async {
    await stopListening(); // إغلاق أي قناة سابقة

    _onForcedLogout = onForcedLogout;

    debugPrint(
        '🔒 KillSwitch: بدء الاستماع | factoryId=$factoryId | workerId=$workerId');

    // 1. استماع لجدول المصانع (لكافة المستخدمين)
    _factoryChannel = _supabase
        .channel('kill_switch_factory_$factoryId')
        .onPostgresChanges(
          event: PostgresChangeEvent.update,
          schema: 'public',
          table: 'factories',
          filter: PostgresChangeFilter(
            type: PostgresChangeFilterType.eq,
            column: 'factory_id',
            value: factoryId,
          ),
          callback: _handleFactoryUpdate,
        )
        .subscribe();

    // 2. استماع لجدول العمال (للعمال المحددين فقط)
    if (workerId != null && workerId.isNotEmpty) {
      final localDeviceId = await DeviceManager.getDeviceId();
      _workerChannel = _supabase
          .channel('kill_switch_worker_$workerId')
          .onPostgresChanges(
            event: PostgresChangeEvent.update,
            schema: 'public',
            table: 'workers',
            filter: PostgresChangeFilter(
              type: PostgresChangeFilterType.eq,
              column: 'id',
              value: workerId,
            ),
            callback: (payload) {
              _handleWorkerUpdate(payload, localDeviceId);
            },
          )
          .subscribe();
    }

    // 3. استماع لجدول profiles (لحالة الإيقاف المؤقت وتغيير factory_id)
    //    الفلتر يستهدف صف المستخدم نفسه عبر id، مما يضمن وصول التحديث
    //    حتى لو تغير factory_id إلى null
    final userId = _supabase.auth.currentUser?.id;
    if (userId != null) {
      debugPrint('🔒 KillSwitch: بدء الاستماع على profiles | userId=$userId');
      _profileChannel = _supabase
          .channel('kill_switch_profile_$userId')
          .onPostgresChanges(
            event: PostgresChangeEvent.update,
            schema: 'public',
            table: 'profiles',
            filter: PostgresChangeFilter(
              type: PostgresChangeFilterType.eq,
              column: 'id',
              value: userId,
            ),
            callback: (payload) async {
              debugPrint('📡 KillSwitch (Profile): حدث UPDATE على profiles');
              final newStatus = payload.newRecord['status'];
              final newFactoryId = payload.newRecord['factory_id'];
              final newRole = payload.newRecord['role'];
              final oldFactoryId = payload.oldRecord['factory_id'];
              final oldRole = payload.oldRecord['role'];

              debugPrint('  - newStatus: $newStatus');
              debugPrint(
                  '  - newFactoryId: $newFactoryId (old: $oldFactoryId)');
              debugPrint('  - newRole: $newRole (old: $oldRole)');

              // طرد عند تغيير factory_id إلى null (المدير تم استبداله)
              if (newFactoryId == null && oldFactoryId != null) {
                debugPrint(
                    '🚨 KillSwitch (Profile): شرط طرد المدير القديم محقق! factory_id: $oldFactoryId → null');
                await forceLogoutForOldManager(
                  reason: 'تم تغيير مدير المصنع. يرجى تسجيل الدخول مجدداً.',
                );
                return;
              }

              // طرد عند تغيير الدور من admin إلى employee
              if (newRole == 'employee' && oldRole == 'admin') {
                debugPrint(
                    '🚨 KillSwitch (Profile): شرط سحب صلاحيات المدير محقق! role: admin → employee');
                await forceLogoutForOldManager(
                  reason: 'تم سحب صلاحيات المدير. يرجى التواصل مع الإدارة.',
                );
                return;
              }

              if (newStatus == 'suspended') {
                debugPrint(
                    '🚨 KillSwitch (Profile): تم إيقاف الحساب مؤقتاً! سحب الصلاحيات...');
                PermissionHelper.isSuspended = true;
                await _storage.write(key: 'is_suspended', value: 'true');
                // لا نطرده قسرياً، بل نكتفي بسحب الصلاحيات
                UIUtils.showInfoSnackBar(
                    message: 'تم إيقاف حسابك مؤقتاً وسحب الصلاحيات.',
                    backgroundColor: Colors.red);
              } else if (newStatus == 'active') {
                debugPrint(
                    '✅ KillSwitch (Profile): تم تفعيل الحساب! إعادة المزامنة...');
                PermissionHelper.isSuspended = false;
                await _storage.write(key: 'is_suspended', value: 'false');
                await SyncService.instance.initialize();
                UIUtils.showInfoSnackBar(
                    message: 'تم تفعيل حسابك بنجاح!',
                    backgroundColor: Colors.green);
              }
            },
          )
          .subscribe();
    }
  }

  /// إيقاف الاستماع وإغلاق القناة.
  Future<void> stopListening({bool clearCallback = true}) async {
    if (_workerChannel != null) {
      try {
        await _supabase.removeChannel(_workerChannel!);
      } catch (_) {}
      _workerChannel = null;
    }
    if (_factoryChannel != null) {
      try {
        await _supabase.removeChannel(_factoryChannel!);
      } catch (_) {}
      _factoryChannel = null;
    }
    if (_profileChannel != null) {
      try {
        await _supabase.removeChannel(_profileChannel!);
      } catch (_) {}
      _profileChannel = null;
    }
    debugPrint('🔒 KillSwitch: تم إغلاق قنوات المراقبة');

    if (clearCallback) {
      _onForcedLogout = null;
    }
  }

  /// للـ Admin: فك ارتباط جهاز العامل عن بُعد.
  ///
  /// يُعيِّن device_id = null و is_device_linked = false في Supabase سواء عبر id أو email.
  Future<void> unlinkDevice(String workerId, {String? email}) async {
    debugPrint(
        '🔓 KillSwitch: فك ارتباط الجهاز للعامل $workerId (email: $email)');
    try {
      await _supabase.from('workers').update({
        'device_id': null,
        'is_device_linked': false,
      }).eq('id', workerId);
    } catch (e) {
      debugPrint('⚠️ KillSwitch.unlinkDevice by id failed: $e');
    }
    if (email != null && email.isNotEmpty) {
      try {
        await _supabase.from('workers').update({
          'device_id': null,
          'is_device_linked': false,
        }).eq('email', email);
      } catch (e) {
        debugPrint('⚠️ KillSwitch.unlinkDevice by email failed: $e');
      }
    }
    try {
      await _supabase.from('profiles').update({
        'factory_id': null,
      }).eq('id', workerId);
    } catch (e) {
      debugPrint('⚠️ KillSwitch profiles clear by id: $e');
    }
    debugPrint('✅ KillSwitch: تم فك الارتباط بنجاح للعامل $workerId');
  }

  /// تسجيل جهاز العامل عند الربط الأول بالمصنع.
  ///
  /// يُعيِّن device_id و is_device_linked = true في سجل العامل المحدَّد بـ email.
  ///
  /// [joinRequestCode] = كود طلب الانضمام (إن وُجد). عند توفره يكون الربط
  /// خادميًا فقط عبر RPC `link_approved_worker_device` (SECURITY DEFINER)
  /// الذي يربط الجهاز فقط إذا وُجد طلب انضمام معتمد مطابق لهوية الجلسة
  /// الحالية — وبدون أي fallback للتحديث المباشر، لأن التحديث المباشر
  /// بمعرفة البريد وحده يسمح لأي مجهول بانتحال ربط أي عامل.
  /// يُرجع true فقط عند ثبوت الربط، وfalse عند أي فشل.
  Future<bool> registerDevice({
    required String email,
    required String factoryId,
    String? joinRequestCode,
  }) async {
    try {
      final deviceId = await DeviceManager.getDeviceId();
      debugPrint(
          '📱 KillSwitch.registerDevice: بدء | email=$email | factory=$factoryId | device=$deviceId | joinRequestCode=$joinRequestCode');

      // جلب FCM Token لحفظه مع معرّف الجهاز
      final fcmToken = await PushNotificationService.getToken();
      debugPrint(
          '📱 KillSwitch.registerDevice: fcmToken=${(fcmToken != null && fcmToken.isNotEmpty) ? "present" : "null/empty"}');

      // ─── 1) محاولة الربط عبر RPC link_approved_worker_device ─────────────
      // تتطلب كود طلب الانضمام المعتمد + هوية الجهاز (device-<id>@...).
      // أي فشل (دالة غير منشأة / خطأ شبكة / لا طلب مطابق) → fallback للتحديث
      // المباشر أدناه دون كسر أي مسار قائم.
      final code = joinRequestCode?.trim() ?? '';
      if (code.isNotEmpty) {
        debugPrint(
            '🔗 KillSwitch.registerDevice: محاولة RPC link_approved_worker_device | code=$code');
        try {
          final rpcResult = await _supabase.rpc(
            'link_approved_worker_device',
            params: {
              'p_code': code,
              'p_factory_id': factoryId,
              'p_worker_email': email,
              'p_device_id': deviceId,
            },
          );
          final linkedViaRpc = rpcResult == true;
          debugPrint(
              '🔗 KillSwitch.registerDevice: RPC link_approved_worker_device → $linkedViaRpc (raw=$rpcResult)');

          if (linkedViaRpc) {
            // ✅ الربط تم عبر الدالة — نحدّث fcm_token فقط (best-effort)
            // لأن الدالة لا تشمل الحقل، ثم نحفظ linked_worker_id ونخرج.
            try {
              if (fcmToken != null && fcmToken.isNotEmpty) {
                await _supabase.from('workers').update({
                  'fcm_token': fcmToken,
                }).eq('email', email);
              }
            } catch (e) {
              debugPrint(
                  '⚠️ KillSwitch.registerDevice: فشل تحديث fcm_token بعد RPC: $e');
            }
            try {
              final workerRes = await _supabase
                  .from('workers')
                  .select('id')
                  .eq('email', email)
                  .maybeSingle();
              final workerId = workerRes?['id']?.toString();
              if (workerId != null && workerId.isNotEmpty) {
                await _storage.write(key: 'linked_worker_id', value: workerId);
              }
            } catch (e) {
              debugPrint(
                  '⚠️ KillSwitch.registerDevice: فشل قراءة worker_id بعد RPC: $e');
            }
            debugPrint(
                '✅ KillSwitch.registerDevice: تم ربط الجهاز عبر RPC link_approved_worker_device | email=$email | device=$deviceId');
            return true;
          }
          // لا طلب معتمد مطابق / هوية غير صالحة / استهلاك سابق —
          // بلا أي تحديث مباشر وبلا نجاح وهمي.
          debugPrint(
              '⛔ KillSwitch.registerDevice: RPC رفض الربط — إيقاف دون fallback');
          return false;
        } catch (rpcError) {
          // الدالة غير منشأة بعد في Supabase أو خطأ آخر → لا ربط.
          // (تطبيق Migration ‏20261214 مطلوب — انظر التقرير.)
          debugPrint(
              '⛔ KillSwitch.registerDevice: RPC link_approved_worker_device غير متاح — لا fallback | error=$rpcError');
          return false;
        }
      }

      // ─── 2) بلا كود طلب: مسار الحسابات المسجلة (linkToFactory) ────
      // المستخدم مسجل بجلسة حقيقية والـ UPDATE مقيد بـ RLS على سجله.
      debugPrint(
          '📤 KillSwitch.registerDevice: التحديث المباشر: UPDATE workers SET device_id=$deviceId, is_device_linked=true WHERE email=$email');
      await _supabase.from('workers').update({
        'device_id': deviceId,
        'is_device_linked': true,
        if (fcmToken != null && fcmToken.isNotEmpty) 'fcm_token': fcmToken,
      }).eq('email', email);
      debugPrint(
          '📤 KillSwitch.registerDevice: تم إرسال UPDATE لـ workers (email=$email) دون استثناء');

      // ✅ تحقق سحابي فوري: هل طُبّق الربط فعلاً على سجل العامل؟
      // UPDATE بدون select لا يكشف حالة "0 صفوف متأثرة" — نعيد قراءة السجل
      // ونسجّل القيم الفعلية لكشف فشل RLS أو عدم تطابق البريد.
      final workerRes = await _supabase
          .from('workers')
          .select('id, device_id, is_device_linked')
          .eq('email', email)
          .maybeSingle();

      if (workerRes != null && workerRes['id'] != null) {
        // حفظ معرّف العامل محلياً للرجوع إليه لاحقاً بدون استعلام إضافي
        await _storage.write(
            key: 'linked_worker_id', value: workerRes['id'].toString());

        final cloudLinked = workerRes['is_device_linked'] == true;
        final cloudDeviceId = workerRes['device_id']?.toString();
        final deviceMatches = cloudDeviceId == deviceId;
        if (cloudLinked && deviceMatches) {
          debugPrint(
              '✅ KillSwitch.registerDevice: تم تسجيل الجهاز سحابياً بنجاح | worker_id=${workerRes['id']} | device_id=$deviceId | is_device_linked=true');
          return true;
        } else {
          debugPrint(
              '⚠️ KillSwitch.registerDevice: سجل العامل موجود لكن الربط السحابي غير مكتمل | worker_id=${workerRes['id']} | device_id=$cloudDeviceId (expected=$deviceId) | is_device_linked=$cloudLinked — غالباً RLS منع UPDATE أو لم تُطبَّق بعد');
          return false;
        }
      } else {
        debugPrint(
            '❌ KillSwitch.registerDevice: UPDATE أُرسل لكن لا يوجد سجل workers قابل للقراءة بالـ email=$email في المصنع $factoryId — غالباً RLS منع القراءة/الكتابة بدون جلسة');
        return false;
      }
    } catch (e) {
      debugPrint(
          '❌ KillSwitch.registerDevice: فشل كامل | email=$email | factory=$factoryId | error=$e');
      return false;
    }
  }

  /// قراءة معرّف العامل المحفوظ محلياً (بعد الربط الأول).
  Future<String?> getLinkedWorkerId() async {
    return await _storage.read(key: 'linked_worker_id');
  }

  /// مسح معرّف العامل المحلي عند تسجيل الخروج أو فك الارتباط.
  Future<void> clearLinkedWorkerId() async {
    await _storage.delete(key: 'linked_worker_id');
  }

  /// فحص مباشر لحالة ارتباط الجهاز من Supabase (عند بدء أو استئناف التطبيق).
  Future<bool> checkAndEnforceKillSwitch(
      {Function(String)? onForcedLogout}) async {
    try {
      final user = _supabase.auth.currentUser;
      String? factoryId;

      if (user == null) {
        // جهاز عامل غير مسجل دخول — الربط على مستوى الجهاز فقط:
        // نفحص فقط إذا كان الجهاز مرتبطاً فعلاً (factory_id + linked_worker_id/email)
        factoryId = await _storage.read(key: 'factory_id');
        final linkedWorkerId = await getLinkedWorkerId();
        final linkedEmail = await _storage.read(key: 'linked_worker_email');
        final hasLocalLink = (factoryId != null && factoryId.isNotEmpty) ||
            (linkedWorkerId != null && linkedWorkerId.isNotEmpty) ||
            (linkedEmail != null && linkedEmail.isNotEmpty);
        if (!hasLocalLink) {
          debugPrint('⏭️ KillSwitch: لا يوجد مستخدم مسجل دخول في Auth.');
          return false;
        }
        debugPrint(
            '📱 KillSwitch: فحص جهاز مرتبط دون حساب (factory=$factoryId | worker=$linkedWorkerId | email=$linkedEmail)');

        // ✅ الجهاز غير المسجل لا يملك جلسة Auth — لا يجوز فحص factories.status
        // عبر RLS لأنه قد يُرجع PGRST116 (حجب) ويُفسَّر خطأً كمصنع موقوف
        // فيُطرد الجهاز زوراً بعد كل Hot Restart.
        // بدلًا من ذلك: فحص أفضل جهد لسجل العامل نفسه — نطرد فقط إذا ثبت
        // أن الإدارة فكّت الارتباط صراحةً (is_device_linked = false)، ونتجاهل
        // أي خطأ شبكة/RLS دون طرد.
        try {
          Map<String, dynamic>? workerRecord;
          if (linkedWorkerId != null && linkedWorkerId.isNotEmpty) {
            workerRecord = await _supabase
                .from('workers')
                .select('id, is_device_linked, device_id')
                .eq('id', linkedWorkerId)
                .maybeSingle();
          }
          if (workerRecord == null &&
              linkedEmail != null &&
              linkedEmail.isNotEmpty) {
            workerRecord = await _supabase
                .from('workers')
                .select('id, is_device_linked, device_id')
                .eq('email', linkedEmail)
                .maybeSingle();
          }

          if (workerRecord != null) {
            final isLinked = workerRecord['is_device_linked'] as bool? ?? true;
            final remoteDeviceId = workerRecord['device_id']?.toString();
            final localDeviceId = await DeviceManager.getDeviceId();

            if (!isLinked) {
              debugPrint(
                  '🚨 KillSwitch: سجل العامل سحابياً is_device_linked=false — تنفيذ الطرد.');
              await forceLogout(
                  onForcedLogout: onForcedLogout,
                  reason: 'تم فك ارتباط الجهاز بواسطة الإدارة.');
              return true;
            }
            if (remoteDeviceId != null &&
                remoteDeviceId.isNotEmpty &&
                remoteDeviceId != localDeviceId) {
              final wid = workerRecord['id']?.toString() ?? linkedWorkerId;
              if (wid != null && wid.isNotEmpty) {
                try {
                  await _supabase
                      .from('workers')
                      .update({'device_id': localDeviceId}).eq('id', wid);
                  debugPrint(
                      '🔧 KillSwitch: إصلاح ذاتي لـ device_id على الجهاز غير المسجل.');
                } catch (e) {
                  debugPrint('⚠️ KillSwitch: فشل الإصلاح الذاتي: $e');
                }
              }
            }
            debugPrint(
                '✅ KillSwitch: سجل العامل سحابياً مرتبط (device_id=$remoteDeviceId | is_device_linked=$isLinked)');
          } else {
            debugPrint(
                'ℹ️ KillSwitch: تعذّرت قراءة سجل العامل بدون جلسة (RLS/شبكة) — الاستمرار بالربط المحلي دون طرد.');
          }
        } catch (e) {
          debugPrint(
              '⚠️ KillSwitch: فحص سجل العامل للجهاز غير المسجل فشل (لا طرد): $e');
        }
        return false;
      } else {
        // 1. حماية السوبر آدمن
        if (user.email == 'mohamedabdo9999933@gmail.com') {
          debugPrint('⏭️ KillSwitch: تخطي الفحص لحساب Super Admin.');
          return false;
        }

        // 2. جلب factory_id من profiles باستخدام single() الإجبارية
        try {
          debugPrint('⏳ KillSwitch: جاري فحص جدول profiles...');
          final profileData = await _supabase
              .from('profiles')
              .select('factory_id, status')
              .eq('id', user.id)
              .single();

          if (profileData['status'] == 'suspended') {
            debugPrint(
                '🚨 KillSwitch: تم إيقاف الحساب مؤقتاً من قبل الإدارة. (سحب الصلاحيات فقط)');
            PermissionHelper.isSuspended = true;
            await _storage.write(key: 'is_suspended', value: 'true');
            // لا نستدعي forceLogout هنا، نريده أن يبقى مسجلاً للدخول ولكن بدون صلاحيات
          } else {
            PermissionHelper.isSuspended = false;
            await _storage.write(key: 'is_suspended', value: 'false');
          }

          factoryId = profileData['factory_id'] as String?;
          debugPrint('✅ KillSwitch: تم العثور على factory_id: $factoryId');
        } on PostgrestException catch (e) {
          // جهاز عامل مجهول لم تُنشأ عضويته بعد (قبل إتمام الربط
          // الخادمي) — لا طرد؛ الربط نفسه هو من ينشئ الـ profile.
          if (user.appMetadata['provider'] == 'anonymous') {
            debugPrint(
                'ℹ️ KillSwitch: جهاز عامل مجهول بلا بروفايل بعد — لا طرد.');
            return false;
          }
          // PGRST116 يعني أن RLS منع القراءة = المصنع موقوف!
          if (e.code == 'PGRST116') {
            debugPrint(
                '🚨 KillSwitch: تم حجب البروفايل (RLS Block). المصنع موقوف!');
            await forceLogout(
                onForcedLogout: onForcedLogout,
                clearProfileFactoryId: false,
                reason: 'تم إيقاف اشتراك هذا المصنع. يرجى التواصل مع الإدارة.');
            return true;
          }
          debugPrint(
              '⚠️ KillSwitch: خطأ في الشبكة أو قاعدة البيانات: ${e.message}');
        }
      }

      // إذا لم يجد المصنع في السيرفر، نحاول جلبه من التخزين المحلي كخطة بديلة
      factoryId ??= await _storage.read(key: 'factory_id');

      if (factoryId == null) {
        debugPrint('⏭️ KillSwitch: غير ممكّن (غير مرتبط بمصنع).');
        return false;
      }

      // ─── فحص فك ارتباط العامل عند بدء التشغيل (جلسة مجهولة) ───────
      // المدير يفك الارتباط عبر workers.is_device_linked=false. الجهاز
      // ذو الجلسة المجهولة لا يمر بفرع user==null أعلاه، لذا نفحص سجل
      // العامل هنا صراحة حتى لا تستمر جلسة قديمة بالوصول بعد فك الارتباط.
      // أي خطأ شبكة/RLS يُتجاهل (لا طرد زائف).
      final storedRole = await _storage.read(key: 'user_role');
      if (storedRole == 'employee') {
        try {
          final linkedWorkerId = await getLinkedWorkerId();
          if (linkedWorkerId != null && linkedWorkerId.isNotEmpty) {
            final workerRecord = await _supabase
                .from('workers')
                .select('id, is_device_linked')
                .eq('id', linkedWorkerId)
                .maybeSingle();
            if (workerRecord != null &&
                workerRecord['is_device_linked'] == false) {
              debugPrint(
                  '🚨 KillSwitch: سجل العامل مفكوك الارتباط سحابياً — تنفيذ الطرد.');
              await forceLogout(
                  onForcedLogout: onForcedLogout,
                  clearProfileFactoryId: true,
                  reason: 'تم فك ارتباط الجهاز بواسطة الإدارة.');
              return true;
            }
          }
        } catch (e) {
          debugPrint('⚠️ KillSwitch: فحص فك ارتباط العامل فشل (لا طرد): $e');
        }
      }

      // 3. التأكد من حالة المصنع في جدول factories
      try {
        debugPrint('⏳ KillSwitch: جاري فحص حالة المصنع $factoryId...');
        final factoryRecord = await _supabase
            .from('factories')
            .select('status, manager_email')
            .eq('factory_id', factoryId)
            .single();

        if (factoryRecord['status'] == 'suspended') {
          debugPrint('🚨 KillSwitch: المصنع موقوف صراحة (status = suspended).');
          await forceLogout(
              onForcedLogout: onForcedLogout,
              clearProfileFactoryId: false,
              reason: 'تم إيقاف اشتراك هذا المصنع. يرجى التواصل مع الإدارة.');
          return true;
        }

        // 🚨 3.5. فحص تطابق مدير المصنع (manager_email) عند بدء التشغيل/Hot Restart
        //    إذا كان المستخدم الحالي لديه role=admin لكن بريده لا يطابق manager_email
        //    في المصنع، فهذا يعني أنه تم تغيير المدير ويجب طرده
        final managerEmail = factoryRecord['manager_email']?.toString();
        final currentUserEmail = user.email?.toString();
        final userRole = await _storage.read(key: 'user_role');

        if (userRole == 'admin' &&
            currentUserEmail != null &&
            managerEmail != null &&
            currentUserEmail.trim().toLowerCase() !=
                managerEmail.trim().toLowerCase()) {
          debugPrint(
              '🚨 KillSwitch: المستخدم الحالي لديه role=admin لكن بريده لا يطابق manager_email في المصنع! | currentUser=$currentUserEmail | managerEmail=$managerEmail');
          await forceLogoutForOldManager(
            onForcedLogout: onForcedLogout,
            reason: 'تم تغيير مدير المصنع. يرجى تسجيل الدخول مجدداً.',
          );
          return true;
        }
      } on PostgrestException catch (e) {
        if (e.code == 'PGRST116') {
          debugPrint('🚨 KillSwitch: تم حجب المصنع (RLS Block). المصنع موقوف!');
          await forceLogout(
              onForcedLogout: onForcedLogout,
              clearProfileFactoryId: false,
              reason: 'تم إيقاف اشتراك هذا المصنع. يرجى التواصل مع الإدارة.');
          return true;
        }
        debugPrint('⚠️ KillSwitch: خطأ في فحص المصنع: ${e.message}');
      }

      debugPrint('✅ KillSwitch: المصنع نشط والأمور طبيعية.');
      return false;
    } catch (e) {
      debugPrint('❌ KillSwitch خطأ عام: $e');
      return false;
    }
  }

  /// معالجة أي تحديث يصل من WorkersSync لجدول workers وتنفيذ الطرد فوراً إذا كان يخص هذا الجهاز.
  Future<void> handleRealtimeWorkerRecord(Map<String, dynamic> record,
      {Function(String)? onForcedLogout}) async {
    try {
      final userRole = await _storage.read(key: 'user_role');
      final factoryId = await _storage.read(key: 'factory_id');
      if (userRole == 'admin' || factoryId == null) return;

      final linkedWorkerId = await getLinkedWorkerId();
      final currentUserEmail = _supabase.auth.currentUser?.email;
      final recordId = record['id']?.toString();
      final recordEmail = record['email']?.toString();

      final matchesById = (linkedWorkerId != null &&
          linkedWorkerId.isNotEmpty &&
          recordId == linkedWorkerId);
      final matchesByEmail = (currentUserEmail != null &&
          currentUserEmail.isNotEmpty &&
          recordEmail != null &&
          recordEmail.trim().toLowerCase() ==
              currentUserEmail.trim().toLowerCase());

      if (!matchesById && !matchesByEmail) return;

      if (linkedWorkerId == null && recordId != null) {
        await _storage.write(key: 'linked_worker_id', value: recordId);
      }

      final bool isLinked = record['is_device_linked'] as bool? ?? true;
      final String? remoteDeviceId = record['device_id']?.toString();
      final localDeviceId = await DeviceManager.getDeviceId();

      // ✅ إصلاح: التمييز بين تحديث الصلاحيات وفك الارتباط الحقيقي
      //
      // حالة الطرد الشرعي:
      //   1. is_device_linked = false  → الأدمن فكّ الارتباط صراحةً
      //   2. device_id موجود ومختلف عن الجهاز الحالي → نُقل لجهاز آخر
      //
      // حالة التحديث الآمن (صلاحيات):
      //   - is_device_linked = true (أو null لم يُرسل) + device_id = null أو مطابق → لا طرد
      //
      // ⚠️ device_id = null مع is_device_linked = true يعني أن الأدمن عدّل الصلاحيات
      // دون إرسال حقل device_id (أرسل فقط can_add, can_edit, ...etc) → لا طرد!
      final bool isExplicitUnlink = !isLinked;
      final bool isDeviceHijacked = (remoteDeviceId != null &&
          remoteDeviceId.isNotEmpty &&
          remoteDeviceId != localDeviceId);

      if (isExplicitUnlink) {
        debugPrint(
            '🚨 KillSwitch: الإدارة قامت بفك ارتباط الجهاز صراحةً! تنفيذ الطرد القسري...');
        await forceLogout(
            onForcedLogout: onForcedLogout,
            reason: 'تم فك ارتباط الجهاز بواسطة الإدارة.');
      } else if (isDeviceHijacked) {
        debugPrint(
            '🔧 KillSwitch: اكتشاف تعارض في الـ device_id من Realtime. جاري الإصلاح الذاتي (Self-Healing)...');
        try {
          if (recordId != null) {
            await _supabase
                .from('workers')
                .update({'device_id': localDeviceId}).eq('id', recordId);
            debugPrint(
                '✅ KillSwitch: تم الإصلاح الذاتي وتحديث device_id في السحابة.');
          }
        } catch (e) {
          debugPrint('⚠️ KillSwitch: فشل الإصلاح الذاتي: $e');
        }
      } else {
        // ✅ تحديث آمن للصلاحيات — لا داعي للطرد
        debugPrint('ℹ️ KillSwitch: تحديث صلاحيات آمن للعامل — لا طرد.');
        debugPrint(
            '  is_device_linked=$isLinked | remote=${remoteDeviceId ?? "(لم يُرسل)"} | local=$localDeviceId');
      }
    } catch (e) {
      debugPrint('⚠️ KillSwitch.handleRealtimeWorkerRecord: $e');
    }
  }

  // ==============================================================================
  // Private: معالجة تغييرات Realtime
  // ==============================================================================

  void _handleFactoryUpdate(PostgresChangePayload payload) {
    try {
      final newRecord = payload.newRecord;
      final oldRecord = payload.oldRecord;
      if (newRecord.isEmpty) return;

      // 🚨 1. فحص حالة المصنع (موقوف)
      if (newRecord['status'] == 'suspended') {
        debugPrint(
            '🚨 KillSwitch (_handleFactoryUpdate): المصنع موقوف مؤقتاً! تنفيذ الطرد القسري...');
        forceLogout(
            reason: 'تم إيقاف اشتراك هذا المصنع. يرجى التواصل مع الإدارة.');
        return;
      }

      // 🚨 2. فحص تغيير مدير المصنع (manager_email)
      final newManagerEmail = newRecord['manager_email']?.toString();
      final oldManagerEmail = oldRecord['manager_email']?.toString();

      if (newManagerEmail != null &&
          oldManagerEmail != null &&
          newManagerEmail != oldManagerEmail) {
        debugPrint(
            '📡 KillSwitch (_handleFactoryUpdate): تم تغيير مدير المصنع | old=$oldManagerEmail | new=$newManagerEmail');

        // التحقق مما إذا كان المستخدم الحالي هو المدير القديم
        final currentUserEmail = _supabase.auth.currentUser?.email;
        if (currentUserEmail != null &&
            currentUserEmail.trim().toLowerCase() ==
                oldManagerEmail.trim().toLowerCase()) {
          debugPrint(
              '🚨 KillSwitch (_handleFactoryUpdate): المستخدم الحالي هو المدير القديم! تنفيذ الطرد...');
          forceLogoutForOldManager(
            reason: 'تم تغيير مدير المصنع. يرجى تسجيل الدخول مجدداً.',
          );
        } else {
          debugPrint(
              'ℹ️ KillSwitch (_handleFactoryUpdate): المستخدم الحالي ليس المدير القديم | currentUser=$currentUserEmail');
        }
      }
    } catch (e) {
      debugPrint('❌ KillSwitch._handleFactoryUpdate: $e');
    }
  }

  void _handleWorkerUpdate(
      PostgresChangePayload payload, String localDeviceId) {
    try {
      final newRecord = payload.newRecord;
      if (newRecord.isEmpty) return;

      final bool isDeviceLinked =
          newRecord['is_device_linked'] as bool? ?? true;
      final String? remoteDeviceId = newRecord['device_id']?.toString();

      debugPrint(
          '🔒 KillSwitch: تغيير مُكتشَف | is_device_linked=$isDeviceLinked | remote=$remoteDeviceId | local=$localDeviceId');

      // ✅ إصلاح: فقط حالتا الطرد الشرعي:
      // 1. is_device_linked = false صراحةً (فك ارتباط من الـ Admin)
      // 2. device_id موجود وغير فارغ ومختلف عن الجهاز الحالي (جهاز آخر)
      //
      // إذا كان device_id = null مع is_device_linked = true → تحديث صلاحيات آمن → لا طرد.
      final bool isExplicitUnlink = !isDeviceLinked;
      final bool isDeviceHijacked = (remoteDeviceId != null &&
          remoteDeviceId.isNotEmpty &&
          remoteDeviceId != localDeviceId);

      if (isExplicitUnlink) {
        debugPrint(
            '🚨 KillSwitch (_handleWorkerUpdate): الإدارة قامت بفك ارتباط الجهاز صراحةً! تنفيذ الطرد القسري...');
        forceLogout(reason: 'تم فك ارتباط الجهاز بواسطة الإدارة.');
      } else if (isDeviceHijacked) {
        final workerId = newRecord['id']?.toString();
        if (workerId != null) {
          debugPrint(
              '🔧 KillSwitch (_handleWorkerUpdate): تعارض device_id. جاري الإصلاح الذاتي (Self-Healing)...');
          try {
            _supabase
                .from('workers')
                .update({'device_id': localDeviceId}).eq('id', workerId);
          } catch (e) {
            debugPrint(
                '⚠️ KillSwitch: فشل الإصلاح الذاتي عبر التحديث المباشر: $e');
          }
        }
      } else {
        debugPrint(
            'ℹ️ KillSwitch (_handleWorkerUpdate): تحديث صلاحيات آمن — لا طرد.');
      }
    } catch (e) {
      debugPrint('❌ KillSwitch._handleWorkerUpdate: $e');
    }
  }

  /// طرد المدير القديم عند تغيير مدير المصنع أو سحب صلاحياته.
  ///
  /// هذه الدالة تقوم بإلغاء ربط الجهاز المحلي بالكامل ومسح جميع أعلام الفتح والربط
  /// (is_device_unlocked، has_valid_code، is_device_linked، factory_id) وتسجيل الخروج
  /// من الجلسة، ثم توجيه الجهاز إلى شاشة بوابة الدخول.
  ///
  /// هذا الطرد لا يؤثر على أجهزة العمال المرتبطة بالمصنع لأن العمال يستمعون
  /// عبر worker_id في جدول workers، وليس عبر profile.id في جدول profiles.
  Future<void> forceLogoutForOldManager({
    Function(String)? onForcedLogout,
    String reason = 'تم تغيير مدير المصنع. يرجى تسجيل الدخول مجدداً.',
  }) async {
    try {
      debugPrint(
          '🚨 KillSwitch.forceLogoutForOldManager: بدء إلغاء ربط الجهاز الكامل...');

      // 1. مسح جميع بيانات الربط من التخزين الآمن (SafeSecureStorage)
      //    هذا يحذف المفاتيح من SharedPreferences و Hive (pairing_vault/settings)
      await _storage.delete(key: 'factory_id');
      await _storage.delete(key: 'is_device_unlocked');
      await _storage.delete(key: 'has_valid_code');
      await _storage.delete(key: 'is_device_linked');
      await _storage.delete(key: 'user_role');
      await _storage.delete(key: 'linked_worker_id');
      await _storage.delete(key: 'linked_worker_email');
      await _storage.delete(key: 'linked_worker_name');
      debugPrint('✅ KillSwitch: تم مسح مفاتيح الربط من SafeSecureStorage');

      // 2. مسح المفاتيح من pairing_vault (Hive) بشكل مباشر للتأكد
      try {
        if (Hive.isBoxOpen('pairing_vault')) {
          final vaultBox = Hive.box('pairing_vault');
          await vaultBox.delete('factory_id');
          await vaultBox.delete('is_device_unlocked');
          await vaultBox.delete('has_valid_code');
          await vaultBox.delete('is_device_linked');
          debugPrint('✅ KillSwitch: تم مسح مفاتيح الربط من pairing_vault');
        }
      } catch (e) {
        debugPrint('⚠️ KillSwitch: فشل مسح pairing_vault: $e');
      }

      // 3. مسح المفاتيح من settings (Hive) بشكل مباشر للتأكد
      try {
        if (Hive.isBoxOpen('settings')) {
          final settingsBox = Hive.box('settings');
          await settingsBox.delete('factory_id');
          await settingsBox.delete('is_device_unlocked');
          await settingsBox.delete('has_valid_code');
          await settingsBox.delete('is_device_linked');
          await settingsBox.delete('is_user_logged_in');
          await settingsBox.delete('user_role');
          await settingsBox.delete('linked_worker_id');
          await settingsBox.delete('linked_worker_email');
          await settingsBox.delete('linked_worker_name');
          debugPrint('✅ KillSwitch: تم مسح مفاتيح الربط من settings');
        }
      } catch (e) {
        debugPrint('⚠️ KillSwitch: فشل مسح settings: $e');
      }

      // 4. مسح المفاتيح من SharedPreferences بشكل مباشر للتأكد
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.remove('factory_id');
        await prefs.remove('is_device_unlocked');
        await prefs.remove('has_valid_code');
        await prefs.remove('is_device_linked');
        await prefs.remove('is_user_logged_in');
        debugPrint('✅ KillSwitch: تم مسح مفاتيح الربط من SharedPreferences');
      } catch (e) {
        debugPrint('⚠️ KillSwitch: فشل مسح SharedPreferences: $e');
      }

      // 5. مسح صناديق البيانات الوظيفية (بيانات المصنع، المزامنة، إلخ)
      try {
        Future<void> clearBoxSafely<T>(String name) async {
          try {
            if (Hive.isBoxOpen(name)) {
              if (T == dynamic) {
                await Hive.box(name).clear();
              } else {
                await Hive.box<T>(name).clear();
              }
            } else {
              await Hive.deleteBoxFromDisk(name);
            }
          } catch (e) {
            debugPrint('⚠️ فشل تفريغ صندوق $name: $e');
          }
        }

        await clearBoxSafely('sync_queue');
        await clearBoxSafely('savedSheetSizes');
        await clearBoxSafely('serial_setup_state');
        await clearBoxSafely('issued_job_orders');
        await clearBoxSafely('crushingArchive');
        await clearBoxSafely('flexoArchive');
        await clearBoxSafely('lineArchive');
        await clearBoxSafely('crushingarchive');
        await clearBoxSafely('flexoarchive');
        await clearBoxSafely('lineararchive');

        await clearBoxSafely<WorkerAction>('worker_actions');
        await clearBoxSafely<Worker>('workers');
        await clearBoxSafely<Worker>('workers_flexo');
        await clearBoxSafely<Worker>('workers_production');
        await clearBoxSafely<Worker>('workers_staple');
        await clearBoxSafely<FinishedProduct>('finished_products');
        await clearBoxSafely<LiveSession>('flexo_live_sessions');
        await clearBoxSafely<FlexoMachine>('flexo_machines');
        await clearBoxSafely<DieCuttingForm>('die_cutting_forms');
        await clearBoxSafely<DieCuttingProductionReport>(
            'die_cutting_production_reports');
        await clearBoxSafely<FlexoProductionReport>(
            'flexo_production_reports_box');
        await clearBoxSafely<MaintenanceRecord>('maintenance_records_main');
        await clearBoxSafely<MaintenanceRecord>('maintenance_flexo_v2');
        await clearBoxSafely<StoreEntry>('store_flexo');
        await clearBoxSafely<DaySchedule>('factory_schedule');

        debugPrint('✅ KillSwitch: تم تفريغ صناديق البيانات المحلية');
      } catch (e) {
        debugPrint('⚠️ KillSwitch: فشل تفريغ بعض الصناديق: $e');
      }

      // 6. مسح الصور من الكاش
      try {
        final appDir = await getApplicationDocumentsDirectory();
        Directory cacheDir;
        if (Platform.isWindows) {
          cacheDir = Directory(
              p.join(appDir.path, 'SmartSheet_Data', 'smart_sheet_cache'));
        } else {
          cacheDir = Directory(p.join(appDir.path, 'smart_sheet_cache'));
        }
        if (cacheDir.existsSync()) {
          cacheDir.deleteSync(recursive: true);
        }
      } catch (_) {}

      // 7. تسجيل الخروج من Supabase Auth
      try {
        await _supabase.auth.signOut(scope: SignOutScope.local);
        debugPrint('✅ KillSwitch: تم تسجيل الخروج من Supabase Auth');
      } catch (_) {}

      // 8. إيقاف الاستماع
      await stopListening(clearCallback: true);

      // 9. استدعاء الـ callback للطرد من الـ UI
      final callback = onForcedLogout ?? _onForcedLogout;
      callback?.call(reason);

      debugPrint(
          '✅ KillSwitch.forceLogoutForOldManager: تم إلغاء ربط الجهاز بالكامل');
    } catch (e) {
      debugPrint('❌ KillSwitch.forceLogoutForOldManager: $e');
    }
  }

  /// مسح البيانات المحلية للجهاز (صناديق البيانات والكاش) مع إمكانية التحكم في تسجيل الخروج.
  Future<void> wipeLocalData({
    bool shouldSignOut = false,
    bool clearProfileFactoryId = false,
    String reason = 'تم مسح البيانات المحلية لتغيير المصنع',
    Function(String)? onForcedLogout,
  }) async {
    await forceLogout(
      onForcedLogout: onForcedLogout,
      clearProfileFactoryId: clearProfileFactoryId,
      reason: reason,
      shouldSignOut: shouldSignOut,
    );
  }

  Future<void> forceLogout({
    Function(String)? onForcedLogout,
    bool clearProfileFactoryId = true,
    String reason = 'تم إغلاق الجلسة بواسطة الإدارة',
    bool shouldSignOut = true,
  }) async {
    try {
      // 0. تصفير factory_id في السحاب (profiles) للمستخدم الحالي لمنع إعادة ربطه تلقائياً عند تسجيل الدخول مجدداً
      final currentUser = _supabase.auth.currentUser;
      if (currentUser != null && clearProfileFactoryId && shouldSignOut) {
        try {
          await _supabase.from('profiles').update({
            'factory_id': null,
          }).eq('id', currentUser.id);
          debugPrint('✅ KillSwitch: تم تصفير factory_id في profiles سحابياً');
        } catch (e) {
          debugPrint('⚠️ KillSwitch profiles clear: $e');
        }
      }

      // 1. مسح بيانات الجلسة من التخزين الآمن (factory_id + user_role + linked_worker_id)
      //    ملاحظة: هذه تُكتب في pairing_vault (عبر SafeSecureStorage)، لكننا نحذفها
      //    عند الطرد الحقيقي (فك الارتباط من الإدارة) فقط — وليس عند logout عادي.
      //    حالياً نُبقي على factory_id و is_device_unlocked لضمان الاستمرارية عبر التحديثات.
      if (shouldSignOut) {
        await _storage.delete(key: 'user_role');
      }
      await clearLinkedWorkerId();
      // مسح بريد العامل الوهمي الخاص بجهاز غير المسجل (إن وُجد)
      await _storage.delete(key: 'linked_worker_email');
      await _storage.delete(key: 'linked_worker_name');

      // 1b. المسح الشامل لبيانات العمل المحلية (بيانات المصنع، المزامنة، إلخ)
      //     ⚠️ pairing_vault لا يُلمس هنا إطلاقاً — فقط صناديق بيانات التشغيل
      try {
        Future<void> clearBoxSafely<T>(String name) async {
          try {
            if (Hive.isBoxOpen(name)) {
              if (T == dynamic) {
                await Hive.box(name).clear();
              } else {
                await Hive.box<T>(name).clear();
              }
            } else {
              await Hive.deleteBoxFromDisk(name);
            }
          } catch (e) {
            debugPrint('⚠️ فشل تفريغ صندوق $name: $e');
          }
        }

        // ✅ تفريغ settings بشكل انتقائي — نحذف فقط مفاتيح الجلسة، ونُبقي على الباقي
        // (is_device_unlocked و device_id محفوظة في pairing_vault وليس هنا)
        if (Hive.isBoxOpen('settings')) {
          final settingsBox = Hive.box('settings');
          // المفاتيح التي يجوز مسحها عند تسجيل الخروج (جلسة المستخدم فقط)
          final sessionKeys = [
            if (shouldSignOut) 'is_user_logged_in',
            if (shouldSignOut) 'user_role',
            'linked_worker_id',
            'linked_worker_email',
            'linked_worker_name',
          ];
          for (final key in sessionKeys) {
            try {
              await settingsBox.delete(key);
            } catch (_) {}
          }
          debugPrint(
              '✅ KillSwitch: تم مسح مفاتيح الجلسة من settings (انتقائي)');
        }

        // تفريغ صناديق البيانات الوظيفية (ليس الإعدادات أو التفعيل)
        await clearBoxSafely('sync_queue');
        await clearBoxSafely('savedSheetSizes');
        await clearBoxSafely('serial_setup_state');
        await clearBoxSafely('issued_job_orders');
        await clearBoxSafely('crushingArchive');
        await clearBoxSafely('flexoArchive');
        await clearBoxSafely('lineArchive');
        await clearBoxSafely('crushingarchive');
        await clearBoxSafely('flexoarchive');
        await clearBoxSafely('lineararchive');

        // تفريغ الصناديق ذات الأنواع المحددة
        await clearBoxSafely<WorkerAction>('worker_actions');
        await clearBoxSafely<Worker>('workers');
        await clearBoxSafely<Worker>('workers_flexo');
        await clearBoxSafely<Worker>('workers_production');
        await clearBoxSafely<Worker>('workers_staple');
        await clearBoxSafely<FinishedProduct>('finished_products');
        await clearBoxSafely<LiveSession>('flexo_live_sessions');
        await clearBoxSafely<FlexoMachine>('flexo_machines');
        await clearBoxSafely<DieCuttingForm>('die_cutting_forms');
        await clearBoxSafely<DieCuttingProductionReport>(
            'die_cutting_production_reports');
        await clearBoxSafely<FlexoProductionReport>(
            'flexo_production_reports_box');
        await clearBoxSafely<MaintenanceRecord>('maintenance_records_main');
        await clearBoxSafely<MaintenanceRecord>('maintenance_flexo_v2');
        await clearBoxSafely<StoreEntry>('store_flexo');
        await clearBoxSafely<DaySchedule>('factory_schedule');

        // مسح الصور من الكاش كإجراء إضافي (مجلد smart_sheet_cache)
        final appDir = await getApplicationDocumentsDirectory();
        Directory cacheDir;
        if (Platform.isWindows) {
          cacheDir = Directory(
              p.join(appDir.path, 'SmartSheet_Data', 'smart_sheet_cache'));
        } else {
          cacheDir = Directory(p.join(appDir.path, 'smart_sheet_cache'));
        }
        if (cacheDir.existsSync()) {
          try {
            cacheDir.deleteSync(recursive: true);
          } catch (_) {}
        }

        debugPrint(
            '✅ KillSwitch: تم تفريغ صناديق البيانات المحلية بأمان! (pairing_vault محفوظ)');
      } catch (e) {
        debugPrint('⚠️ KillSwitch: فشل تفريغ بعض الصناديق: $e');
      }

      // 3. تسجيل الخروج من Supabase Auth
      if (shouldSignOut) {
        try {
          await _supabase.auth.signOut(scope: SignOutScope.local);
        } catch (_) {}

        debugPrint('✅ KillSwitch: تم مسح بيانات الجهاز المحلية وتصفير الجلسة');
      } else {
        debugPrint(
            '✅ KillSwitch: تم مسح بيانات الجهاز المحلية مع الإبقاء على الجلسة (shouldSignOut: false)');
      }

      // 4. إيقاف الاستماع (لتفادي الحلقات)
      await stopListening(clearCallback: shouldSignOut);

      // 5. استدعاء الـ callback للطرد من الـ UI
      if (shouldSignOut) {
        final callback = onForcedLogout ?? _onForcedLogout;
        callback?.call(reason);
      }
    } catch (e) {
      debugPrint('❌ KillSwitch._executeForcedLogout: $e');
    }
  }
}
