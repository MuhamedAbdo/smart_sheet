import 'dart:convert';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:smart_sheet/services/safe_secure_storage.dart';
import 'package:smart_sheet/utils/device_manager.dart';

/// خدمة طلبات انضمام العمال للمصنع عبر كود الربط (QR / كود يدوي).
///
/// بدون أي تعديل على قاعدة البيانات أو سياساتها: تُخزَّن الطلبات كصفوف
/// إضافية في جدول pairing_codes موجود مسبقاً، مع تمييزها عن أكواد الربط
/// العادية عبر حمولة JSON مُرمَّزة داخل عمور factory_id:
///   {"t":"join_request","factory":"...","email":"...","name":"...",
///    "phone":"...","status":"pending|approved|rejected","ts":"..."}
///
/// أكواد الربط العادية تخزّن factory_id كنص عادي، بينما طلبات الانضمام
/// تخزّنه كنص JSON يبدأ بـ '{' — هذا هو الفارق الوحيد بينهما.
class JoinRequestService {
  static final SupabaseClient _supabase = Supabase.instance.client;

  static const String _typeMarker = 'join_request';
  static const Duration _requestTtl = Duration(hours: 24);

  /// هل القيمة المخزّنة في factory_id تمثّل طلب انضمام (وليس كود ربط عادي)؟
  static bool isJoinRequestPayload(String? factoryIdRaw) =>
      factoryIdRaw != null && factoryIdRaw.trim().startsWith('{');

  /// فك ترميز حمولة الطلب من factory_id، أو null إذا لم تكن طلباً.
  static Map<String, dynamic>? decodePayload(String? factoryIdRaw) {
    if (!isJoinRequestPayload(factoryIdRaw)) return null;
    try {
      final decoded = jsonDecode(factoryIdRaw!.trim());
      if (decoded is Map && decoded['t'] == _typeMarker) {
        return Map<String, dynamic>.from(decoded);
      }
    } catch (_) {}
    return null;
  }

  /// توليد كود طلب فريد من 6 خانات (أرقام — نفس شكل أكواد الربط).
  Future<String> _generateUniqueCode() async {
    final random = Random();
    for (var attempt = 0; attempt < 10; attempt++) {
      final code = random.nextInt(1000000).toString().padLeft(6, '0');
      final existing = await _supabase
          .from('pairing_codes')
          .select('code')
          .eq('code', code)
          .maybeSingle();
      if (existing == null) return code;
    }
    // fallback نادر: كود أطول مع بادئة مميزة
    return '9${random.nextInt(100000).toString().padLeft(5, '0')}';
  }

  /// كتابة/تحديث صف الطلب في pairing_codes.
  Future<void> _writeRequest({
    required String code,
    required String factoryId,
    required String email,
    String? name,
    String? phone,
    String? deviceId,
    String status = 'pending',
  }) async {
    final payload = {
      't': _typeMarker,
      'factory': factoryId,
      'email': email,
      'name': name?.trim() ?? '',
      'phone': phone?.trim() ?? '',
      'device_id': deviceId ?? '',
      'status': status,
      'ts': DateTime.now().toUtc().toIso8601String(),
    };
    await _supabase.from('pairing_codes').upsert({
      'code': code,
      'factory_id': jsonEncode(payload),
      'expires_at': DateTime.now().toUtc().add(_requestTtl).toIso8601String(),
      'is_used': status != 'pending',
    });
    debugPrint(
        '💾 JoinRequest._writeRequest: تم الحفظ | code=$code | status=$status');
  }

  /// تحويل مدخل المسح/الإدخال (QR أو كود) إلى factory_id حقيقي.
  ///
  /// - إذا كان المدخل 6 خانات أو أقل → يُعامَل ككود ربط ويُبحث عنه في
  ///   pairing_codes WITHOUT استهلاكه (يبقى صالحاً لبقية العمال).
  /// - غير ذلك → يُعامَل كمعرّف مصنع مباشر (نفس سلوك QR الحالي).
  ///
  /// يرمي Exception برسالة عربية عند الفشل.
  Future<String> resolveFactoryId(String input) async {
    final clean = input.trim();
    if (clean.isEmpty) throw Exception('الكود فارغ');

    final code = clean.toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');
    if (code.length <= 6) {
      final row = await _supabase
          .from('pairing_codes')
          .select()
          .eq('code', code)
          .maybeSingle();

      if (row == null) {
        throw Exception('كود الربط غير صحيح أو غير موجود');
      }
      if (row['is_used'] == true) {
        throw Exception('تم استخدام هذا الكود مسبقاً');
      }
      if (row['expires_at'] != null) {
        final exp = DateTime.tryParse(row['expires_at'].toString());
        if (exp != null && DateTime.now().toUtc().isAfter(exp.toUtc())) {
          throw Exception('انتهت صلاحية الكود');
        }
      }
      final fid = row['factory_id']?.toString() ?? '';
      if (fid.isEmpty) {
        throw Exception('هذا الكود لا يخص مصنعاً');
      }
      if (isJoinRequestPayload(fid)) {
        throw Exception('هذا كود طلب انضمام وليس كود ربط');
      }
      return fid;
    }

    return clean;
  }

