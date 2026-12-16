import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:hive/hive.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smart_sheet/services/safe_secure_storage.dart';
import 'package:smart_sheet/services/notification_navigation_service.dart';
import 'package:smart_sheet/services/join_request_service.dart';
import 'package:smart_sheet/widgets/qr_scanner_modal.dart';
import 'package:smart_sheet/screens/home_screen.dart';
import 'package:smart_sheet/screens/worker_join_waiting_screen.dart';

class GatekeeperScreen extends StatefulWidget {
  static const String routeName = '/gatekeeper';
  const GatekeeperScreen({super.key});

  @override
  State<GatekeeperScreen> createState() => _GatekeeperScreenState();
}

class _GatekeeperScreenState extends State<GatekeeperScreen> {
  final TextEditingController _codeController = TextEditingController();
  bool _isLoading = false;
  bool _isScanningQR = false;

  @override
  void dispose() {
    _codeController.dispose();
    super.dispose();
  }

  /// دالة التحقق من كود الدخول العام (فصل تام عن المصانع)
  Future<void> _validateCode() async {
    final code = _codeController.text.trim();
    if (code.isEmpty) {
      _showError('الرجاء إدخال كود الدخول');
      return;
    }

    final normalizedCode =
        code.toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');
    if (normalizedCode.isEmpty) {
      _showError('الكود غير صحيح أو تم استخدامه مسبقاً أو منتهي الصلاحية');
      return;
    }

    setState(() {
      _isLoading = true;
    });

    try {
      Map<String, dynamic>? pairingCode;
      var storedCode = normalizedCode;

      // كود الربط بالمصنع وحده يحمل factory_id. أكواد الدعوة العامة قد تُحفظ
      // في الجدول نفسه دون factory_id، ويجب أن تظل صالحة لبوابة الدخول.
      if (normalizedCode.length <= 6) {
        pairingCode = await Supabase.instance.client
            .from('pairing_codes')
            .select('code, factory_id, is_used, expires_at')
            .ilike('code', normalizedCode)
            .maybeSingle();

        final actualCode = pairingCode?['code']?.toString().trim() ?? '';
        if (actualCode.isNotEmpty) {
          storedCode = actualCode;
        }

        final factoryId = pairingCode?['factory_id']?.toString().trim() ?? '';
        if (factoryId.isNotEmpty) {
          await _startJoinRequest(storedCode);
          return;
        }
      }

      bool isValid = false;
      try {
        final response = await Supabase.instance.client.rpc(
          'validate_invitation_code',
          params: {'p_code': normalizedCode},
        );
        isValid = response == true;
      } catch (rpcError) {
        debugPrint('⚠️ validate_invitation_code RPC info/error: $rpcError');
      }

      // التوافق مع الأكواد العامة المخزنة في pairing_codes دون factory_id
      // في حال تعذر التحقق عبر RPC.
      if (!isValid && pairingCode != null) {
        final isUsed = pairingCode['is_used'] == true;
        var isExpired = false;
        final expiresAt = DateTime.tryParse(
          pairingCode['expires_at']?.toString() ?? '',
        );
        if (expiresAt != null && DateTime.now().toUtc().isAfter(expiresAt)) {
          isExpired = true;
        }

        if (!isUsed && !isExpired) {
          isValid = true;
          try {
            await Supabase.instance.client
                .from('pairing_codes')
                .update({'is_used': true}).eq('code', storedCode);
          } catch (updateError) {
            debugPrint('⚠️ pairing_codes update error: $updateError');
          }
        }
      }

      if (isValid) {
        // الكود صحيح وغير مستخدم — حفظ حالة التفعيل الدائمة في كافة طبقات التخزين الدائم
        // 1. SharedPreferences (مفتاح دائم لا يتأثر بأي تحديث للتطبيق أو زيادة رقم الإصدار)
        try {
          final prefs = await SharedPreferences.getInstance();
          await prefs.setBool('is_device_unlocked', true);
          await prefs.setBool('has_valid_code', true);
        } catch (prefsErr) {
          debugPrint('⚠️ GatekeeperScreen: prefs save error: $prefsErr');
        }

        // 2. SafeSecureStorage (FlutterSecureStorage / KeyStore)
        const storage = SafeSecureStorage();
        await storage.write(key: 'is_device_unlocked', value: 'true');
        await storage.write(key: 'has_valid_code', value: 'true');

        // 3. Hive pairing_vault (صندوق الارتباط والتفعيل الدائم)
        if (Hive.isBoxOpen(SafeSecureStorage.pairingVaultBoxName)) {
          final box = Hive.box(SafeSecureStorage.pairingVaultBoxName);
          await box.put('is_device_unlocked', true);
          await box.put('has_valid_code', true);
        } else {
          final vaultBox =
              await Hive.openBox(SafeSecureStorage.pairingVaultBoxName);
          await vaultBox.put('is_device_unlocked', true);
          await vaultBox.put('has_valid_code', true);
        }

        // 4. Hive settings (للتوافق الرجعي)
        if (Hive.isBoxOpen('settings')) {
          await Hive.box('settings').put('is_device_unlocked', true);
          await Hive.box('settings').put('has_valid_code', true);
        }

        debugPrint(
            '✅ GatekeeperScreen: تم حفظ حالة التفعيل (is_device_unlocked) بنجاح في جميع طبقات التخزين الدائم.');

        if (mounted) {
          // التوجيه مباشرة إلى الشاشة الرئيسية (Home) كمتصفح عام
          Navigator.pushReplacement(
            context,
            PageRouteBuilder(
              settings: const RouteSettings(name: '/home'),
              pageBuilder: (context, animation, secondaryAnimation) =>
                  const HomeScreen(),
              transitionsBuilder:
                  (context, animation, secondaryAnimation, child) {
                return FadeTransition(opacity: animation, child: child);
              },
              transitionDuration: const Duration(milliseconds: 800),
            ),
          );
          WidgetsBinding.instance.addPostFrameCallback((_) {
            NotificationNavigationService.markAppReady();
          });
        }
      } else {
        // الكود غير صحيح أو مستخدم أو منتهي الصلاحية
        _showError('الكود غير صحيح أو تم استخدامه مسبقاً أو منتهي الصلاحية');
      }
    } catch (e) {
      debugPrint('Error validating code: $e');
      _showError('حدث خطأ أثناء التحقق من الكود');
    } finally {
      if (mounted) {
        setState(() {
          _isLoading = false;
        });
      }
    }
  }

