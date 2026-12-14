import 'dart:async';
import 'dart:io' show Platform;
import 'package:app_links/app_links.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:google_sign_in/google_sign_in.dart' as g_sign_in;
import 'package:hive/hive.dart';
import 'package:smart_sheet/services/windows_protocol_registration.dart';
import 'package:smart_sheet/utils/permission_helper.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../models/user_state.dart';
import 'package:flutter/material.dart';
import 'package:smart_sheet/services/safe_secure_storage.dart';
import 'package:smart_sheet/services/sync_service.dart';
import 'package:smart_sheet/services/pairing_service.dart';
import 'package:smart_sheet/services/kill_switch_service.dart';
import 'package:smart_sheet/globals.dart';
import 'package:smart_sheet/services/push_notification_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

class AuthService extends ChangeNotifier {
  final SupabaseClient _supabaseClient = Supabase.instance.client;
  UserState _state = UserState.unauthenticated();
  final GlobalKey<NavigatorState> navigatorKey = appNavigatorKey;
  StreamSubscription<Uri>? _windowsDeepLinkSubscription;

  UserState get state => _state;
  bool get isAuthenticated {
    if (Hive.isBoxOpen('settings')) {
      return Hive.box('settings')
              .get('is_user_logged_in', defaultValue: false) ==
          true;
    }
    return false;
  }

  String? get factoryId => _factoryId;
  bool get isDeviceLinked => _factoryId != null && _factoryId!.isNotEmpty;
  bool get isAdmin => _state.role?.trim().toLowerCase() == 'admin';
  String? get currentUserId => _state.user?.id;
  String? get currentUserEmail => _state.user?.email;
  String? _factoryId;
  bool _isSwitchingFactory = false;
  Completer<void>? _factorySwitchCompleter;

  AuthService() {
    // 💡 الاستماع إلى تغيرات حالة Supabase
    _supabaseClient.auth.onAuthStateChange.listen((data) {
      _onAuthStateChange(data.event, data.session);
    });

    if (!kIsWeb && Platform.isWindows) {
      _initWindowsOAuthDeepLink();
    }

    // تحقق من الجلسة الأولية عند التشغيل
    _checkInitialSession();
    _loadFactoryId();
  }

  Future<void> _initWindowsOAuthDeepLink() async {
    try {
      await _ensureWindowsOAuthProtocolRegistration();

      final appLinks = AppLinks();
      final initialLink = await appLinks.getInitialLink();
      if (initialLink != null) {
        await _handleWindowsOAuthCallback(initialLink);
      }

      await _windowsDeepLinkSubscription?.cancel();
      _windowsDeepLinkSubscription = appLinks.uriLinkStream.listen((uri) {
        unawaited(_handleWindowsOAuthCallback(uri));
      });
    } catch (e) {
      debugPrint('⚠️ تعذر تهيئة Windows OAuth deep link: $e');
    }
  }

  Future<void> _ensureWindowsOAuthProtocolRegistration() async {
    final exePath = Platform.resolvedExecutable;
    final command = '"$exePath" "%1"';

    await registerSmartSheetUrlProtocol(command);
  }

  Future<void> _handleWindowsOAuthCallback(Uri uri) async {
    if (uri.scheme != 'smartsheet' || uri.host != 'login-callback') return;

    try {
      await _supabaseClient.auth.getSessionFromUrl(uri);
      _state = _state.copyWith(isLoading: false, errorMessage: null);
      notifyListeners();
    } catch (e) {
      _state = _state.copyWith(
        isLoading: false,
        errorMessage: 'فشل إكمال تسجيل الدخول عبر Google: $e',
      );
      notifyListeners();
    }
  }

  Future<void> _loadFactoryId() async {
    const storage = SafeSecureStorage();
    _factoryId = await storage.read(key: 'factory_id');
    notifyListeners();
  }

  void _onAuthStateChange(AuthChangeEvent event, Session? session) {
    if (event == AuthChangeEvent.passwordRecovery) {
      // التوجه تلقائياً إلى شاشة تحديث كلمة المرور
      navigatorKey.currentState?.pushNamed('/update-password');
    }

    if (session != null) {
      // Keep existing role if available to avoid flicker before fetch
      _state = UserState.authenticated(session.user, role: _state.role);

      if (event == AuthChangeEvent.initialSession ||
          event == AuthChangeEvent.signedIn) {
        _fetchAndStoreUserData(session.user.id);
      } else if (event == AuthChangeEvent.tokenRefreshed) {
        if (Hive.isBoxOpen('settings')) {
          Hive.box('settings').put('is_user_logged_in', true);
        }
        // ✅ إذا كنا في وضع الأوفلاين وتم تجديد الجلسة، يجب فحص حالة المصنع والبروفايل فوراً
        if (_state.user?.id == 'local_cached_user' || _factoryId == null) {
          _fetchAndStoreUserData(session.user.id);
        }
      } else {
        if (Hive.isBoxOpen('settings')) {
          Hive.box('settings').put('is_user_logged_in', true);
        }
      }
    } else {
      final isLocalLoggedIn = Hive.isBoxOpen('settings') &&
          Hive.box('settings').get('is_user_logged_in', defaultValue: false) ==
              true;
      if (!isLocalLoggedIn) {
        unawaited(() async {
          // ✅ جهاز عامل مرتبط محلياً (Hot Restart بدون جلسة Auth):
          // الحفاظ على الربط وتثبيت الدور employee بدل المسح.
          if (await _isLocallyLinkedWorkerDevice()) {
            await _restoreLinkedWorkerSession();
            return;
          }
          _state = UserState.unauthenticated();
          _clearUserData();
          notifyListeners();
        }());
      }
    }
    notifyListeners();
  }

  void _checkInitialSession() {
    final session = _supabaseClient.auth.currentSession;
    final isLocalLoggedIn = Hive.isBoxOpen('settings') &&
        Hive.box('settings').get('is_user_logged_in', defaultValue: false) ==
            true;

    debugPrint(
        '🔍 AuthService._checkInitialSession: session=${session != null}, isLocalLoggedIn=$isLocalLoggedIn');

    if (session != null) {
      debugPrint(
          '🔍 AuthService: Session exists, calling _fetchAndStoreUserData');
      _state = UserState.authenticated(session.user, role: _state.role);
      if (Hive.isBoxOpen('settings')) {
        Hive.box('settings').put('is_user_logged_in', true);
      }
      _fetchAndStoreUserData(session.user.id);
    } else if (isLocalLoggedIn) {
      final user = _supabaseClient.auth.currentUser;
      debugPrint(
          '🔍 AuthService: Session is NULL, but isLocalLoggedIn=true. currentUser=${user != null}');
      if (user != null) {
        _state = UserState.authenticated(user, role: _state.role);
        _fetchAndStoreUserData(user.id);
      } else {
        debugPrint(
            '🚨 AuthService: Both session and user are NULL! Stale login state only.');
        if (Hive.isBoxOpen('settings')) {
          Hive.box('settings').put('is_user_logged_in', false);
        }
        unawaited(() async {
          try {
            final prefs = await SharedPreferences.getInstance();
            await prefs.setBool('is_user_logged_in', false);
          } catch (_) {}
        }());

        _state = UserState.unauthenticated().copyWith(
          errorMessage: 'انتهت الجلسة أو تم إلغاؤها. يرجى تسجيل الدخول مجدداً.',
        );
        _clearUserData();

        Future.microtask(() {
          navigatorKey.currentState
              ?.pushNamedAndRemoveUntil('/auth-screen', (route) => false);
        });
      }
    } else {
      unawaited(() async {
        // ✅ لا توجد جلسة Auth ولا تسجيل دخول محلي — لكن إن كان هذا
        // "جهاز عامل" مرتبطاً محلياً (is_device_linked + factory_id +
        // linked_worker_email) فلا نسجّل الخروج ولا نمسح الربط بعد Hot Restart.
        if (await _isLocallyLinkedWorkerDevice()) {
          debugPrint(
              '✅ AuthService._checkInitialSession: جهاز عامل مرتبط محلياً — الحفاظ على الربط وتثبيت الدور employee.');
          await _restoreLinkedWorkerSession();
          return;
        }
        debugPrint(
            '🔍 AuthService: Not logged in locally and no session. Logging out.');
        _state = UserState.unauthenticated();
        _clearUserData();
        notifyListeners();
      }());
    }
    notifyListeners();
  }

