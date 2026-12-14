import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'dart:async';
import 'package:smart_sheet/services/backup_service.dart';
import 'package:smart_sheet/widgets/qr_scanner_modal.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:smart_sheet/screens/auth_screen.dart';
import 'package:smart_sheet/utils/ui_utils.dart';
import 'package:provider/provider.dart';
import 'package:smart_sheet/services/auth_service.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:smart_sheet/services/safe_secure_storage.dart';
import 'package:smart_sheet/services/supabase_manager.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:smart_sheet/services/sync_service.dart';
import 'package:smart_sheet/services/pairing_service.dart';
import 'package:smart_sheet/services/join_request_service.dart';
import 'package:smart_sheet/screens/worker_join_waiting_screen.dart';
import 'package:smart_sheet/utils/permission_helper.dart';
import 'package:smart_sheet/utils/device_manager.dart';
import 'package:shared_preferences/shared_preferences.dart';

enum _BackupAction {
  none,
  cloudUpload,
  cloudRestore,
  localBackup,
  localRestore,
  generateCode,
  linkFactory,
}

/// قرار تفعيل زر الاستعادة السحابية — مصدر وحيد يتحكم معًا في
/// التعطيل (onPressed) واللون والتسمية حتى لا يختلف الشكل عن الحالة.
///
/// - مع ZIP صالح: المسار القديم كما هو (جلسة أي نوع أو ربط محلي قديم).
/// - بلا ZIP: تنزيل بيانات المصنع من السحابة — يتاح لجلسة صالحة ذات
///   عضوية معتمدة (profiles)، أو لجهاز مرتبط محليًا ليحاول إصلاح
///   هويته خادميًا عند الضغط (التحقق الفعلي قبل أي تنزيل داخل
///   `_handleCloudRestore`؛ لا تنزيل بمجرد factory_id محلي).
@visibleForTesting
bool cloudRestoreEnabled({
  required bool hasBackup,
  required bool hasSession,
  required bool hasFactoryMembership,
  required bool isLinkedToFactory,
}) {
  if (hasBackup) return hasSession || isLinkedToFactory;
  return (hasSession && hasFactoryMembership) || isLinkedToFactory;
}

class BackupRestoreScreen extends StatefulWidget {
  static const routeName = '/backup-restore';
  const BackupRestoreScreen({super.key});

  @override
  State<BackupRestoreScreen> createState() => _BackupRestoreScreenState();
}

class _BackupRestoreScreenState extends State<BackupRestoreScreen> {
  final BackupService _backupService = BackupService();
  _BackupAction _activeAction = _BackupAction.none;
  bool get _isBusy => _activeAction != _BackupAction.none;
  bool _isRefreshing = false;
  String? _message;
  bool _hasBackup = false;
  bool _isAuthenticated = false;
  bool _hasSession = false;
  bool _hasFactoryMembership = false;

