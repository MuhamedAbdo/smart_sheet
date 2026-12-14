import 'dart:async';
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:smart_sheet/services/auth_service.dart';
import 'package:smart_sheet/services/join_request_service.dart';
import 'package:smart_sheet/services/notification_navigation_service.dart';
import 'package:smart_sheet/screens/home_screen.dart';
import 'package:smart_sheet/utils/ui_utils.dart';

/// شاشة "في انتظار موافقة مدير المصنع" لطلب انضمام العامل.
///
/// تُعرض بعد إرسال طلب الانضمام وتستطلع حالة الطلب دورياً حتى:
///   - approved → تُكمل ربط الحساب بالمصنع تلقائياً
///   - rejected / expired / missing → تعرض رسالة مناسبة
class WorkerJoinWaitingScreen extends StatefulWidget {
  static const String routeName = '/worker_join_waiting';

  final String requestCode;

  const WorkerJoinWaitingScreen({super.key, required this.requestCode});

  @override
  State<WorkerJoinWaitingScreen> createState() =>
      _WorkerJoinWaitingScreenState();
}

class _WorkerJoinWaitingScreenState extends State<WorkerJoinWaitingScreen> {
  final JoinRequestService _service = JoinRequestService();
  Timer? _pollTimer;
  String _status = 'pending'; // pending | approved | rejected | expired | ...
  String? _factoryId;
  String? _workerEmail;
  String? _workerName;
  String? _deviceId;
  bool _isCompleting = false;

  @override
  void initState() {
    super.initState();
    _persistPendingRequest();
    _pollTimer = Timer.periodic(const Duration(seconds: 4), (_) => _poll());
    _poll();
  }

  /// حفظ بيانات الطلب المعلق محلياً (code + factory_id + worker info) حتى
  /// لا يفقدها العامل إذا أغلق التطبيق أو هاتفه أثناء انتظار الموافقة.
  Future<void> _persistPendingRequest() async {
    await _service.savePendingRequest(
      code: widget.requestCode,
      factoryId: _factoryId,
      workerEmail: _workerEmail,
      workerName: _workerName,
      deviceId: _deviceId,
    );
  }

  Future<void> _clearPendingRequest() async {
    await _service.clearPendingRequest();
  }

  Future<void> _poll() async {
    if (!mounted || _isCompleting) return;
    final result = await _service.getRequestStatus(widget.requestCode);
    if (!mounted) return;

    final status = result['status']?.toString() ?? 'error';

    // تحديث بيانات الطلب المحلية دائماً (حتى لو الحالة لم تتغيّر) لإثراء
    // البيانات المحفوظة factory_id + worker info قبل أي خروج محتمل
    final factory = result['factory']?.toString();
    final email = result['email']?.toString();
    final name = result['name']?.toString();
    final deviceId = result['device_id']?.toString();
    if (factory != null && factory.isNotEmpty) _factoryId = factory;
    if (email != null && email.isNotEmpty) _workerEmail = email;
    if (name != null && name.isNotEmpty) _workerName = name;
    if (deviceId != null && deviceId.isNotEmpty) _deviceId = deviceId;
    if (status == 'pending' || status == 'approved') {
      _persistPendingRequest();
    }

    if (status == _status && status == 'pending') return;

    setState(() {
      _status = status;
    });

    if (status == 'approved' && _factoryId != null && _factoryId!.isNotEmpty) {
      await _completeLink(_factoryId!);
    } else if (status != 'pending' &&
        status != 'approved' &&
        status != 'error') {
      // 'error' حالة مؤقتة (مشكلة شبكة) — نُبقي الاستطلاع مستمراً
      _pollTimer?.cancel();
    }
  }