  /// يتحقق مما إذا كان هذا الجهاز مرتبطاً محلياً كـ "جهاز عامل":
  /// is_device_linked == true مع factory_id و linked_worker_email غير فارغين.
  Future<bool> _isLocallyLinkedWorkerDevice() async {
    try {
      const storage = SafeSecureStorage();
      final linked = await storage.read(key: 'is_device_linked');
      if (linked == null || linked.trim().toLowerCase() != 'true') {
        return false;
      }
      final fId = await storage.read(key: 'factory_id');
      if (fId == null || fId.trim().isEmpty) return false;
      final wEmail = await storage.read(key: 'linked_worker_email');
      return wEmail != null && wEmail.trim().isNotEmpty;
    } catch (e) {
      debugPrint('⚠️ AuthService._isLocallyLinkedWorkerDevice: $e');
      return false;
    }
  }

  /// يعيد تثبيت جلسة "جهاز العامل" بعد Hot Restart: يستعيد factory_id
  /// ويثبّت الدور employee ويحافظ على مفاتيح الربط دون أي مسح.
  Future<void> _restoreLinkedWorkerSession() async {
    try {
      const storage = SafeSecureStorage();
      final fId = await storage.read(key: 'factory_id');
      if (fId != null && fId.trim().isNotEmpty) {
        _factoryId = fId.trim();
        if (Hive.isBoxOpen('settings')) {
          Hive.box('settings').put('factory_id', _factoryId);
        }
      }
      await storage.write(key: 'user_role', value: 'employee');
      if (Hive.isBoxOpen('settings')) {
        Hive.box('settings').put('user_role', 'employee');
      }
      _state = _state.copyWith(role: 'employee');
      notifyListeners();
    } catch (e) {
      debugPrint('⚠️ AuthService._restoreLinkedWorkerSession: $e');
    }
  }

  /// معالجة تبديل المصنع ومسح البيانات القديمة بأمان مع منع الاستدعاء المتوازي
  Future<void> _handleFactorySwitch({
    required String oldFactoryId,
    required String newFactoryId,
    required SafeSecureStorage storage,
  }) async {
    // إذا كانت هناك عملية تبديل جارية بالفعل، ننتظر اكتمالها لتفادي التوازي
    if (_isSwitchingFactory) {
      debugPrint(
          '⏳ AuthService: عملية تبديل المصنع قيد التنفيذ بالفعل، في انتظار انتهائها...');
      await _factorySwitchCompleter?.future;
      return;
    }

    _isSwitchingFactory = true;
    _factorySwitchCompleter = Completer<void>();

    try {
      debugPrint(
          '🚨 AuthService: Factory ID changed. Wiping old data ($oldFactoryId -> $newFactoryId).');

      // 1. مسح البيانات المحلية مع تمرير shouldSignOut: false لمنع طرد المستخدم فور تسجيل دخوله
      await KillSwitchService.instance.forceLogout(
        reason: 'تم تغيير المصنع الخاص بك ومسح البيانات القديمة.',
        clearProfileFactoryId: false,
        shouldSignOut: false,
      );

      // 2. تحديث factory_id المحفوظ في pairing_vault و settings إلى المصنع الجديد بعد المسح
      await storage.write(key: 'factory_id', value: newFactoryId);
      if (Hive.isBoxOpen('pairing_vault')) {
        await Hive.box('pairing_vault').put('factory_id', newFactoryId);
      }
      if (Hive.isBoxOpen('settings')) {
        await Hive.box('settings').put('factory_id', newFactoryId);
      }
      _factoryId = newFactoryId;

      debugPrint(
          '✅ AuthService: تم تبديل المصنع وتحديث factory_id إلى ($newFactoryId) في pairing_vault و settings.');
    } catch (e) {
      debugPrint('❌ AuthService: خطأ أثناء تبديل المصنع ومسح البيانات: $e');
    } finally {
      _isSwitchingFactory = false;
      if (_factorySwitchCompleter != null &&
          !_factorySwitchCompleter!.isCompleted) {
        _factorySwitchCompleter!.complete();
        _factorySwitchCompleter = null;
      }
    }
  }

  /// 🔍 يبحث في جدول factories عن مصنع يكون فيه [email] مسجلاً كـ manager_email.
  /// يعيد سجل المصنع أو null، ويطبع لوج واضح يوضح نتيجة الاستعلام أو سبب الفشل
  /// (RLS / انقطاع شبكة / عدم وجود قيمة مطابقة ... إلخ).
  Future<Map<String, dynamic>?> _findManagedFactory(String email,
      {String tag = 'AuthService'}) async {
    try {
      debugPrint(
          '🔍 $tag: استعلام factories WHERE manager_email ILIKE "${email.trim()}"');
      final rows = await _supabaseClient
          .from('factories')
          .select('factory_id, status, manager_email')
          .ilike('manager_email', email.trim())
          .limit(1);

      if (rows.isEmpty) {
        debugPrint(
            'ℹ️ $tag: لا يوجد مصنع بـ manager_email="${email.trim()}" (0 صفوف — تحقق من قيمة manager_email في جدول factories أو من سياسات RLS)');
        return null;
      }

      final row = Map<String, dynamic>.from(rows.first as Map);
      debugPrint(
          '🔍 $tag: تم العثور على مصنع | factory_id=${row['factory_id']} | status=${row['status']} | manager_email=${row['manager_email']}');
      return row;
    } catch (e) {
      debugPrint(
          '⚠️ $tag: فشل استعلام factories عن manager_email="${email.trim()}" | error=$e');
      return null;
    }
  }