  @override
  void initState() {
    super.initState();
    _checkAuthenticationStatus();
    _checkBackupExists();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _resumePendingJoinRequest();
    });
  }

  /// استئناف طلب انضمام معلّق (إن وُجد) وعرض شاشة الانتظار مباشرة.
  Future<void> _resumePendingJoinRequest() async {
    try {
      final pending = await JoinRequestService().loadPendingRequest();
      final code = pending?['code']?.toString();
      if (code == null || code.isEmpty) return;

      final status = await JoinRequestService().getRequestStatus(code);
      if (!mounted) return;
      final s = status['status']?.toString();
      if (s == 'pending' || s == 'approved') {
        Navigator.of(context).push(
          MaterialPageRoute(
            settings:
                const RouteSettings(name: WorkerJoinWaitingScreen.routeName),
            builder: (_) => WorkerJoinWaitingScreen(requestCode: code),
          ),
        );
      } else {
        await JoinRequestService().clearPendingRequest();
      }
    } catch (_) {}
  }

  Future<void> _checkAuthenticationStatus() async {
    final user = Supabase.instance.client.auth.currentUser;
    // _isAuthenticated تعني حسابًا مسجلًا (بريد/جوجل) — تُستخدم لزر
    // الرفع وأيقونة التحديث كما كانت. جلسة جهاز العامل المجهولة
    // (Anonymous) تُحسب في _hasSession وعضويتها في _hasFactoryMembership.
    final isRegistered =
        user != null && user.appMetadata['provider'] != 'anonymous';

    bool membership = false;
    if (user != null) {
      try {
        final factoryId = await SupabaseManager.getFactoryId();
        if (factoryId != null && factoryId.isNotEmpty) {
          final profile = await Supabase.instance.client
              .from('profiles')
              .select('factory_id, status')
              .eq('id', user.id)
              .maybeSingle();
          membership = profile != null &&
              profile['factory_id']?.toString() == factoryId &&
              profile['status']?.toString() != 'suspended';
        }
      } catch (_) {
        membership = false;
      }
    }

    if (mounted) {
      setState(() {
        _isAuthenticated = isRegistered;
        _hasSession = user != null;
        _hasFactoryMembership = membership;
      });
    }
  }

  // دالة فتح رابط لوحة تحكم Supabase للمطور
  Future<void> _launchSupabaseDashboard() async {
    final Uri url = Uri.parse(
        'https://supabase.com/dashboard/project/lbvaezdeaisukxqwwrmk');
    try {
      if (!await launchUrl(url, mode: LaunchMode.externalApplication)) {
        throw Exception('Could not launch $url');
      }
    } catch (e) {
      UIUtils.showInfoSnackBar(
        message: "تعذر فتح الرابط، تأكد من وجود متصفح",
        backgroundColor: Colors.redAccent,
        icon: Icons.browser_not_supported,
      );
    }
  }

  /// هل هذا الجهاز مرتبط بمصنع (جهاز عامل/مساعد) حتى لو بدون حساب Supabase؟
  /// يُستخدم للسماح بالاستعادة ضمن نطاق المصنع دون تسجيل دخول.
  bool get _isLinkedToFactory => context.read<AuthService>().isDeviceLinked;

  Future<void> _checkBackupExists() async {
    try {
      final factoryId = await SupabaseManager.getFactoryId();
      if (factoryId == null) return;

      final backups = await _backupService.listBackups();
      final backupExists = backups.any((file) => file.name.endsWith('.zip'));

      if (mounted) {
        setState(() {
          _hasBackup = backupExists;
        });
      }
    } catch (e) {
      // Ignore errors during check
    }
  }

  Future<void> _handleCloudUpload() async {
    // Double-check authentication before proceeding
    final user = Supabase.instance.client.auth.currentUser;
    if (user == null) {
      if (mounted) {
        UIUtils.showInfoSnackBar(
          message: "يجب تسجيل الدخول أولاً",
          backgroundColor: Colors.redAccent,
          icon: Icons.login_outlined,
        );
        // Redirect to auth screen
        Navigator.pushReplacementNamed(context, AuthScreen.routeName);
      }
      return;
    }

    setState(() {
      _activeAction = _BackupAction.cloudUpload;
      _message = 'جاري رفع البيانات المباشر إلى السيرفر...';
    });

    UIUtils.showInfoSnackBar(
      message:
          "بدأ الرفع المباشر لسجلات العملاء والتقارير والأرشيف إلى السحابة...",
      backgroundColor: Colors.blueAccent,
      icon: Icons.cloud_upload_outlined,
    );

    try {
      await SyncService.instance.directPushAllCustomers();
      await SyncService.instance.directPushAllReports();
      if (mounted) {
        setState(() {
          _message =
              "✅ تم الانتهاء من الرفع المباشر (العملاء + التقارير + الأرشيف) بنجاح";
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _message = "❌ فشل الرفع المباشر: $e";
        });
      }
    } finally {
      if (mounted) {
        setState(() {
          _activeAction = _BackupAction.none;
        });
      }
    }
  }

  Future<void> _handleCloudRestore() async {
    var user = Supabase.instance.client.auth.currentUser;
    final hasZip = _hasBackup;

    if (!hasZip) {
      // ─── بلا ZIP: تنزيل بيانات المصنع — تحقق قبل أي حوار/تنزيل ───
      if (user != null) {
        final fid = await SupabaseManager.getFactoryId();
        bool membershipOk = false;
        try {
          final profile = await Supabase.instance.client
              .from('profiles')
              .select('factory_id, status')
              .eq('id', user.id)
              .maybeSingle();
          membershipOk = fid != null &&
              profile != null &&
              profile['factory_id']?.toString() == fid &&
              profile['status']?.toString() != 'suspended';
        } catch (_) {}
        if (!membershipOk) {
          if (mounted) {
            setState(() {
              _message = '❌ لا توجد عضوية معتمدة لهذا الجهاز في المصنع بعد. '
                  'اعتمد طلب الانضمام من المدير أولًا ثم أعد المحاولة.';
            });
          }
          return;
        }
      } else if (!_isLinkedToFactory) {
        if (mounted) {
          UIUtils.showInfoSnackBar(
            message: "يجب تسجيل الدخول أولاً",
            backgroundColor: Colors.redAccent,
            icon: Icons.login_outlined,
          );
        }
        return;
      }
      // user == null + مرتبط محليًا: إصلاح الهوية خادميًا عند التنفيذ
      // أدناه (بحث طلب معتمد + Anonymous Auth + RPC) قبل أي تنزيل.
    } else if (user == null && !_isLinkedToFactory) {
      // مسار ZIP القديم: حساب مسجل أو جهاز مرتبط محليًا (كما كان).
      if (mounted) {
        UIUtils.showInfoSnackBar(
          message: "يجب تسجيل الدخول أولاً",
          backgroundColor: Colors.redAccent,
          icon: Icons.login_outlined,
        );
      }
      return;
    }

    if (!mounted) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('⚠️ تأكيد الاستعادة'),
        content: Text(hasZip
            ? 'سيتم حذف البيانات الحالية واستبدالها بنسختك الاحتياطية المحفوظة على السحابة. لا تغلق التطبيق أثناء العملية.'
            : 'لا توجد نسخة ZIP على السحابة. سيتم تنزيل بيانات المصنع مباشرة من السحابة وفق صلاحيات جهازك المعتمدة دون حذف بياناتك المحلية. لا تغلق التطبيق أثناء العملية.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('إلغاء')),
          TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('استعادة')),
        ],
      ),
    );

    if (!mounted || confirmed != true) return;

    setState(() {
      _activeAction = _BackupAction.cloudRestore;
      _message = 'جاري استعادة البيانات... برجاء الانتظار';
    });

    try {
      // Direct restore from factory-specific path
      final factoryId = await SupabaseManager.getFactoryId();
      if (factoryId == null) {
        if (mounted) {
          setState(() {
            _message = '❌ فشل الاستعادة: تعذر العثور على معرّف المصنع';
          });
        }
        return;
      }

      // إذا لم توجد نسخة ZIP، نفّذ تنزيل بيانات المصنع من السحابة
      if (!hasZip) {
        if (mounted) {
          setState(() {
            _message = 'جاري تنزيل بيانات المصنع من السحابة...';
          });
        }

        if (user == null) {
          // ─── إصلاح هوية جهاز قديم مرتبط محليًا بلا جلسة ──────────
          // نجد طلب الانضمام المعتمد بمعرّف الجهاز، ثم ننشئ هوية
          // مجهولة ونربط خادميًا (RPC) — ولا تنزيل قبل نجاح الربط.
          final deviceId = await DeviceManager.getDeviceId();
          final approved =
              await JoinRequestService().findApprovedRequestForDevice(deviceId);
          if (approved == null) {
            if (mounted) {
              setState(() {
                _message =
                    '❌ لم يتم العثور على طلب انضمام معتمد لهذا الجهاز في السحابة. '
                    'تواصل مع مدير المصنع لاعتماد جهازك أولًا.';
              });
            }
            return;
          }
          if (!mounted) return;
          final linkError =
              await context.read<AuthService>().linkDeviceToFactory(
                    factoryId: approved['factory']?.toString() ?? factoryId,
                    workerEmail: approved['email']?.toString(),
                    workerName: approved['name']?.toString(),
                    joinRequestCode: approved['code']?.toString(),
                  );
          if (linkError != null) {
            if (mounted) {
              setState(() {
                _message = '❌ $linkError';
              });
            }
            return;
          }
          // linkDeviceToFactory أنشأ الهوية والعضوية ونزّل البيانات
          // وتحقق بقراءة فعلية — نحدّث حالة الجلسة/العضوية هنا.
          user = Supabase.instance.client.auth.currentUser;
          await _checkAuthenticationStatus();
          if (mounted) {
            setState(() {
              _message = '✅ تم إنشاء هوية الجهاز وتنزيل بيانات المصنع بنجاح';
            });
          }
          return;
        }

        // تنزيل فعلي لكل جداول المصنع (initialize ينفّذ _init* لكل
        // جدول في try/catch مستقل) ثم فحص قراءة RLS قابل للتحقق —
        // نجاح فتح قنوات Realtime وحده لا يُعد نجاح تنزيل.
        await SyncService.instance.initialize();
        try {
          await Supabase.instance.client
              .from('workers')
              .select('id')
              .eq('factory_id', factoryId)
              .limit(1);
        } catch (e) {
          if (mounted) {
            setState(() {
              _message = '❌ تعذر تنزيل بيانات المصنع من السحابة: $e';
            });
          }
          return;
        }
        if (mounted) {
          setState(() {
            _message = '✅ تم تنزيل بيانات المصنع من السحابة بنجاح';
          });
        }
        return;
      }

      final Map<dynamic, dynamic> currentSettings =
          Hive.box('settings').toMap();

      // حفظ المفتاح مؤقتاً في SharedPreferences لتفادي فقدانه إذا حدث Restart مفاجئ
      final prefs = await SharedPreferences.getInstance();
      const storage = SafeSecureStorage();
      final Map<dynamic, dynamic> currentVault =
          Hive.isBoxOpen(SafeSecureStorage.pairingVaultBoxName)
              ? Map<dynamic, dynamic>.from(
                  Hive.box(SafeSecureStorage.pairingVaultBoxName).toMap())
              : {};
      final bool isUnlocked = prefs.getBool('is_device_unlocked') == true ||
          prefs.getBool('has_valid_code') == true ||
          currentVault['is_device_unlocked'] == true ||
          currentVault['has_valid_code'] == true ||
          currentSettings['is_device_unlocked'] == true;
      final bool isDeviceLinked = prefs.getBool('is_device_linked') == true ||
          currentVault['is_device_linked'] == true ||
          currentSettings['is_device_linked'] == true;
      if (isUnlocked) {
        await prefs.setBool('is_device_unlocked', true);
        await prefs.setBool('has_valid_code', true);
        await storage.write(key: 'is_device_unlocked', value: 'true');
        await storage.write(key: 'has_valid_code', value: 'true');
      }
      if (isDeviceLinked) {
        await prefs.setBool('is_device_linked', true);
        await storage.write(key: 'is_device_linked', value: 'true');
      }
      final String? currentFactoryId = currentVault['factory_id']?.toString() ??
          currentSettings['factory_id']?.toString() ??
          prefs.getString('factory_id');
      if (currentFactoryId != null && currentFactoryId.isNotEmpty) {
        await prefs.setString('factory_id', currentFactoryId);
        await storage.write(key: 'factory_id', value: currentFactoryId);
      }

      final restorePath = '$factoryId.zip';
      final result = await _backupService.downloadAndRestore(restorePath);

      if (mounted) {
        setState(() {
          _message = result;
        });

        if (result == 'SUCCESS_RESTORE') {
          // Re-initialize Hive and write Gatekeeper status back
          if (Platform.isWindows) {
            await Hive.initFlutter('SmartSheet_Data');
          } else {
            await Hive.initFlutter();
          }
          final vaultBox =
              await Hive.openBox(SafeSecureStorage.pairingVaultBoxName);
          if (currentVault.isNotEmpty) {
            await vaultBox.putAll(currentVault);
          }
          if (isUnlocked) {
            await vaultBox.put('is_device_unlocked', true);
            await vaultBox.put('has_valid_code', true);
          }
          if (isDeviceLinked) {
            await vaultBox.put('is_device_linked', true);
          }
          if (currentFactoryId != null && currentFactoryId.isNotEmpty) {
            await vaultBox.put('factory_id', currentFactoryId);
          }

          final settingsBox = await Hive.openBox('settings');
          if (currentSettings.isNotEmpty) {
            await settingsBox.putAll(currentSettings);
          }
          if (isUnlocked) {
            await settingsBox.put('is_device_unlocked', true);
            await settingsBox.put('has_valid_code', true);
          }
          if (isDeviceLinked) {
            await settingsBox.put('is_device_linked', true);
          }
          await settingsBox.put('is_user_logged_in', true);
          if (currentFactoryId != null && currentFactoryId.isNotEmpty) {
            await settingsBox.put('factory_id', currentFactoryId);
          }

          // تنظيف مسارات الصور المحلية المفقودة والاحتفاظ بروابط Cloudinary الصالحة
          await BackupService.sanitizeRestoredImagePaths();

          // حماية ورفع روابط الصور المستعادة إلى جدول customers في Supabase فوراً قبل إعادة التشغيل
          await BackupService.pushRestoredImagePathsToSupabase(
            factoryId: currentFactoryId,
          );

          if (!mounted) return;

          showDialog(
            context: context,
            barrierDismissible: false,
            builder: (ctx) => const AlertDialog(
              title: Text('نجاح'),
              content: Text(
                  'تمت استعادة البيانات بنجاح. سيتم إعادة تهيئة التطبيق لتطبيق التغييرات.'),
            ),
          );

          await Future.delayed(const Duration(seconds: 2));

          if (mounted) {
            await _backupService.restartApp();
          }
        }
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _message = "❌ فشل الاستعادة: $e";
        });
      }
    } finally {
      if (mounted) {
        setState(() {
          _activeAction = _BackupAction.none;
        });
      }
    }
  }

  Future<void> _handleLocalBackup() async {
    setState(() {
      _activeAction = _BackupAction.localBackup;
      _message = 'جاري إنشاء نسخة احتياطية محلية...';
    });

    try {
      final result = await _backupService.createBackup();

      if (mounted) {
        setState(() {
          _message = result;
        });
        if (result?.startsWith('✅') == true) {
          UIUtils.showInfoSnackBar(
            message: result!,
            backgroundColor: Colors.green,
            icon: Icons.save_alt,
          );
        }
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _message = "❌ فشل النسخ المحلي: $e";
        });
      }
    } finally {
      if (mounted) {
        setState(() {
          _activeAction = _BackupAction.none;
        });
      }
    }
  }

  Future<void> _handleLocalRestore() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('⚠️ تأكيد الاستعادة المحلية'),
        content: const Text(
            'سيتم حذف البيانات الحالية واستبدالها بالملف المختار. هل تريد الاستمرار؟'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('إلغاء')),
          TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('استعادة')),
        ],
      ),
    );

    if (confirmed != true) return;

    setState(() {
      _activeAction = _BackupAction.localRestore;
      _message = 'جاري استعادة البيانات...';
    });

    try {
      final Map<dynamic, dynamic> currentSettings =
          Hive.box('settings').toMap();

      // حفظ المفتاح مؤقتاً في SharedPreferences لتفادي فقدانه إذا حدث Restart مفاجئ
      final prefs = await SharedPreferences.getInstance();
      const storage = SafeSecureStorage();
      final Map<dynamic, dynamic> currentVault =
          Hive.isBoxOpen(SafeSecureStorage.pairingVaultBoxName)
              ? Map<dynamic, dynamic>.from(
                  Hive.box(SafeSecureStorage.pairingVaultBoxName).toMap())
              : {};
      final bool isUnlocked = prefs.getBool('is_device_unlocked') == true ||
          prefs.getBool('has_valid_code') == true ||
          currentVault['is_device_unlocked'] == true ||
          currentVault['has_valid_code'] == true ||
          currentSettings['is_device_unlocked'] == true;
      final bool isDeviceLinked = prefs.getBool('is_device_linked') == true ||
          currentVault['is_device_linked'] == true ||
          currentSettings['is_device_linked'] == true;
      if (isUnlocked) {
        await prefs.setBool('is_device_unlocked', true);
        await prefs.setBool('has_valid_code', true);
        await storage.write(key: 'is_device_unlocked', value: 'true');
        await storage.write(key: 'has_valid_code', value: 'true');
      }
      if (isDeviceLinked) {
        await prefs.setBool('is_device_linked', true);
        await storage.write(key: 'is_device_linked', value: 'true');
      }
      final String? currentFactoryId = currentVault['factory_id']?.toString() ??
          currentSettings['factory_id']?.toString() ??
          prefs.getString('factory_id');
      if (currentFactoryId != null && currentFactoryId.isNotEmpty) {
        await prefs.setString('factory_id', currentFactoryId);
        await storage.write(key: 'factory_id', value: currentFactoryId);
      }

      final result = await _backupService.restoreBackup();

      if (mounted) {
        setState(() {
          _message = result;
        });
        if (result == 'SUCCESS_RESTORE') {
          // Re-initialize Hive and write Gatekeeper status back
          if (Platform.isWindows) {
            await Hive.initFlutter('SmartSheet_Data');
          } else {
            await Hive.initFlutter();
          }
          final vaultBox =
              await Hive.openBox(SafeSecureStorage.pairingVaultBoxName);
          if (currentVault.isNotEmpty) {
            await vaultBox.putAll(currentVault);
          }
          if (isUnlocked) {
            await vaultBox.put('is_device_unlocked', true);
            await vaultBox.put('has_valid_code', true);
          }
          if (isDeviceLinked) {
            await vaultBox.put('is_device_linked', true);
          }
          if (currentFactoryId != null && currentFactoryId.isNotEmpty) {
            await vaultBox.put('factory_id', currentFactoryId);
          }

          final settingsBox = await Hive.openBox('settings');
          if (currentSettings.isNotEmpty) {
            await settingsBox.putAll(currentSettings);
          }
          if (isUnlocked) {
            await settingsBox.put('is_device_unlocked', true);
            await settingsBox.put('has_valid_code', true);
          }
          if (isDeviceLinked) {
            await settingsBox.put('is_device_linked', true);
          }
          await settingsBox.put('is_user_logged_in', true);
          if (currentFactoryId != null && currentFactoryId.isNotEmpty) {
            await settingsBox.put('factory_id', currentFactoryId);
          }

          // تنظيف مسارات الصور المحلية المفقودة والاحتفاظ بروابط Cloudinary الصالحة
          await BackupService.sanitizeRestoredImagePaths();

          // حماية ورفع روابط الصور المستعادة إلى جدول customers في Supabase فوراً قبل إعادة التشغيل
          await BackupService.pushRestoredImagePathsToSupabase(
            factoryId: currentFactoryId,
          );

          if (!mounted) return;

          showDialog(
            context: context,
            barrierDismissible: false,
            builder: (ctx) => const AlertDialog(
              title: Text('نجاح'),
              content: Text(
                  'تمت استعادة البيانات بنجاح. سيتم إعادة تهيئة التطبيق لتطبيق التغييرات.'),
            ),
          );

          await Future.delayed(const Duration(seconds: 2));

          if (mounted) {
            await _backupService.restartApp();
          }
        }
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _message = "❌ فشل الاستعادة المحلية: $e";
        });
      }
    } finally {
      if (mounted) {
        setState(() {
          _activeAction = _BackupAction.none;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final authService = context.watch<AuthService>();
    final isAdmin = authService.isAdmin;
    final brightness = Theme.of(context).brightness;
    final isDark = brightness == Brightness.dark;

    return Scaffold(
      appBar: AppBar(
        title: const Text('النسخ الاحتياطي السحابي'),
        actions: [
          // زر تحديث الصلاحيات
          if (_isAuthenticated)
            _isRefreshing
                ? const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 16.0),
                    child: Center(
                      child: SizedBox(
                        width: 20,
                        height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    ),
                  )
                : IconButton(
                    icon: const Icon(Icons.refresh, color: Colors.blue),
                    tooltip: 'تحديث بيانات المستخدم',
                    onPressed: () async {
                      setState(() {
                        _isRefreshing = true;
                      });

                      await _checkBackupExists();
                      await _checkAuthenticationStatus();
                      final result = await authService.refreshUserData();

                      if (!context.mounted) return;

                      setState(() {
                        _isRefreshing = false;
                      });

                      if (result != null) {
                        UIUtils.showInfoSnackBar(
                          message: result,
                          backgroundColor: Colors.orange,
                          icon: Icons.warning_amber_rounded,
                        );
                        if (result.contains("تم تسجيل الخروج")) {
                          Navigator.pushReplacementNamed(
                              context, AuthScreen.routeName);
                        }
                      } else {
                        UIUtils.showInfoSnackBar(
                          message: "تم مزامنة بياناتك بنجاح",
                          backgroundColor: Colors.green,
                          icon: Icons.check_circle_outline,
                        );
                      }
                    },
                  ),
          // زر المطور لفتح Supabase - يظهر فقط للأدمن
          if (Supabase.instance.client.auth.currentUser?.email ==
              'mohamedabdo9999933@gmail.com')
            IconButton(
              icon: const Icon(Icons.terminal, color: Colors.orangeAccent),
              tooltip: 'Supabase Dashboard (Dev)',
              onPressed: _launchSupabaseDashboard,
            ),
        ],
      ),
      body: Center(
        child: Container(
          margin: const EdgeInsets.symmetric(vertical: 24.0, horizontal: 16.0),
          decoration: BoxDecoration(
            color: isDark
                ? const Color(0xFF1E293B)
                : Theme.of(context)
                    .colorScheme
                    .surfaceContainerHighest
                    .withValues(alpha: 0.3),
            borderRadius: BorderRadius.circular(24.0),
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 600),
            child: Padding(
              padding: const EdgeInsets.all(16.0),
              child: ListView(
                children: [
                  // Status Card
                  if (_isBusy || _message != null) _buildStatusCard(),

                  const SizedBox(height: 20),

                  // Backup Status Indicator
                  _buildBackupStatusCard(),

                  const SizedBox(height: 30),

                  // Main Action Buttons (Cloud)
                  const Text("النسخ السحابي",
                      style:
                          TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                  const SizedBox(height: 8),
                  _buildUploadButton(),
                  const SizedBox(height: 12),
                  _buildRestoreButton(),

                  const SizedBox(height: 24),
                  const Divider(),
                  const SizedBox(height: 24),

                  // Local Backup Buttons
                  const Text("النسخ المحلي",
                      style:
                          TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: ElevatedButton.icon(
                          onPressed: _isBusy ? null : _handleLocalBackup,
                          icon: _activeAction == _BackupAction.localBackup
                              ? const SizedBox(
                                  width: 20,
                                  height: 20,
                                  child: CircularProgressIndicator(
                                      strokeWidth: 2, color: Colors.white),
                                )
                              : const Icon(Icons.save),
                          label: Text(
                            _activeAction == _BackupAction.localBackup
                                ? 'جاري الحفظ...'
                                : 'حفظ نسخة محلية',
                          ),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: Colors.blueGrey,
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(vertical: 16),
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: ElevatedButton.icon(
                          onPressed: _isBusy ? null : _handleLocalRestore,
                          icon: _activeAction == _BackupAction.localRestore
                              ? const SizedBox(
                                  width: 20,
                                  height: 20,
                                  child: CircularProgressIndicator(
                                      strokeWidth: 2, color: Colors.white),
                                )
                              : const Icon(Icons.restore),
                          label: Text(
                            _activeAction == _BackupAction.localRestore
                                ? 'جاري الاستعادة...'
                                : 'استعادة نسخة محلية',
                          ),
                          style: ElevatedButton.styleFrom(
                            backgroundColor: Colors.deepPurple,
                            foregroundColor: Colors.white,
                            padding: const EdgeInsets.symmetric(vertical: 16),
                          ),
                        ),
                      ),
                    ],
                  ),

                  const SizedBox(height: 24),
                  const Divider(),
                  const SizedBox(height: 24),

                  _buildQRActionSection(isAdmin),

                  const SizedBox(height: 32),

                  // Info Section
                  _buildInfoSection(),

                  const SizedBox(height: 16),
                  Center(
                    child: Text(
                      isAdmin
                          ? '(صلاحية: مدير النظام)'
                          : '(صلاحية: مستخدم مساعد)',
                      style: TextStyle(
                        color: Colors.grey[600],
                        fontSize: 13,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildStatusCard() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      margin: const EdgeInsets.only(bottom: 20),
      decoration: BoxDecoration(
        color: _message?.startsWith('✅') == true
            ? Colors.green.withAlpha(25)
            : Colors.blue.withAlpha(25),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: _message?.startsWith('✅') == true ? Colors.green : Colors.blue,
          width: 1,
        ),
      ),
      child: Column(
        children: [
          Text(
            _message ?? 'جاري معالجة البيانات...',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontWeight: FontWeight.bold,
              color: _message?.startsWith('✅') == true
                  ? Colors.green
                  : Colors.blue,
            ),
          ),
          if (_isBusy)
            const Padding(
                padding: EdgeInsets.only(top: 12),
                child: LinearProgressIndicator()),
        ],
      ),
    );
  }

  Widget _buildBackupStatusCard() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color:
            _hasBackup ? Colors.green.withAlpha(25) : Colors.grey.withAlpha(25),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
          color: _hasBackup ? Colors.green : Colors.grey,
          width: 1,
        ),
      ),
      child: Row(
        children: [
          Icon(
            _hasBackup ? Icons.cloud_done : Icons.cloud_off,
            color: _hasBackup ? Colors.green : Colors.grey,
            size: 24,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _hasBackup ? 'نسخة احتياطية متوفرة' : 'لا توجد نسخة احتياطية',
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    color: _hasBackup ? Colors.green : Colors.grey,
                  ),
                ),
                Text(
                  _hasBackup
                      ? 'آخر نسخة محفوظة على السحابة'
                      : (_hasFactoryMembership || _isLinkedToFactory
                          ? 'يمكن تنزيل بيانات المصنع من السحابة مباشرة'
                          : 'اربط الجهاز واعتمد عضويته لتنزيل بيانات المصنع'),
                  style: const TextStyle(fontSize: 12, color: Colors.grey),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildUploadButton() {
    if (!_isAuthenticated) {
      // جهاز عامل مرتبط بمصنع: لا نظهر "تسجيل الدخول مطلوب" — الرفع يبقى
      // محظوراً لأنه يتطلب صلاحية/موافقة المدير (حساب مسجل).
      if (_isLinkedToFactory) {
        return ElevatedButton.icon(
          onPressed: null,
          icon: const Icon(Icons.cloud_off),
          label: const Text(
            'الرفع للسحابة متاح للمدير فقط',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
          ),
          style: ElevatedButton.styleFrom(
            minimumSize: const Size(double.infinity, 56),
            backgroundColor: Colors.grey,
            foregroundColor: Colors.white,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(8),
            ),
          ),
        );
      }
      return ElevatedButton.icon(
        onPressed: () {
          UIUtils.showInfoSnackBar(
            message: "يجب تسجيل الدخول أولاً",
            backgroundColor: Colors.redAccent,
            icon: Icons.login_outlined,
          );
          Navigator.pushReplacementNamed(context, AuthScreen.routeName);
        },
        icon: const Icon(Icons.login),
        label: const Text(
          'تسجيل الدخول مطلوب',
          style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
        ),
        style: ElevatedButton.styleFrom(
          minimumSize: const Size(double.infinity, 56),
          backgroundColor: Colors.red,
          foregroundColor: Colors.white,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(8),
          ),
        ),
      );
    }

    final isUploading = _activeAction == _BackupAction.cloudUpload;

    return ElevatedButton.icon(
      onPressed: _isBusy ? null : _handleCloudUpload,
      icon: isUploading
          ? const SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(
                  strokeWidth: 2, color: Colors.white),
            )
          : const Icon(Icons.sync_alt),
      label: Text(
        isUploading ? 'جاري رفع البيانات...' : 'تحديث البيانات (أونلاين)',
        style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
      ),
      style: ElevatedButton.styleFrom(
        minimumSize: const Size(double.infinity, 56),
        backgroundColor: Colors.blue,
        foregroundColor: Colors.white,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(8),
        ),
      ),
    );
  }

  Widget _buildRestoreButton() {
    final isRestoring = _activeAction == _BackupAction.cloudRestore;
    // مصدر وحيد (cloudRestoreEnabled) للتعطيل واللون والتسمية معًا:
    // مفعّل ⇒ برتقالي وقابل للضغط، معطّل ⇒ رمادي. بلا ZIP التسمية
    // توضح أنه تنزيل مباشر من السحابة لا استعادة ملف ZIP.
    final allowRestore = cloudRestoreEnabled(
      hasBackup: _hasBackup,
      hasSession: _hasSession,
      hasFactoryMembership: _hasFactoryMembership,
      isLinkedToFactory: _isLinkedToFactory,
    );
    final enabled = !_isBusy && allowRestore;

    return ElevatedButton.icon(
      onPressed: enabled ? _handleCloudRestore : null,
      icon: isRestoring
          ? const SizedBox(
              width: 20,
              height: 20,
              child: CircularProgressIndicator(
                  strokeWidth: 2, color: Colors.white),
            )
          : const Icon(Icons.cloud_download),
      label: Text(
        isRestoring
            ? 'جاري استعادة البيانات...'
            : _hasBackup
                ? 'استعادة البيانات'
                : 'تنزيل بيانات المصنع من السحابة',
        style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
      ),
      style: ElevatedButton.styleFrom(
        minimumSize: const Size(double.infinity, 56),
        backgroundColor: allowRestore ? Colors.orange : Colors.grey,
        foregroundColor: Colors.white,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(8),
        ),
      ),
    );
  }

  Widget _buildInfoSection() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.grey.withAlpha(25),
        borderRadius: BorderRadius.circular(8),
      ),
      child: const Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.info_outline, color: Colors.grey, size: 20),
              SizedBox(width: 8),
              Text(
                'معلومات هامة',
                style:
                    TextStyle(fontWeight: FontWeight.bold, color: Colors.grey),
              ),
            ],
          ),
          SizedBox(height: 8),
          Text(
            '• كل نسخة احتياطية جديدة تستبدل القديمة\n'
            '• يمكن استعادة آخر نسخة تم رفعها فقط\n'
            '• البيانات محفوظة بشكل آمن ومشفر',
            style: TextStyle(fontSize: 12, color: Colors.grey),
            textAlign: TextAlign.right,
          ),
        ],
      ),
    );
  }

  Widget _buildQRActionSection(bool isAdmin) {
    final authService = context.read<AuthService>();
    final currentFactoryId = authService.factoryId;
    final isLinked = authService.isDeviceLinked;

    // 1. الشرط الوحيد لظهور واجهة مسح الـ QR وإدخال الكود (للمساعد الجديد/Ghost User)
    if (!isLinked && !isAdmin) {
      final isLinking = _activeAction == _BackupAction.linkFactory;
      return ElevatedButton.icon(
        onPressed: _isBusy ? null : _openQRScanner,
        icon: isLinking
            ? const SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(
                    strokeWidth: 2, color: Colors.white),
              )
            : const Icon(Icons.qr_code_scanner),
        label: Text(
          isLinking ? 'جاري الربط...' : 'ربط بالمصنع (QR أو كود)',
          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
        ),
        style: ElevatedButton.styleFrom(
          minimumSize: const Size(double.infinity, 56),
          backgroundColor: Colors.green,
          foregroundColor: Colors.white,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(8),
          ),
        ),
      );
    }

    // 2. الجزء الخاص بالمدير (Admin)
    if (isAdmin) {
      // إذا لم يكن مرتبطاً، يظهر خيار إعادة الربط
      if (!isLinked) {
        final isLinking = _activeAction == _BackupAction.linkFactory;
        return ElevatedButton.icon(
          onPressed: _isBusy ? null : _openQRScanner,
          icon: isLinking
              ? const SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(
                      strokeWidth: 2, color: Colors.white),
                )
              : const Icon(Icons.qr_code_scanner),
          label: Text(
            isLinking ? 'جاري الربط...' : 'ربط بالمصنع (QR أو كود)',
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
          ),
          style: ElevatedButton.styleFrom(
            minimumSize: const Size(double.infinity, 56),
            backgroundColor: Colors.green,
            foregroundColor: Colors.white,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(8),
            ),
          ),
        );
      }

      // إذا كان مرتبطاً، يظهر خيار التوليد
      final isGenerating = _activeAction == _BackupAction.generateCode;
      return Column(
        children: [
          _buildLinkedStatusBox(currentFactoryId ?? '', isAdmin),
          const SizedBox(height: 16),
          ElevatedButton.icon(
            onPressed: _isBusy ? null : _showAdminQRCode,
            icon: isGenerating
                ? SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(
                        strokeWidth: 2, color: Colors.blue[900]),
                  )
                : const Icon(Icons.qr_code_2),
            label: Text(
              isGenerating ? 'جاري التوليد...' : 'إضافة جهاز مساعد',
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
            ),
            style: ElevatedButton.styleFrom(
              minimumSize: const Size(double.infinity, 56),
              backgroundColor: Colors.white,
              foregroundColor: Colors.blue[900],
              side: BorderSide(color: Colors.blue[900]!, width: 2),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(8),
              ),
            ),
          ),
        ],
      );
    }

    // 3. الجزء الخاص بالمساعد (Assistant) المرتبط فعلياً
    if (isLinked) {
      return _buildLinkedStatusBox(currentFactoryId ?? '', isAdmin);
    }

    return const SizedBox.shrink();
  }

  Widget _buildLinkedStatusBox(String factoryId, bool isAdmin) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.green.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.green.withValues(alpha: 0.3)),
      ),
      child: Column(
        children: [
          Row(
            children: [
              const Icon(Icons.check_circle, color: Colors.green, size: 24),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  'هذا الجهاز مرتبط بنجاح بالمصنع: $factoryId',
                  style: const TextStyle(
                    color: Colors.green,
                    fontWeight: FontWeight.bold,
                    fontSize: 14,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _showAdminQRCode() async {
    const storage = SafeSecureStorage();
    final factoryId = await storage.read(key: 'factory_id');

    if (factoryId == null || factoryId.isEmpty) {
      if (mounted) {
        UIUtils.showInfoSnackBar(
          message: "لا يوجد معرف مصنع لربطه. يرجى تسجيل الدخول مجدداً.",
          backgroundColor: Colors.red,
          icon: Icons.error_outline,
        );
      }
      return;
    }

    setState(() => _activeAction = _BackupAction.generateCode);

    try {
      final code = await PairingService().generatePairingCode();

      if (code == null) {
        if (mounted) {
          UIUtils.showInfoSnackBar(
            message: "فشل توليد كود الربط، تحقق من الاتصال بالإنترنت.",
            backgroundColor: Colors.red,
            icon: Icons.error_outline,
          );
        }
        return;
      }

      if (!mounted) return;

      showModalBottomSheet(
        context: context,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        ),
        backgroundColor: Colors.white,
        isScrollControlled: true,
        builder: (context) {
          return _PairingCodeDialog(
            factoryId: factoryId,
            pairingCode: code,
            onClose: () => Navigator.pop(context),
          );
        },
      );
    } catch (e) {
      if (mounted) {
        UIUtils.showInfoSnackBar(
          message: "حدث خطأ غير متوقع: $e",
          backgroundColor: Colors.red,
          icon: Icons.error_outline,
        );
      }
    } finally {
      if (mounted) {
        setState(() => _activeAction = _BackupAction.none);
      }
    }
  }

  Future<String?> _showManualEntryDialog() async {
    final TextEditingController codeController = TextEditingController();
    return await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.vpn_key, color: Colors.blue),
            SizedBox(width: 10),
            Text('ربط الجهاز يدوياً'),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
                'أدخل كود الربط المكون من 6 خانات أو المعرف الكامل للمصنع:'),
            const SizedBox(height: 16),
            TextField(
              controller: codeController,
              decoration: const InputDecoration(
                border: OutlineInputBorder(),
                labelText: 'كود الربط',
                hintText: 'مثال: 550E84',
                counterText: '',
              ),
              maxLength: 36, // لدعم UUID أيضاً
              keyboardType: TextInputType.text,
              textCapitalization:
                  TextCapitalization.characters, // تحويل تلقائي للحروف الكبيرة
              autofocus: true,
              onSubmitted: (value) => Navigator.pop(ctx, value.trim()),
            ),
          ],
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('إلغاء')),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, codeController.text.trim()),
            style: ElevatedButton.styleFrom(
                backgroundColor: Colors.blue, foregroundColor: Colors.white),
            child: const Text('تأكيد الربط'),
          ),
        ],
      ),
    );
  }

  Future<String?> _showQRScannerDialog() async {
    return await showDialog<String>(
      context: context,
      builder: (ctx) => const QRScannerModal(
        title: 'مسح باركود المصنع (QR Code)',
        subtitle: 'قم بتوجيه كاميرا الهاتف نحو رمز QR الخاص بالمصنع',
      ),
    );
  }

  Future<void> _openQRScanner() async {
    final authService = context.read<AuthService>();
    String? result;

    // التحقق من نوع الجهاز (Platform Detection)
    final bool isMobilePlatform =
        !kIsWeb && (Platform.isAndroid || Platform.isIOS);

    if (isMobilePlatform) {
      try {
        // منطق الهواتف (Android/iOS): فتح شاشة قارئ الباركود مباشرة
        result = await _showQRScannerDialog();
      } catch (e) {
        // في حال حدوث خطأ في تشغيل الكاميرا (مثل الحاجة لإعادة بناء التطبيق Native Build)
        result = 'MANUAL_ENTRY';
      }
      // في حال الضغط على زر "إدخال الكود يدوياً" أسفل شاشة الكاميرا أو حدوث خطأ
      if (result == 'MANUAL_ENTRY') {
        if (!mounted) return;
        result = await _showManualEntryDialog();
      }
    } else {
      // منطق الديسكتوب والويب: تخطي الكاميرا وفتح نافذة إدخال الكود مباشرة
      result = await _showManualEntryDialog();
    }

    if (result != null && result.isNotEmpty && result != 'MANUAL_ENTRY') {
      // المدير (Factory Admin / Super Admin) يحتفظ بالربط الفوري كسابق،
      // بينما العمال يمرون الآن بمسار "طلب انضمام" بانتظار موافقة المدير.
      final bool canInstantLink = PermissionHelper.isFactoryAdmin ||
          (Supabase.instance.client.auth.currentUser?.email
                  ?.toLowerCase()
                  .trim() ==
              PermissionHelper.superAdminEmail.toLowerCase());

      if (canInstantLink) {
        setState(() {
          _activeAction = _BackupAction.linkFactory;
          _message = 'جاري ربط الحساب بالمصنع...';
        });

        try {
          final error = await authService.linkToFactory(result);

          if (!mounted) return;

          if (error == null) {
            UIUtils.showInfoSnackBar(
              message: "تم الربط بنجاح! يتم الآن تحديث البيانات.",
              backgroundColor: Colors.green,
              icon: Icons.check_circle_outline,
            );
            await authService.refreshUserData();
            await _checkBackupExists();
            unawaited(SyncService.instance.initialize());
          } else {
            UIUtils.showInfoSnackBar(
              message: error,
              backgroundColor: Colors.red,
              icon: Icons.error_outline,
            );
          }
        } catch (e) {
          if (mounted) {
            UIUtils.showInfoSnackBar(
              message: "حدث خطأ أثناء الربط: $e",
              backgroundColor: Colors.red,
              icon: Icons.error_outline,
            );
          }
        } finally {
          if (mounted) {
            setState(() {
              _activeAction = _BackupAction.none;
              _message = null;
            });
          }
        }
      } else {
        await _startJoinRequest(result);
      }
    }
  }

  /// مسار "طلب انضمام" للعمال: حل الكود/QR → جمع الاسم والهاتف →
  /// إرسال الطلب → عرض شاشة انتظار موافقة مدير المصنع.
  Future<void> _startJoinRequest(String input) async {
    setState(() {
      _activeAction = _BackupAction.linkFactory;
      _message = 'جاري إرسال طلب الانضمام...';
    });

    try {
      final service = JoinRequestService();
      final factoryId = await service.resolveFactoryId(input);

      if (!mounted) return;

      final info = await _showJoinRequestInfoDialog();
      if (info == null) {
        if (mounted) {
          setState(() {
            _activeAction = _BackupAction.none;
            _message = null;
          });
        }
        return;
      }

      final requestCode = await service.submitJoinRequest(
        factoryId: factoryId,
        name: info['name'],
        phone: info['phone'],
      );

      if (!mounted) return;

      await Navigator.of(context).push(
        MaterialPageRoute(
          settings:
              const RouteSettings(name: WorkerJoinWaitingScreen.routeName),
          builder: (_) => WorkerJoinWaitingScreen(requestCode: requestCode),
        ),
      );

      if (mounted) {
        await _checkBackupExists();
      }
    } catch (e) {
      debugPrint(
          '❌ BackupRestore._startJoinRequest: فشل إرسال الطلب | error=$e');
      if (mounted) {
        UIUtils.showInfoSnackBar(
          message: e.toString().replaceFirst('Exception: ', ''),
          backgroundColor: Colors.red,
          icon: Icons.error_outline,
        );
      }
    } finally {
      if (mounted) {
        setState(() {
          _activeAction = _BackupAction.none;
          _message = null;
        });
      }
    }
  }

  /// نافذة إدخال بيانات طلب الانضمام (الاسم مطلوب، الهاتف اختياري).
  Future<Map<String, String>?> _showJoinRequestInfoDialog() async {
    final userEmail = Supabase.instance.client.auth.currentUser?.email ?? '';
    final emailPrefix =
        userEmail.contains('@') ? userEmail.split('@').first : userEmail;

    final nameController = TextEditingController(text: emailPrefix);
    final phoneController = TextEditingController();
    final formKey = GlobalKey<FormState>();

    return await showDialog<Map<String, String>>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.person_add_alt, color: Colors.blue),
            SizedBox(width: 10),
            Text('طلب انضمام جديد'),
          ],
        ),
        content: Form(
          key: formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'أدخل بياناتك لإرسال طلب انضمامك إلى المصنع. سيقوم مدير المصنع بمراجعة طلبك وتحديد قسمك وصلاحياتك.',
                style: TextStyle(fontSize: 13, color: Colors.grey),
              ),
              const SizedBox(height: 16),
              TextFormField(
                controller: nameController,
                decoration: const InputDecoration(
                  border: OutlineInputBorder(),
                  labelText: 'الاسم الكامل',
                ),
                validator: (v) =>
                    (v == null || v.trim().isEmpty) ? 'الاسم مطلوب' : null,
              ),
              const SizedBox(height: 12),
              TextFormField(
                controller: phoneController,
                decoration: const InputDecoration(
                  border: OutlineInputBorder(),
                  labelText: 'رقم الهاتف (اختياري)',
                ),
                keyboardType: TextInputType.phone,
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('إلغاء'),
          ),
          ElevatedButton(
            onPressed: () {
              if (formKey.currentState?.validate() ?? false) {
                Navigator.pop(ctx, {
                  'name': nameController.text.trim(),
                  'phone': phoneController.text.trim(),
                });
              }
            },
            style: ElevatedButton.styleFrom(
                backgroundColor: Colors.blue, foregroundColor: Colors.white),
            child: const Text('إرسال الطلب'),
          ),
        ],
      ),
    );
  }
}