  /// هل الجهاز المحلي مرتبط بمصنع بالفعل؟ (يمنع إنشاء طلب انضمام مكرر)
  Future<bool> isDeviceLinkedLocally() async {
    try {
      const storage = SafeSecureStorage();
      final linked = await storage.read(key: 'is_device_linked');
      final factoryId = await storage.read(key: 'factory_id');
      return linked == 'true' &&
          factoryId != null &&
          factoryId.trim().isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  /// البحث عن أي طلب انضمام سابق لنفس الهوية (بريد أو device_id) داخل مصنع.
  /// يعيد {'code': ..., 'status': 'pending|approved|rejected|expired'} أو null.
  /// على عكس fetchPendingJoinRequests لا يقتصر على الطلبات المعلقة —
  /// يمنع إنشاء طلب مكرر بجانب عامل معتمد أو طلب معلق.
  Future<Map<String, dynamic>?> _findIdentityRequest({
    required String factoryId,
    required String email,
    String? deviceId,
  }) async {
    final res = await _supabase
        .from('pairing_codes')
        .select()
        .order('created_at', ascending: false)
        .limit(200);

    Map<String, dynamic>? firstAny;
    for (final row in res) {
      final payload = decodePayload(row['factory_id']?.toString());
      if (payload == null) continue;
      if (payload['factory']?.toString() != factoryId) continue;

      final reqEmail = payload['email']?.toString().toLowerCase() ?? '';
      final reqDevice = payload['device_id']?.toString() ?? '';
      final match = reqEmail == email ||
          (deviceId != null && deviceId.isNotEmpty && reqDevice == deviceId);
      if (!match) continue;

      var status = payload['status']?.toString() ?? 'pending';
      if (status == 'pending') {
        final exp = DateTime.tryParse(row['expires_at']?.toString() ?? '');
        if (exp != null && DateTime.now().toUtc().isAfter(exp.toUtc())) {
          status = 'expired';
        }
      }

      final entry = {'code': row['code'].toString(), 'status': status};
      // نفضّل إرجاع طلب pending إن وُجد (لإعادة استخدامه)، وإلا أول نتيجة
      if (status == 'pending') return entry;
      firstAny ??= entry;
    }
    return firstAny;
  }

  /// إرسال طلب انضمام عامل للمصنع. يعيد كود الطلب (6 خانات) للمتابعة.
  ///
  /// يعمل للمستخدم المسجل دخولاً (يُستخدم بريده كمُعرِّف) وللعامل غير
  /// المسجل دخولاً — في هذه الحالة تُستخدم هوية الجهاز الدائمة
  /// (DeviceManager.getDeviceId) مع بريدpseudo فريد لضمان تفرّد سجل العامل
  /// في جدول workers دون أي تغيير على قاعدة البيانات أو سياساتها.
  Future<String> submitJoinRequest({
    required String factoryId,
    String? name,
    String? phone,
  }) async {
    final user = _supabase.auth.currentUser;
    var email = user?.email?.trim().toLowerCase();
    String? deviceId;

    if (email == null || email.isEmpty) {
      // جهاز عامل/فني غير مسجل دخول — الهوية = معرّف الجهاز الدائم
      deviceId = await DeviceManager.getDeviceId();
      email = 'device-$deviceId@guest.smartsheet';
      debugPrint('📨 JoinRequest: طلب انضمام مجهول | device=$deviceId');
    }

    // ✅ منع إنشاء طلب جديد إذا كان الجهاز مرتبطاً محلياً بمصنع بالفعل
    if (await isDeviceLinkedLocally()) {
      debugPrint(
          '⛔ JoinRequest.submitJoinRequest: الجهاز مرتبط محلياً بالفعل — رفض إنشاء طلب جديد | factory=$factoryId | email=$email');
      throw Exception('هذا الجهاز مرتبط بمصنع بالفعل');
    }

    // منع تكرار الطلب لنفس الهوية داخل نفس المصنع — أي حالة (pending/approved/...)
    Map<String, dynamic>? existing;
    try {
      existing = await _findIdentityRequest(
        factoryId: factoryId,
        email: email,
        deviceId: deviceId,
      );
    } catch (e) {
      debugPrint('⚠️ JoinRequest: فشل فحص التكرار (سيتم الإنشاء): $e');
    }

    if (existing != null) {
      final existingStatus = existing['status']?.toString() ?? 'pending';
      if (existingStatus == 'approved') {
        debugPrint(
            '⛔ JoinRequest.submitJoinRequest: يوجد طلب معتمد سابقاً لهذا الجهاز | code=${existing['code']} — رفض إنشاء طلب جديد');
        throw Exception(
            'يوجد طلب انضمام معتمد مسبقاً لهذا الجهاز — أعد تشغيل التطبيق لإتمام الربط');
      }
      if (existingStatus == 'pending') {
        final code = existing['code'].toString();
        await _writeRequest(
          code: code,
          factoryId: factoryId,
          email: email,
          name: name,
          phone: phone,
          deviceId: deviceId,
        );
        await _persistWorkerName(name);
        await savePendingRequest(
          code: code,
          factoryId: factoryId,
          workerEmail: email,
          workerName: name,
          deviceId: deviceId,
        );
        debugPrint('♻️ JoinRequest: تحديث طلب موجود $code');
        return code;
      }
      // rejected / expired → نسمح بإنشاء طلب جديد
    }

    final code = await _generateUniqueCode();
    await _writeRequest(
      code: code,
      factoryId: factoryId,
      email: email,
      name: name,
      phone: phone,
      deviceId: deviceId,
    );
    await _persistWorkerName(name);
    await savePendingRequest(
      code: code,
      factoryId: factoryId,
      workerEmail: email,
      workerName: name,
      deviceId: deviceId,
    );
    debugPrint(
        '✅ JoinRequest.submitJoinRequest: نجح إرسال الطلب | code=$code | factory=$factoryId | email=$email | device=$deviceId');
    return code;
  }

  /// جلب حالة طلب الانضمام بكوده.
  /// يعيد {'status': 'pending|approved|rejected|expired|missing|invalid', ...}
  Future<Map<String, dynamic>> getRequestStatus(String code) async {
    try {
      final row = await _supabase
          .from('pairing_codes')
          .select()
          .eq('code', code)
          .maybeSingle();

      if (row == null) return {'status': 'missing'};

      final payload = decodePayload(row['factory_id']?.toString());
      if (payload == null) return {'status': 'invalid'};

      final decidedStatus = payload['status']?.toString() ?? 'pending';
      // القرار (approved/rejected) نهائي — لا يتأثر بانتهاء صلاحية الطلب
      if (decidedStatus == 'approved' || decidedStatus == 'rejected') {
        return {
          'status': decidedStatus,
          'factory': payload['factory']?.toString() ?? '',
          'email': payload['email']?.toString() ?? '',
          'name': payload['name']?.toString() ?? '',
          'phone': payload['phone']?.toString() ?? '',
          'device_id': payload['device_id']?.toString() ?? '',
        };
      }

      final exp = DateTime.tryParse(row['expires_at']?.toString() ?? '');
      final expired =
          exp != null && DateTime.now().toUtc().isAfter(exp.toUtc());

      return {
        'status': expired ? 'expired' : decidedStatus,
        'factory': payload['factory']?.toString() ?? '',
        'email': payload['email']?.toString() ?? '',
        'name': payload['name']?.toString() ?? '',
        'phone': payload['phone']?.toString() ?? '',
        'device_id': payload['device_id']?.toString() ?? '',
      };
    } catch (e) {
      debugPrint('❌ JoinRequest.getRequestStatus: $e');
      return {'status': 'error'};
    }
  }

  /// جلب طلبات الانضمام المعلّقة (pending) الخاصة بمصنع معيّن.
  /// كل عنصر: {code, factory, email, name, phone, status, ts}
  Future<List<Map<String, dynamic>>> fetchPendingJoinRequests(
      String factoryId) async {
    try {
      final res = await _supabase
          .from('pairing_codes')
          .select()
          .order('created_at', ascending: false)
          .limit(200);

      debugPrint(
          '🔍 JoinRequest.fetchPendingJoinRequests: تم جلب ${res.length} صف من pairing_codes | factory=$factoryId');

      final out = <Map<String, dynamic>>[];
      for (final row in res) {
        final payload = decodePayload(row['factory_id']?.toString());
        if (payload == null) continue;
        if (payload['factory']?.toString() != factoryId) continue;
        if ((payload['status']?.toString() ?? 'pending') != 'pending') {
          continue;
        }
        final exp = DateTime.tryParse(row['expires_at']?.toString() ?? '');
        if (exp != null && DateTime.now().toUtc().isAfter(exp.toUtc())) {
          continue;
        }
        out.add({
          'code': row['code'].toString(),
          ...payload,
        });
      }
      debugPrint(
          '✅ JoinRequest.fetchPendingJoinRequests: ${out.length} طلب معلق للمصنع $factoryId');
      return out;
    } catch (e) {
      debugPrint(
          '❌ JoinRequest.fetchPendingJoinRequests: فشل الجلب | factory=$factoryId | error=$e');
      return [];
    }
  }

  /// تحديث حالة طلب انضمام (approved / rejected) — يفضّل RPC خادمي
  /// `decide_join_request` الذي يتحقق من صلاحية المدير (بروفايل
  /// admin/hr لنفس المصنع أو Super Admin) قبل تغيير الحالة.
  ///
  /// إذا لم تكن الدالة منشورة بعد (الترحيل 20261214 غير مُطبَّق — لا
  /// fallback مقصود في registerDevice لكن هنا يُحافَظ على مسار الاعتماد
  /// القديم حتى لا تتعطل إدارة الطلبات)، نعود للتحديث المباشر القديم.
  /// رفض RPC الصريح (نتيجة false) لا يسقط على المسار المباشر أبدًا.
  Future<bool> updateRequestStatus(String code, String status) async {
    try {
      final result = await _supabase.rpc(
        'decide_join_request',
        params: {'p_code': code, 'p_status': status},
      );
      final ok = result == true;
      debugPrint(
          '💾 JoinRequest.updateRequestStatus: RPC decide_join_request → $ok | code=$code | status=$status');
      return ok;
    } catch (e) {
      debugPrint(
          '⚠️ JoinRequest.updateRequestStatus: RPC غير متاح — fallback للتحديث المباشر | error=$e');
      return _updateRequestStatusDirect(code, status);
    }
  }

  /// المسار القديم: تحديث مباشر في pairing_codes (يعمل قبل نشر
  /// دالة decide_join_request). يُعلّم is_used أيضاً حتى لا يعود
  /// الطلب pending بعد القرار.
  Future<bool> _updateRequestStatusDirect(String code, String status) async {
    try {
      final row = await _supabase
          .from('pairing_codes')
          .select()
          .eq('code', code)
          .maybeSingle();
      if (row == null) return false;

      final payload =
          decodePayload(row['factory_id']?.toString()) ?? <String, dynamic>{};
      payload['status'] = status;
      payload['decided_at'] = DateTime.now().toUtc().toIso8601String();

      await _supabase.from('pairing_codes').update({
        'factory_id': jsonEncode(payload),
        'is_used': true,
      }).eq('code', code);
      return true;
    } catch (e) {
      debugPrint('❌ JoinRequest.updateRequestStatus (direct): $e');
      return false;
    }
  }

  /// البحث عن طلب انضمام معتمد (approved) بجهاز محدد.
  ///
  /// يُستخدم لإصلاح الأجهزة المرتبطة محليًا قبل وجود هوية Supabase
  /// (linkedWorkerEmail موجود لكن لا جلسة ولا profiles): نجد كود
  /// الطلب المعتمد بمعرّف الجهاز ثم يربطه `linkDeviceToFactory`
  /// خادميًا. يعيد {code, factory, email, name, ...} أو null.
  Future<Map<String, dynamic>?> findApprovedRequestForDevice(
      String deviceId) async {
    final cleanDeviceId = deviceId.trim();
    if (cleanDeviceId.isEmpty) return null;
    try {
      final res = await _supabase
          .from('pairing_codes')
          .select()
          .order('created_at', ascending: false)
          .limit(200);
      for (final row in res) {
        final payload = decodePayload(row['factory_id']?.toString());
        if (payload == null) continue;
        if (payload['status']?.toString() != 'approved') continue;
        if (payload['device_id']?.toString() != cleanDeviceId) continue;
        return {'code': row['code'].toString(), ...payload};
      }
    } catch (e) {
      debugPrint('❌ JoinRequest.findApprovedRequestForDevice: $e');
    }
    return null;
  }

  /// إلغاء طلب انضمام (حذف الصف) — يستخدمه العامل لإلغاء طلبه.
  Future<bool> cancelJoinRequest(String code) async {
    try {
      await _supabase.from('pairing_codes').delete().eq('code', code);
      return true;
    } catch (e) {
      debugPrint('❌ JoinRequest.cancelJoinRequest: $e');
      return false;
    }
  }

  // ─── حفظ طلب الانضمام المعلق محلياً ──────────────────────────────────────
  //
  // Enables the worker to leave the waiting screen / close the app without
  // losing the request: on next launch or resume we reload it from local
  // storage and keep monitoring its status.

  /// مفتاح JSON request في SafeSecureStorage (يشمل code + factory_id +
  /// worker_email + worker_name + device_id).
  static const String pendingRequestKey = 'pending_join_request';

  /// المفتاح القديم الذي كان يخزن كود الطلب فقط — يُحفَظ للتوافق الرجعي.
  static const String _legacyPendingCodeKey = 'pending_join_request_code';

  /// حفظ بيانات طلب الانضمام المعلق محلياً حتى لا تفقدها عند إغلاق التطبيق.
  Future<void> savePendingRequest({
    required String code,
    String? factoryId,
    String? workerEmail,
    String? workerName,
    String? deviceId,
  }) async {
    try {
      final payload = jsonEncode({
        'code': code,
        'factory_id': factoryId ?? '',
        'worker_email': workerEmail ?? '',
        'worker_name': workerName?.trim() ?? '',
        'device_id': deviceId ?? '',
        'ts': DateTime.now().toUtc().toIso8601String(),
      });
      const storage = SafeSecureStorage();
      await storage.write(key: pendingRequestKey, value: payload);
      await storage.write(key: _legacyPendingCodeKey, value: code);
    } catch (e) {
      debugPrint('❌ JoinRequest.savePendingRequest: $e');
    }
  }

  /// قراءة طلب الانضمام المعلق المحفوظ محلياً.
  /// يعيد {code, factory_id, worker_email, worker_name, device_id, ts} أو
  /// {code} فقط عند وجود المفتاح القديم، أو null إذا لا يوجد طلب معلق.
  Future<Map<String, dynamic>?> loadPendingRequest() async {
    try {
      const storage = SafeSecureStorage();
      final raw = await storage.read(key: pendingRequestKey);
      if (raw != null && raw.trim().isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          final map = Map<String, dynamic>.from(decoded);
          if ((map['code']?.toString() ?? '').isNotEmpty) return map;
        }
      }
      // fallback: المفتاح القديم الذي يخزن الكود فقط
      final legacy = await storage.read(key: _legacyPendingCodeKey);
      if (legacy != null && legacy.trim().isNotEmpty) {
        return {'code': legacy.trim()};
      }
    } catch (e) {
      debugPrint('❌ JoinRequest.loadPendingRequest: $e');
    }
    return null;
  }

  /// مسح بيانات طلب الانضمام المعلق المحلي (بعد الاعتماد/الرفض/الإلغاء).
  Future<void> clearPendingRequest() async {
    try {
      const storage = SafeSecureStorage();
      await storage.delete(key: pendingRequestKey);
      await storage.delete(key: _legacyPendingCodeKey);
    } catch (e) {
      debugPrint('❌ JoinRequest.clearPendingRequest: $e');
    }
  }

  /// حفظ اسم العامل المدخل في طلب الانضمام لعرضه في الواجهة (AppDrawer).
  Future<void> _persistWorkerName(String? name) async {
    final n = name?.trim() ?? '';
    if (n.isEmpty) return;
    try {
      await const SafeSecureStorage()
          .write(key: 'linked_worker_name', value: n);
    } catch (e) {
      debugPrint('⚠️ JoinRequest._persistWorkerName: $e');
    }
  }
}