  Future<void> _fetchAndStoreUserData(String userId,
      {bool checkDeviceLink = true}) async {
    // ─── جهاز عامل مجهول (Anonymous Auth) ──────────────────────────
    // قبل إنشاء العضوية (profiles) لا يوجد profile بعد — لا نطرد
    // ولا نمسح factory_id، وإلا أُجهضت جلسة الجهاز قبل الربط الخادمي.
    // بعد الربط نقرأ المصنع من profiles (الخادم) ونثبّت role=employee.
    final authUser = _supabaseClient.auth.currentUser;
    if (authUser != null && authUser.appMetadata['provider'] == 'anonymous') {
      try {
        const storage = SafeSecureStorage();
        final profile = await _supabaseClient
            .from('profiles')
            .select('factory_id, role')
            .eq('id', userId)
            .maybeSingle();
        final fid = profile?['factory_id']?.toString();
        if (fid != null && fid.isNotEmpty) {
          _factoryId = fid;
          await storage.write(key: 'factory_id', value: fid);
          await storage.write(key: 'user_role', value: 'employee');
          if (Hive.isBoxOpen('settings')) {
            Hive.box('settings').put('factory_id', fid);
            Hive.box('settings').put('user_role', 'employee');
            Hive.box('settings').put('is_user_logged_in', true);
          }
        }
        _state = _state.copyWith(role: 'employee');
      } catch (e) {
        debugPrint('⚠️ AuthService (anonymous): فشل قراءة profile: $e');
      }
      notifyListeners();
      return;
    }

    try {
      const storage = SafeSecureStorage();
      final currentUserEmail = _supabaseClient.auth.currentUser?.email;

      debugPrint(
          '🚀 ========== AuthService._fetchAndStoreUserData START ==========');
      debugPrint('🔍 userId: $userId');
      debugPrint('🔍 currentUserEmail: $currentUserEmail');
      debugPrint('🔍 checkDeviceLink: $checkDeviceLink');

      // جلب profile أولاً لاستخدامه في الفحوصات اللاحقة
      debugPrint('📝 جلب profile من جدول profiles...');
      final response = await _supabaseClient
          .from('profiles')
          .select('factory_id, role, status')
          .eq('id', userId)
          .maybeSingle();

      debugPrint('📝 profile response: ${response != null ? "FOUND" : "NULL"}');
      if (response != null) {
        debugPrint(
            '📝 profile data: factory_id=${response['factory_id']}, role=${response['role']}, status=${response['status']}');
      }

      // 🚨 0. فحص ما إذا كان المستخدم الحالي هو مدير لأحد المصانع عبر بريده الإلكتروني
      // ✅ السماح للمدير الجديد بأخذ الدور بغض النظر عن factory_id السابق في profile
      bool isFactoryManager = false;
      String? managerFactoryId;

      if (currentUserEmail != null && currentUserEmail.isNotEmpty) {
        final managerFactory =
            await _findManagedFactory(currentUserEmail, tag: 'AuthService');

        if (managerFactory != null) {
          final factoryStatus = managerFactory['status']?.toString();
          debugPrint(
              '🔍 AuthService: البريد مطابق لـ manager_email | factory_id=${managerFactory['factory_id']} | status=$factoryStatus');

          if (factoryStatus == 'active') {
            managerFactoryId = managerFactory['factory_id']?.toString();
            isFactoryManager = true;

            // نقوم بتحديث profile دائماً إذا كان البريد مطابقاً لـ manager_email
            // هذا يسمح للمدير الجديد بأخذ الدور حتى لو كان لديه profile سابق بمصنع مختلف
            try {
              debugPrint('📝 AuthService: جاري upsert profile في profiles...');
              await _supabaseClient.from('profiles').upsert({
                'id': userId,
                'email': currentUserEmail,
                'factory_id': managerFactoryId,
                'role': 'admin',
                'status': 'active'
              });
              debugPrint(
                  '✅ AuthService: User is a factory manager! Upserted profile with admin role for factory $managerFactoryId.');
            } catch (upsertErr) {
              debugPrint(
                  '⚠️ AuthService: Failed to upsert profile for manager: $upsertErr');
              // نستمر حتى لو فشل upsert - سنعين الدور محلياً
            }
          } else {
            debugPrint(
                '⚠️ AuthService: البريد يطابق manager_email لكن المصنع غير نشط (status=$factoryStatus)');
          }
        }
      }

      debugPrint('📝 isFactoryManager: $isFactoryManager');
      debugPrint('📝 managerFactoryId: $managerFactoryId');

      if (response != null) {
        // ✅ إذا كان المستخدم مدير مصنع، نأخذ الدور من ذلك (يستدعي التحديث أعلاه)
        // وإلا نأخذ الدور من profile من السيرفر
        final role = isFactoryManager
            ? 'admin'
            : (response['role']?.toString().trim().toLowerCase() ?? 'employee');
        debugPrint(
            '📝 role to save: $role (isFactoryManager=$isFactoryManager)');

        debugPrint('📝 حفظ user_role في SafeSecureStorage...');
        await storage.write(key: 'user_role', value: role);
        if (Hive.isBoxOpen('settings')) {
          debugPrint('📝 حفظ user_role في Hive settings...');
          Hive.box('settings').put('user_role', role);
        }

        // ✅ إذا كان المستخدم مدير مصنع (manager_email) فـ factory_id الفعلي هو
        // مصنعه هو — وليس القيمة القديمة في profile (قد تكون null أو مصنعاً قديماً).
        final fetchedFactoryId = (isFactoryManager && managerFactoryId != null)
            ? managerFactoryId
            : response['factory_id']?.toString();
        final userEmail = _supabaseClient.auth.currentUser?.email;
        final status = isFactoryManager
            ? 'active'
            : (response['status']?.toString() ?? 'active');

        debugPrint(
            '📝 profile.factory_id=${response['factory_id']} | effective fetchedFactoryId=$fetchedFactoryId | isFactoryManager=$isFactoryManager | userEmail: $userEmail | status: $status');

        // 🚨 0. فحص حالة الحساب (إيقاف مؤقت)
        if (status == 'suspended') {
          debugPrint(
              '🚨 AuthService: User status is suspended. Disabling permissions.');
          PermissionHelper.isSuspended = true;
          await storage.write(key: 'is_suspended', value: 'true');
          // لا نطرده، نتركه يدخل التطبيق لكن بلا صلاحيات ولا مزامنة
        } else {
          PermissionHelper.isSuspended = false;
          await storage.write(key: 'is_suspended', value: 'false');
        }

        // 🚨 0.5. حفظ الإيميل في الـ profiles لتسهيل التعرف على الحساب من قبل الإدارة
        if (userEmail != null && userEmail.isNotEmpty) {
          try {
            await _supabaseClient
                .from('profiles')
                .update({'email': userEmail}).eq('id', userId);
          } catch (e) {
            debugPrint('⚠️ AuthService: Failed to update email in profile: $e');
          }
        }

        final oldFactoryId = await storage.read(key: 'factory_id');

        // 🚨 1. فحص الحسابات التي تم فك ارتباطها (كان لها مصنع وتمت إزالته)
        // ✅ إصلاح False Positive: نتحقق من فك الارتباط الفعلي فقط عند:
        //    (أ) وصلنا للسيرفر بنجاح (response != null — محقق دائماً هنا)
        //    (ب) السيرفر أعاد factory_id = null صراحةً
        //    (ج) الجهاز كان مرتبطاً بمصنع سابق (oldFactoryId != null)
        //    (د) الدور ليس super_admin أو الآدمن الرئيسي
        //
        // لا نمسح البيانات إذا كان السبب هو timeout/خطأ شبكة —
        // هذه الحالة تُعالَج في كتلة catch بالأسفل بدون استدعاء forceLogout.
        if (fetchedFactoryId == null &&
            oldFactoryId != null &&
            oldFactoryId.isNotEmpty &&
            userEmail != 'mohamedabdo9999933@gmail.com' &&
            role != 'super_admin' &&
            checkDeviceLink) {
          // تحقق إضافي: هل الحذف من الـ profile متعمد (ليس مجرد بيانات ناقصة)؟
          // نفعل ذلك بالتحقق من عدم وجود factory_id في profiles مرة ثانية بعد تأخير قصير
          debugPrint(
              '🚨 AuthService: factory_id = null من السيرفر وكان لدينا ارتباط قديم. جاري التحقق المزدوج...');
          await Future.delayed(const Duration(seconds: 1));
          try {
            final confirmResponse = await _supabaseClient
                .from('profiles')
                .select('factory_id')
                .eq('id', userId)
                .maybeSingle();

            final confirmedFactoryId =
                confirmResponse?['factory_id']?.toString();
            if (confirmedFactoryId == null) {
              debugPrint(
                  '🚨 AuthService: تأكيد فك الارتباط. سيتم مسح البيانات.');
              await KillSwitchService.instance.forceLogout(
                reason:
                    'تم فك ارتباط حسابك بالمصنع. يرجى الانتظار حتى يتم ربطك بمصنع جديد.',
                clearProfileFactoryId: false,
              );
              _state = UserState.unauthenticated().copyWith(
                errorMessage: 'تم فك ارتباط حسابك.',
              );
              notifyListeners();
              return; // 🛑 إيقاف استكمال عملية تسجيل الدخول
            } else {
              // السيرفر أعاد قيمة صحيحة في التحقق الثاني — كان timeout أو race condition
              debugPrint(
                  'ℹ️ AuthService: factory_id موجود في التحقق الثاني ($confirmedFactoryId). تجاهل false positive.');
            }
          } catch (confirmErr) {
            // فشل التحقق المزدوج — الغالب أنه مشكلة شبكة. لا نمسح البيانات.
            debugPrint(
                '⚠️ AuthService: فشل التحقق المزدوج ($confirmErr). الإبقاء على بيانات الجهاز.');
          }
        } // نهاية if (fetchedFactoryId == null)

        // انتظار أي عملية تبديل مصنع جارية بالتوازي من تدفق تسجيل دخول آخر
        if (_isSwitchingFactory) {
          debugPrint('⏳ AuthService: انتظار انتهاء تبديل المصنع الجاري...');
          await _factorySwitchCompleter?.future;
        }

        final currentStoredFactoryId = await storage.read(key: 'factory_id');

        // 🚨 2. مسح البيانات إذا تغير المصنع لمنع تسريب بيانات المصنع القديم
        if (currentStoredFactoryId != null &&
            currentStoredFactoryId != fetchedFactoryId &&
            fetchedFactoryId != null) {
          await _handleFactorySwitch(
            oldFactoryId: currentStoredFactoryId,
            newFactoryId: fetchedFactoryId,
            storage: storage,
          );
        }

        // 🚨 3. فحص حالة المصنع (موقوف أم لا) لجميع المستخدمين بما فيهم المدراء
        if (fetchedFactoryId != null) {
          try {
            final factoryRecord = await _supabaseClient
                .from('factories')
                .select('status')
                .eq('factory_id', fetchedFactoryId)
                .single();

            if (factoryRecord['status'] == 'suspended') {
              debugPrint(
                  '🚨 AuthService: المصنع موقوف مؤقتاً. سيتم منع الدخول ومسح البيانات.');
              await KillSwitchService.instance.forceLogout(
                reason:
                    'تم إيقاف هذا المصنع مؤقتاً. يرجى مراجعة الإدارة العليا.',
                clearProfileFactoryId: false,
              );

              _state = UserState.unauthenticated().copyWith(
                errorMessage:
                    'تم إيقاف هذا المصنع مؤقتاً. يرجى مراجعة الإدارة العليا.',
              );
              notifyListeners();
              return;
            }
          } on PostgrestException catch (e) {
            if (e.code == 'PGRST116') {
              debugPrint(
                  '🚨 AuthService: تم حجب المصنع بواسطة سياسات الأمان (RLS). سيتم منع الدخول ومسح البيانات.');
              await KillSwitchService.instance.forceLogout(
                reason:
                    'تم إيقاف هذا المصنع مؤقتاً. يرجى مراجعة الإدارة العليا.',
                clearProfileFactoryId: false,
              );

              _state = UserState.unauthenticated().copyWith(
                errorMessage:
                    'تم إيقاف هذا المصنع مؤقتاً. يرجى مراجعة الإدارة العليا.',
              );
              notifyListeners();
              return;
            }
            debugPrint(
                '⚠️ AuthService check factory status PostgrestException: $e');
          } catch (e) {
            debugPrint('⚠️ AuthService check factory status error: $e');
          }
        }

        // 🚨 4. فحص is_device_linked
        if (checkDeviceLink) {
          if (role != 'admin' && userEmail != null && userEmail.isNotEmpty) {
            try {
              final workerRecord = await _supabaseClient
                  .from('workers')
                  .select('is_device_linked')
                  .eq('email', userEmail)
                  .maybeSingle();
              if (workerRecord != null) {
                final isLinked =
                    workerRecord['is_device_linked'] as bool? ?? true;
                if (!isLinked) {
                  debugPrint(
                      '🚨 AuthService: هذا الحساب تم فك ارتباطه من الإدارة! مسح البيانات ومنع الدخول...');
                  await _supabaseClient
                      .from('profiles')
                      .update({'factory_id': null}).eq('id', userId);

                  await KillSwitchService.instance.forceLogout(
                    reason: 'تم فك ارتباطك بهذا المصنع. يرجى مراجعة الإدارة.',
                    clearProfileFactoryId: true,
                  );
                  _state = UserState.unauthenticated().copyWith(
                    errorMessage:
                        'تم فك ارتباطك بهذا المصنع. يرجى مراجعة الإدارة.',
                  );
                  notifyListeners();
                  return;
                }
              }
            } catch (e) {
              debugPrint('⚠️ AuthService check is_device_linked error: $e');
            }
          }
        } else {
          debugPrint(
              'ℹ️ AuthService._fetchAndStoreUserData: تخطي فحص is_device_linked (تحديث دوري)');
        }

        _factoryId = fetchedFactoryId;
        debugPrint('📝 _factoryId (fetchedFactoryId): $_factoryId');
        if (_factoryId != null) {
          debugPrint('📝 حفظ factory_id في SafeSecureStorage: $_factoryId');
          await storage.write(key: 'factory_id', value: _factoryId!);
          if (Hive.isBoxOpen('pairing_vault')) {
            debugPrint('📝 حفظ factory_id in pairing_vault: $_factoryId');
            await Hive.box('pairing_vault').put('factory_id', _factoryId!);
          }
          if (Hive.isBoxOpen('settings')) {
            debugPrint('📝 حفظ factory_id in Hive settings: $_factoryId');
            await Hive.box('settings').put('factory_id', _factoryId!);
          }
        }
        // ✅ إذا كان _factoryId == null لأن profiles.factory_id == null وليس بسبب فك الارتباط، نحتفظ بالقيمة المحلية المخزّنة
        else if (_factoryId == null && !checkDeviceLink) {
          // إعادة القراءة من Secure Storage لتجنب فقدان factory_id المحلي
          final cached = await storage.read(key: 'factory_id');
          if (cached != null && cached.isNotEmpty) {
            _factoryId = cached;
            debugPrint(
                'ℹ️ AuthService: احتفظ بـ factory_id المحلي ($cached) لأن profiles.factory_id = null وتحديث دوري.');
          }
        }

        _state = _state.copyWith(role: role);
        debugPrint('📝 _state.role updated to: ${_state.role}');

        if (Hive.isBoxOpen('settings')) {
          Hive.box('settings').put('is_user_logged_in', true);
        }

        notifyListeners();
        debugPrint('📝 notifyListeners() called');

        // تفعيل Real-time channels والمزامنة المبدئية بعد تخزين factory_id
        debugPrint('📝 calling SyncService.instance.initialize()...');
        await SyncService.instance.initialize();
        debugPrint('✅ SyncService.instance.initialize() completed');

        // 🔔 رفع FCM Token للعامل بعد التهيئة الناجحة (Android فقط)
        // نُرسل التوكن بعد المزامنة لضمان وجود سجل العامل في Supabase
        if (userEmail != null && userEmail.isNotEmpty) {
          unawaited(PushNotificationService.uploadToken(userEmail));
        }
      } else {
        // Profile not found (could be due to RLS policies blocking the select)
        debugPrint(
            '🚨 AuthService: لم يتم العثور على ملف المستخدم (RLS Block). المصنع موقوف أو الحساب محذوف!');

        final localFactoryId = await storage.read(key: 'factory_id');

        // ✅ الأولوية لمدير المصنع (manager_email): الفحص تم مسبقاً في أعلى
        // الدالة، لذا يُعيَّن الدور admin والمصنع الصحيح فوراً حتى لو كان
        // profile مفقوداً/محجوباً بـ RLS أو وُجد factory_id محلي قديم.
        if (isFactoryManager && managerFactoryId != null) {
          debugPrint(
              '✅ (else) isFactoryManager=true | managerFactoryId=$managerFactoryId');
          // المدير الجديد - تعيين الدور والـ factory_id
          _factoryId = managerFactoryId;
          _state = _state.copyWith(role: 'admin');
          debugPrint('📝 (else) _factoryId=$_factoryId | _state.role=admin');

          debugPrint('📝 (else) حفظ user_role في SafeSecureStorage: admin');
          await storage.write(key: 'user_role', value: 'admin');
          debugPrint(
              '📝 (else) حفظ factory_id في SafeSecureStorage: $managerFactoryId');
          await storage.write(key: 'factory_id', value: managerFactoryId);

          if (Hive.isBoxOpen('settings')) {
            debugPrint('📝 (else) حفظ user_role في Hive settings: admin');
            Hive.box('settings').put('user_role', 'admin');
            debugPrint(
                '📝 (else) حفظ factory_id في Hive settings: $managerFactoryId');
            Hive.box('settings').put('factory_id', managerFactoryId);
            Hive.box('settings').put('is_user_logged_in', true);
          }
          if (Hive.isBoxOpen('pairing_vault')) {
            debugPrint(
                '📝 (else) حفظ factory_id in pairing_vault: $managerFactoryId');
            await Hive.box('pairing_vault').put('factory_id', managerFactoryId);
          }

          notifyListeners();
          debugPrint('📝 (else) notifyListeners() called');

          // تفعيل Real-time channels والمزامنة المبدئية
          debugPrint('📝 (else) calling SyncService.instance.initialize()...');
          await SyncService.instance.initialize();
          debugPrint('✅ (else) SyncService.instance.initialize() completed');
        } else if (localFactoryId == null) {
          debugPrint(
              'ℹ️ (else) AuthService: حساب جديد. السماح بالدخول وتعيين role كـ employee.');
          _factoryId = null;
          _state = _state.copyWith(role: 'employee');
          debugPrint('📝 (else) _factoryId=null | _state.role=employee');

          if (Hive.isBoxOpen('settings')) {
            Hive.box('settings').put('is_user_logged_in', true);
          }
          notifyListeners();
        } else {
          await KillSwitchService.instance.forceLogout(
            reason:
                'تم إيقاف هذا المصنع أو سحب صلاحياتك. يرجى مراجعة الإدارة العليا.',
            clearProfileFactoryId: false,
          );

          _state = UserState.unauthenticated().copyWith(
            errorMessage:
                'تم إيقاف هذا المصنع أو سحب صلاحياتك. يرجى مراجعة الإدارة العليا.',
          );
          notifyListeners();
        }
      }
    } on PostgrestException catch (e) {
      if (e.code == 'PGRST116') {
        debugPrint('🚨 AuthService: PostgrestException PGRST116. RLS blocked.');
        final localFactoryId =
            await const SafeSecureStorage().read(key: 'factory_id');

        if (localFactoryId == null) {
          // 🚨 التحقق من جدول factories: هل هذا البريد مسجل كـ manager_email لمصنع نشط؟
          bool isFactoryManager = false;
          String? managerFactoryId;
          final currentUserEmail = _supabaseClient.auth.currentUser?.email;

          if (currentUserEmail != null && currentUserEmail.isNotEmpty) {
            final managerFactory = await _findManagedFactory(currentUserEmail,
                tag: 'AuthService (PGRST116)');

            if (managerFactory != null) {
              final factoryStatus = managerFactory['status']?.toString();
              debugPrint(
                  '🔍 AuthService (PGRST116): العثور على مصنع | factory_id=${managerFactory['factory_id']} | status=$factoryStatus');
              if (factoryStatus == 'active') {
                managerFactoryId = managerFactory['factory_id']?.toString();
                isFactoryManager = true;

                // إنشاء profile للمدير الجديد
                await _supabaseClient.from('profiles').upsert({
                  'id': userId,
                  'email': currentUserEmail,
                  'factory_id': managerFactoryId,
                  'role': 'admin',
                  'status': 'active'
                });
                debugPrint(
                    '✅ AuthService (PGRST116): User is a factory manager! Created profile with admin role for factory $managerFactoryId.');
              } else {
                debugPrint(
                    '⚠️ AuthService (PGRST116): User email matches manager_email but factory is not active (status=$factoryStatus).');
              }
            }
          }

          if (isFactoryManager && managerFactoryId != null) {
            // المدير الجديد - تعيين الدور والـ factory_id
            _factoryId = managerFactoryId;
            _state = _state.copyWith(role: 'admin');

            const storage = SafeSecureStorage();
            await storage.write(key: 'user_role', value: 'admin');
            await storage.write(key: 'factory_id', value: managerFactoryId);

            if (Hive.isBoxOpen('settings')) {
              Hive.box('settings').put('user_role', 'admin');
              Hive.box('settings').put('factory_id', managerFactoryId);
              Hive.box('settings').put('is_user_logged_in', true);
            }
            if (Hive.isBoxOpen('pairing_vault')) {
              await Hive.box('pairing_vault')
                  .put('factory_id', managerFactoryId);
            }

            notifyListeners();

            // تفعيل Real-time channels والمزامنة المبدئية
            await SyncService.instance.initialize();
          } else {
            debugPrint(
                'ℹ️ AuthService: حساب جديد (Caught Exception). السماح بالدخول وتعيين role كـ employee.');
            _factoryId = null;
            _state = _state.copyWith(role: 'employee');

            if (Hive.isBoxOpen('settings')) {
              Hive.box('settings').put('is_user_logged_in', true);
            }
            notifyListeners();
          }
        } else {
          await KillSwitchService.instance.forceLogout(
            reason:
                'تم إيقاف هذا المصنع أو سحب صلاحياتك. يرجى مراجعة الإدارة العليا.',
            clearProfileFactoryId: false,
          );
          _state = UserState.unauthenticated().copyWith(
            errorMessage:
                'تم إيقاف هذا المصنع أو سحب صلاحياتك. يرجى مراجعة الإدارة العليا.',
          );
          notifyListeners();
        }
      } else {
        debugPrint('Error fetching user data: $e');
      }
    } catch (e) {
      debugPrint('Error fetching user data: $e');
    }
  }