/// Dialog showing QR code and pairing code with countdown timer
class _PairingCodeDialog extends StatefulWidget {
  final String factoryId;
  final String? pairingCode;
  final VoidCallback onClose;

  const _PairingCodeDialog({
    required this.factoryId,
    required this.pairingCode,
    required this.onClose,
  });

  @override
  State<_PairingCodeDialog> createState() => _PairingCodeDialogState();
}

class _PairingCodeDialogState extends State<_PairingCodeDialog> {
  late Timer _timer;
  int _remainingSeconds = 300; // 5 minutes
  String? _currentCode;

  @override
  void initState() {
    super.initState();
    _currentCode = widget.pairingCode;
    _startTimer();
  }

  void _startTimer() {
    _timer = Timer.periodic(const Duration(seconds: 1), (timer) {
      if (!mounted) {
        timer.cancel();
        return;
      }

      if (_remainingSeconds > 0) {
        setState(() {
          _remainingSeconds--;
        });
      } else {
        timer.cancel();
        _regenerateCode();
      }
    });
  }

  Future<void> _regenerateCode() async {
    final newCode = await PairingService().generatePairingCode();
    if (mounted) {
      setState(() {
        _currentCode = newCode;
        _remainingSeconds = 300;
      });
      _startTimer();
    }
  }