  Future<void> _completeLink(String factoryId) async {
    if (_isCompleting) return;
    _isCompleting = true;
    _pollTimer?.cancel();

    try {
      final authService = context.read<AuthService>();
      final currentUser = Supabase.instance.client.auth.currentUser;
      // جهاز عامل: بلا جلسة بعد، أو بجلسة مجهولة أُنشئت في محاولة
      // ربط سابقة (retry) — كلا الحالتين يمر بمسار هوية الجهاز.
      final isAnonymousDevice = currentUser == null ||
          currentUser.appMetadata['provider'] == 'anonymous';

      // مسار الحسابات المسجلة: ربط عبر profiles كالمعتاد.
      // مسار الجهاز غير المسجل: إنشاء هوية مجهولة + ربط خادمي عبر RPC
      // (linkDeviceToFactory) قبل أي حفظ محلي للارتباط.
      debugPrint(
          '🔗 WorkerJoinWaitingScreen._completeLink: بدء الربط | isAnonymousDevice=$isAnonymousDevice | factoryId=$factoryId | workerEmail=$_workerEmail | workerName=$_workerName | requestCode=${widget.requestCode}');
      final error = isAnonymousDevice
          ? await authService.linkDeviceToFactory(
              factoryId: factoryId,
              workerEmail: _workerEmail,
              workerName: _workerName,
              joinRequestCode: widget.requestCode,
            )
          : await authService.linkToFactory(
              factoryId,
              joinRequestCode: widget.requestCode,
            );
      if (!mounted) return;
      if (error == null) {
        // مسح الطلب المحلي فقط بعد نجاح الربط الخادمي والتنزيل؛
        // عند الفشل يبقى الطلب لإتاحة إعادة المحاولة/الاستئناف.
        await _clearPendingRequest();
        if (!mounted) return;
        UIUtils.showInfoSnackBar(
          message: 'تم اعتماد طلبك وربط جهازك بالمصنع بنجاح',
          backgroundColor: Colors.green,
          icon: Icons.check_circle_outline,
        );
        if (isAnonymousDevice) {
          // توجيه الجهاز مباشرة للشاشة الرئيسية (وضع العمل داخل المصنع)
          Navigator.of(context).pushReplacement(
            MaterialPageRoute(builder: (_) => const HomeScreen()),
          );
          WidgetsBinding.instance.addPostFrameCallback((_) {
            NotificationNavigationService.markAppReady();
          });
        } else {
          Navigator.of(context).pop();
        }
      } else {
        setState(() {
          _status = 'link_error';
          _isCompleting = false;
        });
        UIUtils.showInfoSnackBar(
          message: error,
          backgroundColor: Colors.red,
          icon: Icons.error_outline,
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _status = 'link_error';
          _isCompleting = false;
        });
      }
    }
  }

  Future<void> _cancelRequest() async {
    _pollTimer?.cancel();
    await _service.cancelJoinRequest(widget.requestCode);
    await _clearPendingRequest();
    if (mounted) Navigator.of(context).pop();
  }

  /// الخروج من شاشة الانتظار دون إلغاء الطلب — يبقى الطلب معلقاً ويُحفظ
  /// محلياً، ويمكن للمدير الموافقة عليه لاحقاً مع إشعار عند فتح التطبيق.
  void _exitWaiting() {
    _pollTimer?.cancel();
    if (mounted) Navigator.of(context).pop();
  }

  @override
  void dispose() {
    _pollTimer?.cancel();
    super.dispose();
  }

  String _formatCode(String code) {
    if (code.length == 6) {
      return '${code.substring(0, 3)} ${code.substring(3)}';
    }
    return code;
  }

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        appBar: AppBar(title: const Text('طلب انضمام')),
        body: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: _buildBody(),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildBody() {
    switch (_status) {
      case 'approved':
        return _buildMessageCard(
          icon: Icons.verified_user,
          iconColor: Colors.green,
          title: 'تم اعتماد طلبك!',
          subtitle: 'جاري ربط حسابك بالمصنع...',
          child: const Padding(
            padding: EdgeInsets.only(top: 16),
            child: Center(child: CircularProgressIndicator()),
          ),
        );
      case 'rejected':
        return _buildMessageCard(
          icon: Icons.cancel_outlined,
          iconColor: Colors.red,
          title: 'تم رفض طلب الانضمام',
          subtitle:
              'قام مدير المصنع برفض طلبك. يمكنك التواصل معه أو إعادة إرسال طلب جديد.',
          actions: [
            _buildActionButton(
              label: 'رجوع',
              icon: Icons.arrow_back,
              color: Colors.blue,
              onPressed: () => Navigator.of(context).pop(),
            ),
          ],
        );
      case 'expired':
        return _buildMessageCard(
          icon: Icons.timer_off_outlined,
          iconColor: Colors.orange,
          title: 'انتهت صلاحية الطلب',
          subtitle:
              'لم يتم الرد على طلبك خلال 24 ساعة. يرجى مسح الكود مجدداً لإرسال طلب جديد.',
          actions: [
            _buildActionButton(
              label: 'رجوع',
              icon: Icons.arrow_back,
              color: Colors.blue,
              onPressed: () => Navigator.of(context).pop(),
            ),
          ],
        );
      case 'missing':
      case 'invalid':
        return _buildMessageCard(
          icon: Icons.error_outline,
          iconColor: Colors.red,
          title: 'تعذر العثور على الطلب',
          subtitle: 'ربما تم إلغاء الطلب أو حذفه. يرجى مسح الكود مجدداً.',
          actions: [
            _buildActionButton(
              label: 'رجوع',
              icon: Icons.arrow_back,
              color: Colors.blue,
              onPressed: () => Navigator.of(context).pop(),
            ),
          ],
        );
      case 'link_error':
        return _buildMessageCard(
          icon: Icons.link_off,
          iconColor: Colors.orange,
          title: 'خطأ في إتمام الربط',
          subtitle:
              'تم اعتماد طلبك لكن حدث خطأ أثناء الربط. اضغط إعادة المحاولة.',
          actions: [
            _buildActionButton(
              label: 'إعادة المحاولة',
              icon: Icons.refresh,
              color: Colors.blue,
              onPressed: () {
                setState(() => _status = 'approved');
                if (_factoryId != null) _completeLink(_factoryId!);
              },
            ),
            _buildActionButton(
              label: 'رجوع',
              icon: Icons.arrow_back,
              color: Colors.grey,
              onPressed: () => Navigator.of(context).pop(),
            ),
          ],
        );
      case 'error':
        return _buildMessageCard(
          icon: Icons.cloud_off,
          iconColor: Colors.orange,
          title: 'مشكلة في الاتصال',
          subtitle: 'تعذر التحقق من حالة الطلب. سيتم إعادة المحاولة تلقائياً.',
          child: const Padding(
            padding: EdgeInsets.only(top: 16),
            child: Center(child: CircularProgressIndicator()),
          ),
          actions: [
            _buildActionButton(
              label: 'إلغاء الطلب',
              icon: Icons.cancel_outlined,
              color: Colors.red,
              onPressed: _cancelRequest,
            ),
          ],
        );
      default: // pending
        return _buildMessageCard(
          icon: Icons.hourglass_top,
          iconColor: Colors.blue,
          title: 'طلبك قيد المراجعة',
          subtitle:
              'تم إرسال طلب انضمامك إلى المصنع بنجاح.\nفي انتظار موافقة مدير المصنع على تسجيلك وتحديد قسمك وصلاحياتك.',
          child: Column(
            children: [
              const SizedBox(height: 16),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 24, vertical: 10),
                decoration: BoxDecoration(
                  color: Colors.blue.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(12),
                  border:
                      Border.all(color: Colors.blue.withValues(alpha: 0.25)),
                ),
                child: Column(
                  children: [
                    const Text('كود طلبك',
                        style: TextStyle(fontSize: 12, color: Colors.grey)),
                    const SizedBox(height: 4),
                    Directionality(
                      textDirection: TextDirection.ltr,
                      child: Text(
                        _formatCode(widget.requestCode),
                        style: const TextStyle(
                          fontSize: 28,
                          fontWeight: FontWeight.bold,
                          letterSpacing: 3,
                          color: Colors.blue,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              const Text(
                'سيتم إشعارك فور اعتماد الطلب. يمكنك الخروج من هذه الشاشة واستخدام هاتفك بشكل طبيعي — الطلب محفوظ وسيتم استئنافه تلقائياً.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12, color: Colors.grey),
              ),
              const SizedBox(height: 8),
              const Center(child: CircularProgressIndicator()),
            ],
          ),
          actions: [
            _buildActionButton(
              label: 'العودة لاحقاً',
              icon: Icons.exit_to_app,
              color: Colors.blueGrey,
              onPressed: _exitWaiting,
            ),
            _buildActionButton(
              label: 'إلغاء الطلب',
              icon: Icons.cancel_outlined,
              color: Colors.red,
              onPressed: _cancelRequest,
            ),
          ],
        );
    }
  }

  Widget _buildMessageCard({
    required IconData icon,
    required Color iconColor,
    required String title,
    required String subtitle,
    Widget? child,
    List<Widget>? actions,
  }) {
    return Card(
      elevation: 2,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 72, color: iconColor),
            const SizedBox(height: 16),
            Text(
              title,
              style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 10),
            Text(
              subtitle,
              style: const TextStyle(fontSize: 14, color: Colors.grey),
              textAlign: TextAlign.center,
            ),
            if (child != null) child,
            if (actions != null) ...[
              const SizedBox(height: 20),
              ...actions,
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildActionButton({
    required String label,
    required IconData icon,
    required Color color,
    required VoidCallback onPressed,
  }) {
    return SizedBox(
      width: double.infinity,
      child: ElevatedButton.icon(
        onPressed: onPressed,
        icon: Icon(icon, size: 18),
        label: Text(label, style: const TextStyle(fontWeight: FontWeight.bold)),
        style: ElevatedButton.styleFrom(
          backgroundColor: color,
          foregroundColor: Colors.white,
          padding: const EdgeInsets.symmetric(vertical: 12),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
          ),
        ),
      ),
    );
  }
}