  Future<void> _clearUserData() async {
    const storage = SafeSecureStorage();
    // ✅ إصلاح: لا نحذف factory_id هنا لأنه مخزَّن في pairing_vault الدائم
    // factory_id يُحذف فقط عند: (أ) forceLogout من الإدارة، (ب) تسجيل الخروج الصريح مع unlinkFactory
    await storage.delete(key: 'user_role');
    _factoryId = null;
    // إلغاء Real-time channels عند تسجيل الخروج
    unawaited(SyncService.instance.dispose());
  }

  /// 📧 تسجيل الدخول بالبريد الإلكتروني وكلمة المرور
  Future<String?> signIn(
      {required String email, required String password}) async {
    _state = _state.copyWith(isLoading: true, errorMessage: null);
    notifyListeners();

    try {
      final res = await _supabaseClient.auth.signInWithPassword(
        email: email,
        password: password,
      );

      if (res.session != null) {
        // ننتظر تحميل بيانات المستخدم وحالة المصنع بدلاً من الاعتماد على الخلفية
        await _fetchAndStoreUserData(res.session!.user.id);

        if (!isAuthenticated || _state.errorMessage != null) {
          return _state.errorMessage ?? 'عفواً، لا يمكن تسجيل الدخول.';
        }
      }

      _state = _state.copyWith(isLoading: false);
      notifyListeners();
      return null; // نجاح
    } on AuthException catch (e) {
      _state = _state.copyWith(isLoading: false, errorMessage: e.message);
      notifyListeners();
      return e.message;
    } catch (e) {
      _state = _state.copyWith(
          isLoading: false, errorMessage: 'حدث خطأ غير متوقع: $e');
      notifyListeners();
      return 'حدث خطأ غير متوقع: $e';
    }
  }