  void _showError(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          message,
          style:
              const TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
          textDirection: TextDirection.rtl,
        ),
        backgroundColor: const Color(0xFFD32F2F),
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        margin: const EdgeInsets.all(16),
      ),
    );
  }

  /// فتح قارئ QR بجانب حقل إدخال الكود.
  /// يعمل على منصات الجوال فقط؛ على الديسكتوب/الويب يعرض رسالة ويُبقي
  /// الإدخال اليدوي متاحاً دون أي تعطيل للشاشة أو الحقل.
  Future<void> _openQRScanner() async {
    if (_isScanningQR || _isLoading) return;

    final bool isMobilePlatform = !kIsWeb &&
        (defaultTargetPlatform == TargetPlatform.android ||
            defaultTargetPlatform == TargetPlatform.iOS);

    if (!isMobilePlatform) {
      _showError(
          'مسح رموز QR غير مدعوم على هذا الجهاز — الرجاء استخدام الإدخال اليدوي');
      return;
    }

    setState(() {
      _isScanningQR = true;
    });

    String? result;
    try {
      result = await showDialog<String>(
        context: context,
        builder: (ctx) => const QRScannerModal(
          title: 'مسح كود الدخول (QR Code)',
          subtitle: 'وجّه الكاميرا نحو رمز QR الخاص بالمصنع أو كود الدخول',
        ),
      );
    } catch (_) {
      // فشل تشغيل الكاميرا — لا نوقف الشاشة، فقط نلغي العملية
      result = null;
    } finally {
      if (mounted) {
        setState(() {
          _isScanningQR = false;
        });
      }
    }

    if (!mounted) return;
    // الإلغاء أو زر الإدخال اليدوي داخل المودال → لا تغيير على الحقل
    if (result == null || result == 'MANUAL_ENTRY') return;

    await _handleScannedValue(result);
  }

  /// توجيه القيمة الممسوحة: كود دخول/تفعيل عادي → نفس منطق البوابة،
  /// أما QR المصنع/طلب الانضمام → مسار طلب الانضمام وشاشة الانتظار.
  Future<void> _handleScannedValue(String raw) async {
    final value = raw.trim();
    if (value.isEmpty) return;
    final normalizedValue =
        value.toUpperCase().replaceAll(RegExp(r'[^A-Z0-9]'), '');

    // 1) كود دخول/تفعيل: موجود في pairing_codes ككود صالح وليس طلب انضمام
    try {
      if (normalizedValue.isEmpty) {
        await _startJoinRequest(value);
        return;
      }

      final row = await Supabase.instance.client
          .from('pairing_codes')
          .select('code, factory_id')
          .ilike('code', normalizedValue)
          .maybeSingle();

      if (row != null &&
          !JoinRequestService.isJoinRequestPayload(
              row['factory_id']?.toString())) {
        final actualCode = row['code']?.toString().trim() ?? value;
        _codeController.text = actualCode;
        _codeController.selection =
            TextSelection.collapsed(offset: actualCode.length);
        await _validateCode();
        return;
      }
    } catch (_) {}

    // 2) غير ذلك: QR مصنع / كود طلب انضمام / كود ربط
    await _startJoinRequest(value);
  }

  /// مسار "طلب انضمام" للعمال بعد المسح: حل الكود/QR → جمع الاسم والهاتف →
  /// إرسال الطلب → عرض شاشة انتظار موافقة مدير المصنع.
  Future<void> _startJoinRequest(String input) async {
    final code = input.trim();
    if (code.isEmpty) return;

    // ✅ الجهاز مرتبط محلياً بمصنع بالفعل — لا ننشئ طلب انضمام جديداً
    try {
      const storage = SafeSecureStorage();
      final isLinked = await storage.read(key: 'is_device_linked');
      final linkedFactory = await storage.read(key: 'factory_id');
      if (isLinked == 'true' &&
          linkedFactory != null &&
          linkedFactory.trim().isNotEmpty) {
        debugPrint(
            '⛔ Gatekeeper._startJoinRequest: الجهاز مرتبط بالفعل ($linkedFactory) — تجاهل المسح');
        _showError('هذا الجهاز مرتبط بمصنع بالفعل');
        return;
      }
    } catch (_) {}

    setState(() {
      _isLoading = true;
    });

    try {
      final service = JoinRequestService();

      // إذا كان المدخل كود طلب انضمام موجود → شاشة الانتظار مباشرة
      final status = await service.getRequestStatus(code);
      final st = status['status']?.toString();
      if (!mounted) return;

      if (st == 'pending' || st == 'approved') {
        await Navigator.of(context).push(
          MaterialPageRoute(
            settings:
                const RouteSettings(name: WorkerJoinWaitingScreen.routeName),
            builder: (_) => WorkerJoinWaitingScreen(requestCode: code),
          ),
        );
        return;
      }
      if (st == 'rejected') {
        _showError('تم رفض طلب الانضمام هذا');
        return;
      }
      if (st == 'expired') {
        _showError('انتهت صلاحية طلب الانضمام — امسح كود المصنع من جديد');
        return;
      }

      // QR مصنع أو كود ربط → طلب انضمام جديد
      final factoryId = await service.resolveFactoryId(code);
      if (!mounted) return;

      final info = await _showJoinRequestInfoDialog();
      if (info == null || !mounted) return;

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
    } catch (e) {
      debugPrint('❌ Gatekeeper._startJoinRequest: فشل إرسال الطلب | error=$e');
      _showError(e.toString().replaceFirst('Exception: ', ''));
    } finally {
      if (mounted) {
        setState(() {
          _isLoading = false;
        });
      }
    }
  }

  /// نافذة إدخال بيانات طلب الانضمام (الاسم مطلوب، الهاتف اختياري).
  Future<Map<String, String>?> _showJoinRequestInfoDialog() async {
    final nameController = TextEditingController();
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

  @override
  Widget build(BuildContext context) {
    final isDarkMode = Theme.of(context).brightness == Brightness.dark;

    return Scaffold(
      backgroundColor:
          isDarkMode ? const Color(0xFF121212) : const Color(0xFFF5F7FA),
      body: Center(
        child: SingleChildScrollView(
          child: Padding(
            padding: const EdgeInsets.all(24.0),
            child: Container(
              constraints: const BoxConstraints(maxWidth: 400),
              padding: const EdgeInsets.all(32.0),
              decoration: BoxDecoration(
                color: isDarkMode ? const Color(0xFF1E1E1E) : Colors.white,
                borderRadius: BorderRadius.circular(24),
                boxShadow: [
                  BoxShadow(
                    color: isDarkMode
                        ? Colors.black.withValues(alpha: 0.5)
                        : Colors.black.withValues(alpha: 0.05),
                    blurRadius: 20,
                    offset: const Offset(0, 10),
                  ),
                ],
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // Icon
                  Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: isDarkMode
                          ? const Color(0xFF2C2C2C)
                          : const Color(0xFFE3F2FD),
                      shape: BoxShape.circle,
                    ),
                    child: Icon(
                      Icons.lock_person_rounded,
                      size: 48,
                      color: isDarkMode ? Colors.blue[300] : Colors.blue[700],
                    ),
                  ),
                  const SizedBox(height: 24),

                  // Title
                  Text(
                    'بوابة الدخول',
                    style: TextStyle(
                      fontSize: 24,
                      fontWeight: FontWeight.bold,
                      color:
                          isDarkMode ? Colors.white : const Color(0xFF2C3E50),
                    ),
                  ),
                  const SizedBox(height: 8),

                  // Subtitle
                  Text(
                    'الرجاء إدخال كود الدخول للوصول إلى التطبيق',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 14,
                      color: isDarkMode ? Colors.grey[400] : Colors.grey[600],
                    ),
                  ),
                  const SizedBox(height: 32),

                  // TextField + QR Scanner Button
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Expanded(
                        child: Directionality(
                          textDirection: TextDirection.ltr,
                          child: TextField(
                            controller: _codeController,
                            style: TextStyle(
                              fontSize: 22,
                              letterSpacing: 4,
                              fontWeight: FontWeight.bold,
                              color: isDarkMode ? Colors.white : Colors.black87,
                            ),
                            textAlign: TextAlign.center,
                            decoration: InputDecoration(
                              hintText: '------',
                              hintStyle: TextStyle(
                                color: isDarkMode
                                    ? Colors.grey[600]
                                    : Colors.grey[400],
                                letterSpacing: 4,
                              ),
                              filled: true,
                              fillColor: isDarkMode
                                  ? const Color(0xFF2A2A2A)
                                  : const Color(0xFFF8F9FA),
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(12),
                                borderSide: BorderSide.none,
                              ),
                              focusedBorder: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(12),
                                borderSide: BorderSide(
                                  color: isDarkMode
                                      ? Colors.blue[400]!
                                      : Colors.blue,
                                  width: 2,
                                ),
                              ),
                              contentPadding: const EdgeInsets.symmetric(
                                  vertical: 16, horizontal: 16),
                            ),
                            onSubmitted: (_) => _validateCode(),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      // QR Scanner Button
                      SizedBox(
                        width: 56,
                        height: 56,
                        child: Material(
                          color: isDarkMode
                              ? const Color(0xFF2A2A2A)
                              : const Color(0xFFF8F9FA),
                          borderRadius: BorderRadius.circular(12),
                          child: InkWell(
                            borderRadius: BorderRadius.circular(12),
                            onTap: (_isLoading || _isScanningQR)
                                ? null
                                : _openQRScanner,
                            child: _isScanningQR
                                ? const Padding(
                                    padding: EdgeInsets.all(14.0),
                                    child: CircularProgressIndicator(
                                        strokeWidth: 2),
                                  )
                                : Icon(
                                    Icons.qr_code_scanner_rounded,
                                    size: 28,
                                    color: isDarkMode
                                        ? Colors.blue[300]
                                        : Colors.blue[700],
                                  ),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 32),

                  // Submit Button
                  SizedBox(
                    width: double.infinity,
                    height: 50,
                    child: ElevatedButton(
                      onPressed: _isLoading ? null : _validateCode,
                      style: ElevatedButton.styleFrom(
                        backgroundColor:
                            isDarkMode ? Colors.blue[600] : Colors.blue[700],
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                        elevation: 0,
                      ),
                      child: _isLoading
                          ? const SizedBox(
                              width: 24,
                              height: 24,
                              child: CircularProgressIndicator(
                                color: Colors.white,
                                strokeWidth: 2,
                              ),
                            )
                          : const Text(
                              'تأكيد الدخول',
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.bold,
                              ),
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
}