  String _formatTime(int seconds) {
    final minutes = seconds ~/ 60;
    final secs = seconds % 60;
    return '${minutes.toString().padLeft(2, '0')}:${secs.toString().padLeft(2, '0')}';
  }

  String _formatCode(String code) {
    if (code.length == 6) {
      return '${code.substring(0, 3)} ${code.substring(3)}';
    }
    return code;
  }

  @override
  void dispose() {
    _timer.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Text(
            'ربط جهاز مساعد',
            style: TextStyle(
              fontSize: 22,
              fontWeight: FontWeight.bold,
              color: Colors.black87,
            ),
          ),
          const SizedBox(height: 8),
          const Text(
            'امسح الكود أو أدخل الكود المكون من 6 أرقام',
            style: TextStyle(fontSize: 14, color: Colors.grey),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 24),
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(16),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.1),
                  blurRadius: 10,
                  spreadRadius: 2,
                ),
              ],
            ),
            child: QrImageView(
              data: widget.factoryId,
              version: QrVersions.auto,
              size: 180.0,
              backgroundColor: Colors.white,
              dataModuleStyle: const QrDataModuleStyle(
                dataModuleShape: QrDataModuleShape.square,
                color: Colors.black87,
              ),
              eyeStyle: const QrEyeStyle(
                eyeShape: QrEyeShape.square,
                color: Colors.black87,
              ),
            ),
          ),
          const SizedBox(height: 24),
          const Divider(),
          const SizedBox(height: 16),
          const Text(
            'أو أدخل هذا الكود في جهاز الكمبيوتر',
            style: TextStyle(
              fontSize: 14,
              color: Colors.grey,
              fontWeight: FontWeight.w500,
            ),
          ),
          const SizedBox(height: 16),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 20),
            decoration: BoxDecoration(
              gradient: LinearGradient(
                colors: [Colors.blue.shade700, Colors.blue.shade900],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              ),
              borderRadius: BorderRadius.circular(16),
              boxShadow: [
                BoxShadow(
                  color: Colors.blue.withValues(alpha: 0.3),
                  blurRadius: 8,
                  spreadRadius: 2,
                ),
              ],
            ),
            child: Column(
              children: [
                Directionality(
                  textDirection: TextDirection.ltr,
                  child: Text(
                    _currentCode != null
                        ? _formatCode(_currentCode!)
                        : '---- --',
                    style: const TextStyle(
                      fontSize: 42,
                      fontWeight: FontWeight.bold,
                      color: Colors.white,
                      letterSpacing: 4,
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    const Icon(
                      Icons.timer,
                      color: Colors.white70,
                      size: 18,
                    ),
                    const SizedBox(width: 6),
                    Text(
                      _formatTime(_remainingSeconds),
                      style: const TextStyle(
                        fontSize: 16,
                        color: Colors.white70,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 24),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: _regenerateCode,
                  icon: const Icon(Icons.refresh),
                  label: const Text('كود جديد'),
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: ElevatedButton.icon(
                  onPressed: widget.onClose,
                  icon: const Icon(Icons.close),
                  label: const Text('إغلاق'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.blue[900],
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 12),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