  /// 🌐 تسجيل الدخول عبر Google (Android & Windows)
  Future<String?> signInWithGoogle({required String webClientId}) async {
    _state = _state.copyWith(isLoading: true, errorMessage: null);
    notifyListeners();

    try {
      if (!kIsWeb && Platform.isAndroid) {
        await _signInWithGoogleAndroid(webClientId: webClientId);
      } else if (!kIsWeb && Platform.isWindows) {
        await _signInWithGoogleWindows();
      } else {
        // افتراضي للأنظمة الأخرى
        await _signInWithGoogleWindows();
      }

      // في حالة الـ Android، إذا نجحنا ستكون الـ session موجودة هنا
      // أما في الويندوز (PKCE)، ستتغير الحالة لاحقاً عبر onAuthStateChange
      _state = _state.copyWith(isLoading: false);
      notifyListeners();
      return null;
    } on AuthException catch (e) {
      _state = _state.copyWith(isLoading: false, errorMessage: e.message);
      notifyListeners();
      return e.message;
    } catch (e) {
      _state = _state.copyWith(
          isLoading: false, errorMessage: 'حدث خطأ غير متوقع: $e');
      notifyListeners();
      return 'حدث خطأ غير متوقع: $e';
    }
  }

  Future<void> _signInWithGoogleAndroid({required String webClientId}) async {
    final g_sign_in.GoogleSignIn googleSignIn = g_sign_in.GoogleSignIn(
      serverClientId: webClientId,
    );

    final googleUser = await googleSignIn.signIn();
    if (googleUser == null) {
      throw const AuthException('تم إلغاء تسجيل الدخول');
    }

    final googleAuth = await googleUser.authentication;
    final accessToken = googleAuth.accessToken;
    final idToken = googleAuth.idToken;

    if (accessToken == null || idToken == null) {
      throw const AuthException('لم يتم العثور على Access Token أو ID Token.');
    }

    final res = await _supabaseClient.auth.signInWithIdToken(
      provider: OAuthProvider.google,
      idToken: idToken,
      accessToken: accessToken,
    );

    if (res.session != null) {
      await _fetchAndStoreUserData(res.session!.user.id);
    }
  }

  Future<void> _signInWithGoogleWindows() async {
    // فتح متصفح الويندوز الافتراضي للتسجيل
    await _supabaseClient.auth
        .signInWithOAuth(
          OAuthProvider.google,
          redirectTo: 'smartsheet://login-callback/',
          authScreenLaunchMode: LaunchMode.externalApplication,
        )
        .timeout(const Duration(seconds: 30));
  }

  /// تحديث البيانات من السيرفر (مسح التخزين المؤقت)
  Future<String?> refreshUserData() async {
    final user = _supabaseClient.auth.currentUser;
    if (user == null) return "يرجى تسجيل الدخول أولاً";

    _state = _state.copyWith(isLoading: true);
    notifyListeners();

    try {
      final oldRole = _state.role;
      const storage = SafeSecureStorage();
      final oldFactoryId = await storage.read(key: 'factory_id');

      // ✅ إصلاح: عند التحديث الدوري، لا نمسح factory_id ولا نتحقق من is_device_linked
      // (تحقيق الجهاز يتم فقط عند تسجيل الدخول الأولي)
      await storage.delete(
          key: 'user_role'); // فقط الدور يُعاد جلبه، ليس factory_id

      // جلب البيانات من السيرفر بدون فحص is_device_linked (لمنع مسح factory_id بالخطأ)
      await _fetchAndStoreUserData(user.id, checkDeviceLink: false);

      final newRole = _state.role;
      final newFactoryId = await storage.read(key: 'factory_id');

      _state = _state.copyWith(isLoading: false);
      notifyListeners();

      if ((oldRole != null && oldRole != newRole) ||
          (oldFactoryId != null &&
              newFactoryId != null &&
              oldFactoryId != newFactoryId)) {
        // ✅ تغيير حقيقي في المصنع — تسجيل خروج للمزامنة الكاملة
        await signOut();
        return "⚠️ تم اكتشاف تغيير في الصلاحيات أو المصنع.\nتم تسجيل الخروج تلقائياً لضمان سلامة البيانات.";
      }

      return null; // نجاح التحديث بدون تغييرات حرجية
    } catch (e) {
      _state = _state.copyWith(isLoading: false);
      notifyListeners();
      return "فشل التحديث: $e";
    }
  }

  /// 🔗 ربط الموظف بمصنع جديد عبر QR Code أو كود يدوي
  ///
  /// [joinRequestCode] = كود طلب الانضمام (إن وُجد) — يُمرَّر لـ
  /// KillSwitchService.registerDevice لتجربة RPC link_approved_worker_device أولاً.
  Future<String?> linkToFactory(String inputCode,
      {String? joinRequestCode}) async {
    _state = _state.copyWith(isLoading: true, errorMessage: null);
    notifyListeners();

    try {
      final user = _supabaseClient.auth.currentUser;
      if (user == null) {
        throw Exception('المستخدم غير مسجل الدخول');
      }

      String factoryId = inputCode.trim();

      // إذا كان الكود قصيراً (6 خانات أو أقل)، نتحقق من خدمة الربط
      if (factoryId.length <= 6) {
        final pairingResult = await PairingService().verifyAndLink(factoryId);

        if (pairingResult != null && pairingResult['success'] == true) {
          factoryId = pairingResult['factory_id'];
          debugPrint('✅ Resolved pairing code $inputCode to $factoryId');
        } else {
          throw Exception(pairingResult?['error'] ??
              'كود الربط غير صحيح أو منتهي الصلاحية');
        }
      }

      // تحديث أو إنشاء ملف المستخدم في قاعدة البيانات
      await _supabaseClient.from('profiles').upsert({
        'id': user.id,
        'factory_id': factoryId,
        'role': 'employee',
      });

      // تسجيل وتفعيل ارتباط الجهاز في جدول workers في Supabase
      if (user.email != null && user.email!.isNotEmpty) {
        await KillSwitchService.instance.registerDevice(
          email: user.email!,
          factoryId: factoryId,
          joinRequestCode: joinRequestCode,
        );
      }

      // تحديث الجلسة والبيانات لتفعيل الهوية الجديدة فوراً
      await refreshUserData();

      _state = _state.copyWith(isLoading: false);
      notifyListeners();
      return null; // نجاح
    } catch (e) {
      _state = _state.copyWith(isLoading: false, errorMessage: 'فشل الربط: $e');
      notifyListeners();
      return 'فشل الربط: $e';
    }
  }

  /// 🔗 ربط جهاز عامل معتمد بالمصنع بهوية Supabase حقيقية.
  ///
  /// للعامل غير المسجل بحساب بريد إلكتروني بعد اعتماد طلب انضمامه
  /// من مدير المصنع. الخطوات (بالترتيب، وكل خطوة شرط للي بعدها):
  ///   1. إنشاء/إعادة استخدام جلسة Anonymous Auth (auth.uid صالح).
  ///   2. ربط خادمي عبر RPC link_approved_worker_device (داخل
  ///      KillSwitchService.registerDevice) — يتحقق من الطلب المعتمد
  ///      ويستهلكه مرة واحدة ويربط workers + profiles(role=employee).
  ///      بدون نجاحه لا تُكتب أي أعلام ربط محلية.
  ///   3. التحقق من صف profiles (نفس المصنع، role=employee).
  ///   4. كتابة أعلام الربط المحلية + تفعيل بوابة الجهاز.
  ///   5. تنزيل بيانات المصنع فعليًا عبر SyncService.initialize()
  ///      (تنزيل مبدئي لكل جدول) ثم فحص قراءة RLS قابل للتحقق.
  ///
  /// عند فشل أي خطوة يُرجع رسالة خطأ عربية دون ترك ربط محلي وهمي،
  /// ويمكن إعادة المحاولة بأمان (الربط الخادمي idempotent لنفس
  /// uid+device).
  Future<String?> linkDeviceToFactory({
    required String factoryId,
    String? workerEmail,
    String? workerName,
    String? joinRequestCode,
  }) async {
    try {
      final cleanFactoryId = factoryId.trim();
      if (cleanFactoryId.isEmpty) {
        throw Exception('معرّف المصنع فارغ');
      }
      final cleanEmail = workerEmail?.trim() ?? '';
      final cleanCode = joinRequestCode?.trim() ?? '';
      if (cleanEmail.isEmpty || cleanCode.isEmpty) {
        return 'تعذر إتمام الربط: لا يوجد طلب انضمام معتمد لهذا الجهاز';
      }

      debugPrint(
          '🔗 AuthService.linkDeviceToFactory: بدء | factoryId=$cleanFactoryId | workerEmail=$cleanEmail | joinRequestCode=$cleanCode');

      // ─── 1) هوية الجهاز: جلسة Anonymous Auth ─────────────────────
      final currentUser = _supabaseClient.auth.currentUser;
      final isRegisteredUser = currentUser != null &&
          currentUser.appMetadata['provider'] != 'anonymous';
      if (isRegisteredUser) {
        // حماية: هذا المسار لأجهزة العمال المجهولة فقط؛ المسجل يربط
        // عبر linkToFactory حتى لا تُستبدل عضويته أبدًا بـ employee.
        return 'هذا الجهاز مسجل بحساب — لا يمكن ربطه كهوية جهاز عامل';
      }
      if (currentUser == null) {
        try {
          await _supabaseClient.auth.signInAnonymously();
        } on AuthException catch (e) {
          return 'تعذر إنشاء هوية جهاز العامل في السحابة '
              '(تأكد من تفعيل Anonymous Auth): ${e.message}';
        }
      }
      final uid = _supabaseClient.auth.currentUser?.id;
      if (uid == null || uid.isEmpty) {
        return 'تعذر إنشاء جلسة جهاز العامل في السحابة';
      }
      debugPrint(
          '🔗 AuthService.linkDeviceToFactory: جلسة جهاز عامل جاهزة | uid=$uid');

      // ─── 2) الربط الخادمي (RPC) — شرط قبل أي كتابة محلية ─────────
      final linked = await KillSwitchService.instance.registerDevice(
        email: cleanEmail,
        factoryId: cleanFactoryId,
        joinRequestCode: cleanCode,
      );
      if (!linked) {
        return 'تعذر ربط الجهاز بالعامل المعتمد في السحابة. '
            'تأكد من اعتماد طلب الانضمام ثم أعد المحاولة.';
      }

      // ─── 3) التحقق من العضوية في profiles ────────────────────────
      final profile = await _supabaseClient
          .from('profiles')
          .select('factory_id, role')
          .eq('id', uid)
          .maybeSingle();
      if (profile == null ||
          profile['factory_id']?.toString() != cleanFactoryId ||
          profile['role']?.toString() != 'employee') {
        return 'تم ربط العامل لكن لم يتم إنشاء عضوية الجهاز '
            'بالمصنع بعد. أعد المحاولة.';
      }

      // ─── 4) أعلام الربط المحلية (بعد نجاح الخادم فقط) ────────────
      const storage = SafeSecureStorage();
      final cleanWorkerName = workerName?.trim() ?? '';
      if (cleanWorkerName.isNotEmpty) {
        await storage.write(key: 'linked_worker_name', value: cleanWorkerName);
      }
      await storage.write(key: 'factory_id', value: cleanFactoryId);
      await storage.write(key: 'is_device_linked', value: 'true');
      await storage.write(key: 'user_role', value: 'employee');
      await storage.write(key: 'linked_worker_email', value: cleanEmail);

      // ✅ تفعيل بوابة الجهاز (Gatekeeper bypass) — بدونها يعود التطبيق
      // إلى شاشة إدخال QR/الكود بعد Hot Restart رغم نجاح الربط.
      await storage.write(key: 'is_device_unlocked', value: 'true');
      await storage.write(key: 'has_valid_code', value: 'true');
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setBool('is_device_unlocked', true);
        await prefs.setBool('has_valid_code', true);
      } catch (_) {}
      if (Hive.isBoxOpen(SafeSecureStorage.pairingVaultBoxName)) {
        final vaultBox = Hive.box(SafeSecureStorage.pairingVaultBoxName);
        await vaultBox.put('is_device_unlocked', true);
        await vaultBox.put('has_valid_code', true);
      }
      if (Hive.isBoxOpen('settings')) {
        final settingsBox = Hive.box('settings');
        await settingsBox.put('is_device_unlocked', true);
        await settingsBox.put('has_valid_code', true);
      }

      _factoryId = cleanFactoryId;
      _state = _state.copyWith(role: 'employee');
      notifyListeners();

      debugPrint(
          '🔎 AuthService.linkDeviceToFactory: حالة الربط بعد الحفظ | factory_id=$cleanFactoryId | uid=$uid | role=employee');

      // ─── 5) تنزيل بيانات المصنع فعليًا + فحص تحقق ────────────────
      // SyncService.initialize() ينفّذ التنزيل المبدئي لكل جدول
      // (جلسات حية، عملاء، عمال، تقارير، آلات...) كلٌّ في try/catch
      // مستقل، ثم يفتح قنوات Realtime. نجاح إنشاء القنوات وحده ليس
      // دليل تنزيل — لذا نتحقق بقراءة فعلية محكومة بـ RLS.
      await SyncService.instance.initialize();
      try {
        await _supabaseClient
            .from('workers')
            .select('id')
            .eq('factory_id', cleanFactoryId)
            .limit(1);
      } catch (e) {
        return 'تم ربط الجهاز بالمصنع لكن تعذر تنزيل بيانات المصنع: $e';
      }

      debugPrint(
          '✅ AuthService.linkDeviceToFactory: تم ربط هوية الجهاز وتنزيل بيانات المصنع $cleanFactoryId');
      return null;
    } catch (e) {
      debugPrint('❌ AuthService.linkDeviceToFactory: $e');
      return 'فشل ربط الجهاز بالمصنع: $e';
    }
  }

  /// 📝 إنشاء حساب جديد (تسجيل)
  Future<String?> signUp(
      {required String email, required String password}) async {
    // 1. بدء التحميل
    _state = _state.copyWith(isLoading: true, errorMessage: null);
    notifyListeners();

    try {
      final response = await _supabaseClient.auth.signUp(
        email: email,
        password: password,
        // 💡 إضافة رابط إعادة التوجيه لفتح التطبيق عند الضغط على زر التفعيل في الإيميل
        emailRedirectTo: 'io.supabase.flutter://login-callback/',
      );

      // 2. إيقاف التحميل فوراً عند استلام رد من السيرفر
      _state = _state.copyWith(isLoading: false);
      notifyListeners();

      if (response.session == null) {
        // 💡 رسالة واضحة للمستخدم وتوجيهه للجيميل
        return '✅ تم إنشاء الحساب بنجاح!\n\nيرجى فتح بريدك الإلكتروني (Gmail) الآن والضغط على رابط التفعيل لتتمكن من الدخول إلى التطبيق.';
      }

      return null; // نجاح (في حال كان التفعيل التلقائي مفعلاً في Supabase)
    } on AuthException catch (e) {
      _state = _state.copyWith(isLoading: false, errorMessage: e.message);
      notifyListeners();
      return e.message;
    } catch (e) {
      _state = _state.copyWith(
          isLoading: false, errorMessage: 'حدث خطأ غير متوقع: $e');
      notifyListeners();
      return 'حدث خطأ غير متوقع: $e';
    }
  }

  /// � إعادة تعيين كلمة المرور
  Future<String?> resetPassword({required String email}) async {
    _state = _state.copyWith(isLoading: true, errorMessage: null);
    notifyListeners();

    try {
      await _supabaseClient.auth.resetPasswordForEmail(
        email,
        redirectTo: 'io.supabase.smartsheet://reset-callback/',
      );
      _state = _state.copyWith(isLoading: false);
      notifyListeners();

      return null; // ✅ null = نجاح (الاتفاقية الصحيحة)
    } on AuthException catch (e) {
      _state = _state.copyWith(isLoading: false, errorMessage: e.message);
      notifyListeners();
      return e.message;
    } catch (e) {
      _state = _state.copyWith(
          isLoading: false, errorMessage: 'حدث خطأ غير متوقع: $e');
      notifyListeners();
      return 'حدث خطأ غير متوقع: $e';
    }
  }

  /// � تحديث كلمة المرور الجديدة
  Future<String?> updatePassword({required String newPassword}) async {
    _state = _state.copyWith(isLoading: true, errorMessage: null);
    notifyListeners();

    try {
      await _supabaseClient.auth.updateUser(
        UserAttributes(password: newPassword),
      );
      _state = _state.copyWith(isLoading: false);
      notifyListeners();

      return '✅ تم تحديث كلمة المرور بنجاح';
    } on AuthException catch (e) {
      _state = _state.copyWith(isLoading: false, errorMessage: e.message);
      notifyListeners();
      return e.message;
    } catch (e) {
      _state = _state.copyWith(
          isLoading: false, errorMessage: 'حدث خطأ غير متوقع: $e');
      notifyListeners();
      return 'حدث خطأ غير متوقع: $e';
    }
  }

  /// �🚪 تسجيل الخروج
  Future<void> signOut() async {
    _state = _state.copyWith(isLoading: true, errorMessage: null);
    notifyListeners();
    try {
      if (!kIsWeb && Platform.isAndroid) {
        try {
          await g_sign_in.GoogleSignIn().signOut();
        } catch (_) {}
      }

      if (Hive.isBoxOpen('settings')) {
        await Hive.box('settings').put('is_user_logged_in', false);
      }
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setBool('is_user_logged_in', false);
      } catch (_) {}

      // مسح الصناديق المحلية بالكامل عند تسجيل الخروج لحماية البيانات
      await KillSwitchService.instance.forceLogout(
        clearProfileFactoryId: false,
        reason: 'تم تسجيل الخروج بنجاح',
      );

      // العودة الإجبارية لشاشة تسجيل الدخول
      Future.microtask(() {
        navigatorKey.currentState
            ?.pushNamedAndRemoveUntil('/auth-screen', (route) => false);
      });
    } catch (e) {
      _state = UserState.unauthenticated()
          .copyWith(errorMessage: 'فشل تسجيل الخروج: $e');
      notifyListeners();
    }
  }

  @override
  void dispose() {
    unawaited(_windowsDeepLinkSubscription?.cancel());
    super.dispose();
  }

  /// 🔓 فك ارتباط الجهاز بالمصنع الحالي (مسح factory_id محلياً ومن السيرفر)
  Future<void> unlinkFactory() async {
    const storage = SafeSecureStorage();
    await storage.delete(key: 'factory_id');
    _factoryId = null;

    // إيقاف القنوات
    unawaited(SyncService.instance.dispose());

    // تحديث قاعدة البيانات لمسح factory_id من حساب المستخدم
    try {
      final user = _supabaseClient.auth.currentUser;
      if (user != null) {
        await _supabaseClient
            .from('profiles')
            .update({'factory_id': null}).eq('id', user.id);
      }
    } catch (e) {
      debugPrint('Error clearing factory_id from profiles: $e');
    }

    notifyListeners();
  }
}
