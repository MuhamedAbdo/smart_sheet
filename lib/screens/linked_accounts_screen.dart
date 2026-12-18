import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smart_sheet/services/auth_service.dart';
import 'package:smart_sheet/services/join_request_service.dart';
import 'package:smart_sheet/services/kill_switch_service.dart';
import 'package:smart_sheet/widgets/worker_form.dart';
import 'package:smart_sheet/models/worker_model.dart';
import 'package:smart_sheet/models/worker_action_model.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:smart_sheet/utils/ui_utils.dart';
import 'package:smart_sheet/utils/arabic_search_helper.dart';
import 'package:smart_sheet/widgets/smart_sheet_card.dart';

class LinkedAccountsScreen extends StatefulWidget {
  const LinkedAccountsScreen({super.key});

  @override
  State<LinkedAccountsScreen> createState() => _LinkedAccountsScreenState();
}

class _LinkedAccountsScreenState extends State<LinkedAccountsScreen> {
  final _supabase = Supabase.instance.client;
  bool _isLoading = true;
  bool _isRefreshingPending = false;
  List<Map<String, dynamic>> _profiles = [];
  Map<String, String> _workerNames = {};
  List<Map<String, dynamic>> _pendingRequests = [];
  List<Map<String, dynamic>> _deviceWorkers = [];
  RealtimeChannel? _joinRequestsChannel;
  RealtimeChannel? _workersWatchChannel;

  @override
  void initState() {
    super.initState();
    _fetchLinkedAccounts();
    _subscribeJoinRequests();
  }

  @override
  void dispose() {
    _joinRequestsChannel?.unsubscribe();
    _workersWatchChannel?.unsubscribe();
    super.dispose();
  }

  /// اشتراك Realtime على جدول pairing_codes — يحدّث قائمة طلبات الانضمام
  /// المعلقة تلقائياً فور إرسال/تعديل/اعتماد أي طلب، مع بقاء زر التحديث
  /// اليدوي (AppBar) يعمل كما هو.
  void _subscribeJoinRequests() {
    try {
      _joinRequestsChannel = _supabase
          .channel('join_requests_watch')
          .onPostgresChanges(
            event: PostgresChangeEvent.all,
            schema: 'public',
            table: 'pairing_codes',
            callback: (_) => _refreshPendingRequests(),
          )
          .subscribe();
      debugPrint('📡 LinkedAccounts: اشتراك Realtime لطلبات الانضمام مفعّل');
    } catch (e) {
      debugPrint('⚠️ LinkedAccounts: فشل تفعيل Realtime لطلبات الانضمام: $e');
    }

    // ✅ اشتراك أيضاً على جدول workers — يعكس فوراً حالة "الجهاز مرتبط"
    // بعد أن يسجّل جهاز العامل نفسه سحابياً (device_id / is_device_linked)
    // عبر KillSwitchService.registerDevice، دون انتظار تحديث يدوي.
    try {
      _workersWatchChannel = _supabase
          .channel('workers_link_status_watch')
          .onPostgresChanges(
            event: PostgresChangeEvent.update,
            schema: 'public',
            table: 'workers',
            callback: (payload) {
              final oldRecord = payload.oldRecord;
              final newRecord = payload.newRecord;
              final email = newRecord['email']?.toString() ?? '';
              final oldDevice = oldRecord['device_id']?.toString() ?? '';
              final newDevice = newRecord['device_id']?.toString() ?? '';
              final oldLinked = oldRecord['is_device_linked'];
              final newLinked = newRecord['is_device_linked'];
              debugPrint(
                  '📡 Realtime workers UPDATE: email=$email | device_id: $oldDevice → $newDevice | is_device_linked: $oldLinked → $newLinked');
              _fetchLinkedAccounts(silent: true);
            },
          )
          .subscribe();
      debugPrint('📡 LinkedAccounts: اشتراك Realtime لحالة ربط الأجهزة مفعّل');
    } catch (e) {
      debugPrint('⚠️ LinkedAccounts: فشل تفعيل Realtime لحالة الربط: $e');
    }
  }

  /// تحديث خفيف لقائمة الطلبات المعلقة فقط (دون إعادة جلب الحسابات).
  Future<void> _refreshPendingRequests() async {
    if (_isRefreshingPending || !mounted) return;
    final factoryId = context.read<AuthService>().factoryId;
    if (factoryId == null) return;

    _isRefreshingPending = true;
    try {
      final pending =
          await JoinRequestService().fetchPendingJoinRequests(factoryId);
      if (!mounted) return;
      setState(() => _pendingRequests = pending);
      debugPrint('🔄 LinkedAccounts: تحديث لحظي — ${pending.length} طلب معلق');
    } catch (e) {
      debugPrint('⚠️ LinkedAccounts: فشل التحديث اللحظي لطلبات الانضمام: $e');
    } finally {
      _isRefreshingPending = false;
    }
  }

  /// [silent] = true عند الاستدعاء من Realtime: يحدّث القوائم دون إظهار
  /// مؤشر التحميل الكامل حتى لا يومض الشاشة مع كل تحديث لسجل عامل.
  Future<void> _fetchLinkedAccounts({bool silent = false}) async {
    if (silent && _isLoading) return; // تحديث يدوي جارٍ — لا تداخل
    setState(() {
      if (!silent) _isLoading = true;
    });
    try {
      final factoryId = context.read<AuthService>().factoryId;
      if (factoryId == null) return;

      final profilesRes = await _supabase
          .from('profiles')
          .select('id, role, factory_id, status, email')
          .eq('factory_id', factoryId);

      final workersRes = await _supabase
          .from('workers')
          .select(
              'id, sync_id, name, email, job, department, factory_id, device_id, is_device_linked, status')
          .not('email', 'is', null);

      Map<String, String> namesMap = {};
      for (var w in workersRes) {
        if (w['email'] != null) {
          namesMap[w['email'].toString().toLowerCase().trim()] =
              w['name'].toString();
        }
      }

      // عمال مرتبطون بأجهزة (join request) ليس لديهم صف في profiles —
      // نجلبهم من جدول workers مباشرة لعرضهم ضمن "الأجهزة المرتبطة".
      final profileEmails = <String>{
        for (final p in profilesRes)
          (p['email']?.toString() ?? '').toLowerCase().trim(),
      }..remove('');
      final deviceWorkers = <Map<String, dynamic>>[];
      for (final w in workersRes) {
        final wEmail = w['email']?.toString() ?? '';
        if (wEmail.isEmpty) continue;
        if (w['factory_id']?.toString() != factoryId) continue;
        if (profileEmails.contains(wEmail.toLowerCase().trim())) continue;
        deviceWorkers.add(w);
        debugPrint(
            '📊 LinkedAccounts._fetchLinkedAccounts: عامل جهاز | name=${w['name']} | email=$wEmail | device_id=${w['device_id']} | is_device_linked=${w['is_device_linked']}');
      }

      List<Map<String, dynamic>> pending = [];
      try {
        pending =
            await JoinRequestService().fetchPendingJoinRequests(factoryId);
      } catch (e) {
        debugPrint('⚠️ LinkedAccounts: فشل جلب طلبات الانضمام: $e');
      }

      setState(() {
        _profiles = List<Map<String, dynamic>>.from(profilesRes);
        _workerNames = namesMap;
        _pendingRequests = pending;
        _deviceWorkers = deviceWorkers;
      });
    } catch (e) {
      debugPrint('Error fetching linked accounts: $e');
      if (mounted) {
        UIUtils.showInfoSnackBar(
            message: 'فشل تحميل الحسابات المرتبطة',
            backgroundColor: Colors.red);
      }
    } finally {
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  Future<void> _unlinkAccount(String profileId) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('فك الارتباط'),
        content: const Text(
            'هل أنت متأكد من فك ارتباط هذا الحساب؟ سيتم طرده نهائياً.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('إلغاء'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
            child: const Text('طرد', style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );
    if (confirm != true) return;

    try {
      await _supabase
          .from('profiles')
          .update({'factory_id': null}).eq('id', profileId);
      UIUtils.showInfoSnackBar(
          message: 'تم فك ارتباط الحساب بنجاح', backgroundColor: Colors.green);
      _fetchLinkedAccounts();
    } catch (e) {
      UIUtils.showInfoSnackBar(
          message: 'فشل فك الارتباط', backgroundColor: Colors.red);
    }
  }

  Future<void> _toggleSuspend(String profileId, String currentStatus) async {
    final newStatus = currentStatus == 'suspended' ? 'active' : 'suspended';
    final actionName = newStatus == 'suspended' ? 'إيقاف' : 'تفعيل';

    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('$actionName الحساب'),
        content: Text('هل أنت متأكد من $actionName هذا الحساب مؤقتاً؟'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('إلغاء'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('تأكيد'),
          ),
        ],
      ),
    );
    if (confirm != true) return;

    try {
      await _supabase
          .from('profiles')
          .update({'status': newStatus}).eq('id', profileId);
      UIUtils.showInfoSnackBar(
          message: 'تم $actionName الحساب بنجاح',
          backgroundColor: Colors.green);
      _fetchLinkedAccounts();
    } catch (e) {
      UIUtils.showInfoSnackBar(
          message: 'فشل $actionName الحساب', backgroundColor: Colors.red);
    }
  }

  Future<void> _managePermissions(
      String profileId, String role, String? email, String? workerName) async {
    if (email != null && email != 'غير متوفر' && workerName != null) {
      // العامل موجود بالفعل، نقوم بتخطي نافذة الإدخال وفتح بياناته مباشرة
      _openWorkerFormDirectly(email);
      return;
    }

    final nameController = TextEditingController(text: workerName ?? '');
    final emailController = TextEditingController(
        text: (email != 'غير متوفر') ? (email ?? '') : '');

    await showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('إعداد سجل الصلاحيات'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(
                'لإدارة صلاحيات هذا الحساب، نحتاج لإنشاء سجل عامل له (أو ربطه بسجل موجود عبر الإيميل).'),
            const SizedBox(height: 10),
            TextField(
              controller: nameController,
              decoration: const InputDecoration(
                  labelText: 'اسم الجهاز/الحساب (مثال: جهاز السكرتارية)'),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: emailController,
              readOnly:
                  email != null && email != 'غير متوفر' && email.isNotEmpty,
              decoration:
                  const InputDecoration(labelText: 'البريد الإلكتروني للحساب'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('إلغاء'),
          ),
          ElevatedButton(
            onPressed: () async {
              final currentFactoryId = context.read<AuthService>().factoryId;
              Navigator.pop(ctx);
              if (nameController.text.isEmpty || emailController.text.isEmpty) {
                UIUtils.showInfoSnackBar(
                    message: 'يرجى إدخال البيانات',
                    backgroundColor: Colors.red);
                return;
              }

              showDialog(
                context: context,
                barrierDismissible: false,
                builder: (_) => const AlertDialog(
                  content: Row(
                    children: [
                      CircularProgressIndicator(),
                      SizedBox(width: 20),
                      Text('جاري إعداد الصلاحيات...'),
                    ],
                  ),
                ),
              );

              try {
                // Check if worker already exists by email
                final existingWorkers = await _supabase
                    .from('workers')
                    .select()
                    .eq('email', emailController.text.trim());
                Worker workerObj;
                final box = Hive.box<Worker>('workers');

                if (existingWorkers.isNotEmpty) {
                  final data = existingWorkers.first;
                  workerObj = Worker.fromJson(data);
                  workerObj.id = data['id'];
                  workerObj.email = data['email'];
                } else {
                  // Create new worker
                  final newWorkerData = {
                    'name': nameController.text.trim(),
                    'email': emailController.text.trim(),
                    'job': 'إدارة/سكرتارية',
                    'department': 'general_mgmt',
                    'is_device_linked': true,
                    'factory_id': currentFactoryId,
                  };

                  final inserted = await _supabase
                      .from('workers')
                      .insert(newWorkerData)
                      .select()
                      .single();
                  workerObj = Worker.fromJson(inserted);
                  workerObj.id = inserted['id'];
                  workerObj.email = inserted['email'];
                }

                // Add or update in local Hive box
                bool found = false;
                for (int i = 0; i < box.length; i++) {
                  if (box.getAt(i)?.id == workerObj.id) {
                    await box.putAt(i, workerObj);
                    found = true;
                    break;
                  }
                }
                if (!found) {
                  await box.add(workerObj);
                }

                if (mounted) Navigator.pop(context); // Close loading

                // Open Worker Form
                if (mounted) {
                  showDialog(
                    context: context,
                    builder: (_) => WorkerForm(
                      existingWorker: workerObj,
                      box: Hive.box<Worker>('workers'),
                    ),
                  );
                }
              } catch (e) {
                if (mounted) Navigator.pop(context);
                UIUtils.showInfoSnackBar(
                    message: 'حدث خطأ: $e', backgroundColor: Colors.red);
              }
            },
            child: const Text('متابعة'),
          ),
        ],
      ),
    );
  }

  Future<void> _openWorkerFormDirectly(String email) async {
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => const AlertDialog(
        content: Row(
          children: [
            CircularProgressIndicator(),
            SizedBox(width: 20),
            Text('جاري تحميل بيانات الصلاحيات...'),
          ],
        ),
      ),
    );

    try {
      final existingWorkers =
          await _supabase.from('workers').select().eq('email', email.trim());
      Worker workerObj;
      final box = Hive.box<Worker>('workers');

      if (existingWorkers.isNotEmpty) {
        final data = existingWorkers.first;
        workerObj = Worker.fromJson(data);
        workerObj.id = data['id'];
        workerObj.email = data['email'];

        // Add or update in local Hive box
        bool found = false;
        for (int i = 0; i < box.length; i++) {
          if (box.getAt(i)?.id == workerObj.id) {
            await box.putAt(i, workerObj);
            found = true;
            break;
          }
        }
        if (!found) {
          await box.add(workerObj);
        }

        if (mounted) Navigator.pop(context); // Close loading

        if (mounted) {
          showDialog(
            context: context,
            builder: (_) => WorkerForm(
              existingWorker: workerObj,
              box: Hive.box<Worker>('workers'),
            ),
          );
        }
      } else {
        if (mounted) Navigator.pop(context);
        UIUtils.showInfoSnackBar(
            message: 'لم يتم العثور على سجل العامل',
            backgroundColor: Colors.red);
      }
    } catch (e) {
      if (mounted) Navigator.pop(context);
      UIUtils.showInfoSnackBar(
          message: 'حدث خطأ: $e', backgroundColor: Colors.red);
    }
  }

  // ─── طلبات انضمام العمال (Join Requests) ────────────────────────────────

  /// أقسام المصنع (key = كود Hive، value = المسمى الرسمي)
  /// نسخة مطابقة لـ WorkerForm.departmentOptions (خاصة/private هناك).
  static const Map<String, String> _departmentOptions = {
    'flexo': 'قسم الفلكسو',
    'production_line': 'قسم خط الإنتاج',
    'die_cutting': 'قسم التكسير',
    'staples': 'قسم الدبوس والتعبئة',
    'general_mgmt': 'الإدارة العامة وإدارة الإنتاج',
    'technical_support': 'قسم الدعم الفني والتجهيزات',
    'quality_control': 'قسم مراقبة الجودة',
    'accounting': 'قسم الحسابات والمالية',
    'stores': 'قسم المخازن واللوجستيات',
    'sales': 'قسم المبيعات والتعاقدات',
    'secretariat': 'قسم السكرتارية والمكتب الأمامي',
    'maintenance': 'قسم الصيانة',
    'hr': 'قسم الموارد البشرية (HR)',
  };

  /// خريطة القسم ↔ وظائفه (المفتاح = المسمى الرسمي للقسم)
  /// نسخة مطابقة لـ WorkerForm.departmentJobsMap.
  static const Map<String, List<String>> _departmentJobsMap = {
    'قسم الفلكسو': ['رئيس القسم', 'مشرف', 'فني', 'مساعد', 'عامل'],
    'قسم خط الإنتاج': ['رئيس القسم', 'مشرف', 'فني', 'مساعد', 'عامل'],
    'قسم التكسير': ['رئيس القسم', 'مشرف', 'فني', 'مساعد', 'عامل'],
    'قسم الدبوس والتعبئة': ['رئيس القسم', 'مشرف', 'فني', 'مساعد', 'عامل'],
    'الإدارة العامة وإدارة الإنتاج': [
      'مدير الإنتاج',
      'مشرف عام الإنتاج',
      'مشرف وردية',
      'موظف إداري',
    ],
    'قسم الدعم الفني والتجهيزات': [
      'فني مونتاج أكلاشيهات',
      'فني فورم وتكسير',
      'فني عينات / تصميم',
    ],
    'قسم مراقبة الجودة': [
      'مدير الجودة',
      'مراقب جودة (صالة الإنتاج)',
      'فني مختبر / معمل',
    ],
    'قسم الحسابات والمالية': [
      'مدير حسابات',
      'محاسب عملاء',
      'محاسب موردين',
      'خزينة / كاشير',
    ],
    'قسم المخازن واللوجستيات': [
      'مدير مخازن',
      'أمين مخزن رولات',
      'أمين مخزن إنتاج تام',
      'أمين مخزن خامات مساعدة',
      'سائق كلارك',
    ],
    'قسم المبيعات والتعاقدات': [
      'مدير مبيعات',
      'مسؤول مبيعات / مندوب',
    ],
    'قسم السكرتارية والمكتب الأمامي': [
      'سكرتارية تنفيذية',
      'مسؤول إصدار أوامر التشغيل',
      'مدخل بيانات إداري',
    ],
    'قسم الصيانة': ['مهندس صيانة', 'فني صيانة', 'رئيس قسم'],
    'قسم الموارد البشرية (HR)': [
      'مدير موارد بشرية',
      'أخصائي موارد بشرية',
      'شؤون عاملين',
    ],
  };

  /// بناء قائمة الأقسام: الثابتة + المخصصة المحفوظة في SharedPreferences.
  Future<List<Map<String, String>>> _loadDepartmentOptions() async {
    final codes = <String>[..._departmentOptions.keys];
    final labels = <String>[..._departmentOptions.values];
    try {
      final prefs = await SharedPreferences.getInstance();
      final custom = prefs.getStringList('custom_departments') ?? [];
      for (final d in custom) {
        final dept = d.trim();
        if (dept.isNotEmpty && !codes.contains(dept)) {
          codes.add(dept);
          labels.add(dept);
        }
      }
    } catch (_) {}
    return [
      for (var i = 0; i < codes.length; i++)
        {'code': codes[i], 'label': labels[i]},
    ];
  }

  /// بناء قائمة الوظائف لقسم معيّن: الثابتة + المستخدمة فعلياً + المخصصة.
  Future<List<String>> _loadJobsForDepartment(String deptCode) async {
    final label = _departmentOptions[deptCode] ?? deptCode;
    final jobs = <String>[
      ...(_departmentJobsMap[label] ?? <String>[]),
    ];

    // الوظائف المستخدمة فعلياً في هذا القسم من سجل العمال المحلي
    if (Hive.isBoxOpen('workers')) {
      for (final w in Hive.box<Worker>('workers').values) {
        if (w.department.trim() == deptCode && w.job.trim().isNotEmpty) {
          if (!jobs.contains(w.job.trim())) jobs.add(w.job.trim());
        }
      }
    }

    try {
      final prefs = await SharedPreferences.getInstance();
      final custom = prefs.getStringList('custom_jobs_$deptCode') ?? [];
      for (final j in custom) {
        if (j.trim().isNotEmpty && !jobs.contains(j.trim())) {
          jobs.add(j.trim());
        }
      }
    } catch (_) {}

    if (jobs.isEmpty) jobs.add('عامل');
    return jobs;
  }

  Future<void> _showJoinRequestApproval(Map<String, dynamic> request) async {
    final code = request['code']?.toString() ?? '';
    final requestEmail = request['email']?.toString() ?? '';
    final factoryId = context.read<AuthService>().factoryId ?? '';

    final departments = await _loadDepartmentOptions();
    if (!mounted) return;

    String selectedDept =
        departments.isNotEmpty ? departments.first['code']! : 'flexo';
    List<String> jobs = await _loadJobsForDepartment(selectedDept);
    if (!mounted) return;
    String selectedJob = jobs.isNotEmpty ? jobs.first : 'عامل';

    final nameController =
        TextEditingController(text: request['name']?.toString() ?? '');
    final phoneController =
        TextEditingController(text: request['phone']?.toString() ?? '');

    // صلاحيات الإنتاج
    bool canAdd = false, canEdit = false, canDelete = false;
    // صلاحيات العملاء
    bool canClientsAdd = false,
        canClientsEdit = false,
        canClientsDelete = false;
    // صلاحيات شؤون العاملين
    bool canAddWorker = false,
        canEditWorker = false,
        canDeleteWorker = false,
        canAddWorkerAction = false;
    // صلاحيات الأرشيف
    bool canReadArchive = false,
        canAddArchive = false,
        canRestoreArchive = false,
        canDeleteArchive = false;
    // أوامر التشغيل
    bool canIssueJobOrders = false;

    final decision = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) {
          Widget permTile(String label, bool value, ValueChanged<bool> onCh) =>
              CheckboxListTile(
                title: Text(label, style: const TextStyle(fontSize: 13)),
                value: value,
                dense: true,
                controlAffinity: ListTileControlAffinity.leading,
                contentPadding: EdgeInsets.zero,
                onChanged: (v) => setDlg(() => onCh(v ?? false)),
              );

          return AlertDialog(
            title: const Text('مراجعة طلب انضمام',
                textDirection: TextDirection.rtl),
            content: SizedBox(
              width: 480,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // معلومات الحساب الطالب
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: Colors.blue.withValues(alpha: 0.06),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('الحساب: $requestEmail',
                              style: const TextStyle(fontSize: 13)),
                          if ((request['phone']?.toString() ?? '').isNotEmpty)
                            Text('هاتف مقدم الطلب: ${request['phone']}',
                                style: const TextStyle(
                                    fontSize: 12, color: Colors.grey)),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: nameController,
                      decoration: const InputDecoration(
                        labelText: 'اسم العامل',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                    const SizedBox(height: 10),
                    DropdownButtonFormField<String>(
                      initialValue: selectedDept,
                      decoration: const InputDecoration(
                        labelText: 'القسم',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                      items: departments
                          .map((d) => DropdownMenuItem(
                                value: d['code'],
                                child: Text(d['label']!,
                                    style: const TextStyle(fontSize: 13),
                                    overflow: TextOverflow.ellipsis),
                              ))
                          .toList(),
                      onChanged: (v) async {
                        if (v == null) return;
                        setDlg(() => selectedDept = v);
                        final newJobs = await _loadJobsForDepartment(v);
                        setDlg(() {
                          jobs = newJobs;
                          selectedJob =
                              newJobs.isNotEmpty ? newJobs.first : 'عامل';
                        });
                      },
                    ),
                    const SizedBox(height: 10),
                    DropdownButtonFormField<String>(
                      initialValue: selectedJob,
                      decoration: const InputDecoration(
                        labelText: 'الوظيفة داخل القسم',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                      items: jobs
                          .map((j) => DropdownMenuItem(
                                value: j,
                                child: Text(j,
                                    style: const TextStyle(fontSize: 13)),
                              ))
                          .toList(),
                      onChanged: (v) {
                        if (v != null) setDlg(() => selectedJob = v);
                      },
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: phoneController,
                      decoration: const InputDecoration(
                        labelText: 'رقم الهاتف (اختياري)',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                      keyboardType: TextInputType.phone,
                    ),
                    const SizedBox(height: 8),
                    const Divider(),
                    const Text('الصلاحيات',
                        style: TextStyle(
                            fontWeight: FontWeight.bold, fontSize: 14)),
                    const SizedBox(height: 4),
                    ExpansionTile(
                      title: const Text('🏭 صلاحيات الإنتاج',
                          style: TextStyle(fontSize: 13)),
                      dense: true,
                      tilePadding: EdgeInsets.zero,
                      children: [
                        permTile('إضافة تقارير', canAdd, (v) => canAdd = v),
                        permTile('تعديل تقارير', canEdit, (v) => canEdit = v),
                        permTile('حذف تقارير', canDelete, (v) => canDelete = v),
                      ],
                    ),
                    ExpansionTile(
                      title: const Text('📦 صلاحيات العملاء والأصناف',
                          style: TextStyle(fontSize: 13)),
                      dense: true,
                      tilePadding: EdgeInsets.zero,
                      children: [
                        permTile('إضافة عملاء وأصناف', canClientsAdd,
                            (v) => canClientsAdd = v),
                        permTile('تعديل عملاء وأصناف', canClientsEdit,
                            (v) => canClientsEdit = v),
                        permTile('حذف عملاء وأصناف', canClientsDelete,
                            (v) => canClientsDelete = v),
                      ],
                    ),
                    ExpansionTile(
                      title: const Text('📄 صلاحيات أوامر التشغيل',
                          style: TextStyle(fontSize: 13)),
                      dense: true,
                      tilePadding: EdgeInsets.zero,
                      children: [
                        permTile('إصدار أوامر التشغيل', canIssueJobOrders,
                            (v) => canIssueJobOrders = v),
                      ],
                    ),
                    ExpansionTile(
                      title: const Text('👥 صلاحيات شؤون العاملين',
                          style: TextStyle(fontSize: 13)),
                      dense: true,
                      tilePadding: EdgeInsets.zero,
                      children: [
                        permTile('إضافة عامل', canAddWorker,
                            (v) => canAddWorker = v),
                        permTile('تعديل عامل', canEditWorker,
                            (v) => canEditWorker = v),
                        permTile('حذف عامل', canDeleteWorker,
                            (v) => canDeleteWorker = v),
                        permTile('إضافة حركة عامل', canAddWorkerAction,
                            (v) => canAddWorkerAction = v),
                      ],
                    ),
                    ExpansionTile(
                      title: const Text('🗄️ صلاحيات الأرشيف',
                          style: TextStyle(fontSize: 13)),
                      dense: true,
                      tilePadding: EdgeInsets.zero,
                      children: [
                        permTile('قراءة الأرشيف (جميع الأقسام)', canReadArchive,
                            (v) => canReadArchive = v),
                        permTile('إضافة للأرشيف (نفس القسم فقط)', canAddArchive,
                            (v) => canAddArchive = v),
                        permTile('استعادة الأرشيف (نفس القسم فقط)',
                            canRestoreArchive, (v) => canRestoreArchive = v),
                        permTile('حذف من الأرشيف (نفس القسم فقط)',
                            canDeleteArchive, (v) => canDeleteArchive = v),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, 'rejected'),
                child: const Text('رفض الطلب',
                    style: TextStyle(color: Colors.red)),
              ),
              TextButton(
                onPressed: () async {
                  Navigator.pop(ctx, 'link_existing');
                },
                child: const Text('ربط بعامل موجود',
                    style: TextStyle(color: Colors.blue)),
              ),
              ElevatedButton(
                onPressed: () {
                  if (nameController.text.trim().isEmpty) {
                    UIUtils.showInfoSnackBar(
                        message: 'يرجى إدخال اسم العامل',
                        backgroundColor: Colors.red);
                    return;
                  }
                  Navigator.pop(ctx, 'approved');
                },
                style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.green,
                    foregroundColor: Colors.white),
                child: const Text('اعتماد العامل'),
              ),
            ],
          );
        },
      ),
    );

    if (decision == null || !mounted) return;

    if (decision == 'rejected') {
      await _rejectJoinRequest(code);
      return;
    }

    if (decision == 'link_existing') {
      await _linkToExistingWorker(
        request: request,
        factoryId: factoryId,
      );
      return;
    }

    await _approveJoinRequest(
      code: code,
      requestEmail: requestEmail,
      factoryId: factoryId,
      name: nameController.text.trim(),
      phone: phoneController.text.trim(),
      department: selectedDept,
      job: selectedJob,
      canAdd: canAdd,
      canEdit: canEdit,
      canDelete: canDelete,
      canClientsAdd: canClientsAdd,
      canClientsEdit: canClientsEdit,
      canClientsDelete: canClientsDelete,
      canAddWorker: canAddWorker,
      canEditWorker: canEditWorker,
      canDeleteWorker: canDeleteWorker,
      canAddWorkerAction: canAddWorkerAction,
      canReadArchive: canReadArchive,
      canAddArchive: canAddArchive,
      canRestoreArchive: canRestoreArchive,
      canDeleteArchive: canDeleteArchive,
      canIssueJobOrders: canIssueJobOrders,
    );
  }

  /// جلب عمال المصنع الحاليين (للاختيار عند الربط).
  Future<List<Map<String, dynamic>>> _fetchFactoryWorkers(
      String factoryId) async {
    try {
      final workers = await _supabase
          .from('workers')
          .select(
              'id, sync_id, name, email, phone, job, department, factory_id, '
              'can_add, can_edit, can_delete, '
              'can_manage_clients_add, can_manage_clients_edit, can_manage_clients_delete, '
              'can_add_worker, can_edit_worker, can_delete_worker, can_add_worker_action, '
              'can_read_archive, can_add_archive, can_restore_archive, can_delete_archive, '
              'can_issue_job_orders, status')
          .eq('factory_id', factoryId);
      return List<Map<String, dynamic>>.from(workers);
    } catch (e) {
      debugPrint('❌ _fetchFactoryWorkers: $e');
      return [];
    }
  }

  /// عرض واجهة اختيار عامل موجود من عمال المصنع.
  Future<Map<String, dynamic>?> _showWorkerSelectionDialog(
      String factoryId) async {
    final workers = await _fetchFactoryWorkers(factoryId);
    if (!mounted) return null;

    if (workers.isEmpty) {
      UIUtils.showInfoSnackBar(
          message: 'لا يوجد عمال مسجلين في هذا المصنع',
          backgroundColor: Colors.orange);
      return null;
    }

    final searchController = TextEditingController();
    List<Map<String, dynamic>> filteredWorkers = List.from(workers);

    return await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title:
              const Text('اختر عامل موجود', textDirection: TextDirection.rtl),
          content: SizedBox(
            width: 400,
            height: 400,
            child: Column(
              children: [
                TextField(
                  controller: searchController,
                  decoration: const InputDecoration(
                    labelText: 'بحث بالاسم',
                    prefixIcon: Icon(Icons.search),
                  ),
                  onChanged: (value) {
                    setDlg(() {
                      if (value.trim().isEmpty) {
                        filteredWorkers = List.from(workers);
                      } else {
                        filteredWorkers = workers
                            .where((w) => smartSearchMatch(
                                value, w['name']?.toString() ?? ''))
                            .toList();
                      }
                    });
                  },
                ),
                const SizedBox(height: 10),
                Expanded(
                  child: filteredWorkers.isEmpty
                      ? const Center(child: Text('لا توجد نتائج'))
                      : ListView.builder(
                          itemCount: filteredWorkers.length,
                          itemBuilder: (context, index) {
                            final w = filteredWorkers[index];
                            final name = w['name']?.toString() ?? '';
                            final phone = w['phone']?.toString() ?? '';
                            final job = w['job']?.toString() ?? '';
                            final deptCode = w['department']?.toString() ?? '';
                            final deptLabel =
                                _departmentOptions[deptCode] ?? deptCode;

                            return ListTile(
                              title: Text(name),
                              subtitle: Text(
                                  '$job — $deptLabel${phone.isNotEmpty ? ' — $phone' : ''}'),
                              onTap: () => Navigator.pop(ctx, w),
                            );
                          },
                        ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('إلغاء'),
            ),
          ],
        ),
      ),
    );
  }

  /// عرض واجهة مراجعة بيانات العامل قبل الربط.
  Future<Map<String, dynamic>?> _showWorkerReviewDialog({
    required Map<String, dynamic> request,
    required Map<String, dynamic> selectedWorker,
    required String factoryId,
  }) async {
    final requestName = request['name']?.toString() ?? '';
    final requestPhone = request['phone']?.toString() ?? '';
    final workerName = selectedWorker['name']?.toString() ?? '';
    final workerPhone = selectedWorker['phone']?.toString() ?? '';
    final workerJob = selectedWorker['job']?.toString() ?? '';
    final workerDeptCode = selectedWorker['department']?.toString() ?? '';
    final workerDeptLabel =
        _departmentOptions[workerDeptCode] ?? workerDeptCode;

    // تحميل الصلاحيات الحالية للعامل
    bool canAdd = selectedWorker['can_add'] == true;
    bool canEdit = selectedWorker['can_edit'] == true;
    bool canDelete = selectedWorker['can_delete'] == true;
    bool canClientsAdd = selectedWorker['can_manage_clients_add'] == true;
    bool canClientsEdit = selectedWorker['can_manage_clients_edit'] == true;
    bool canClientsDelete = selectedWorker['can_manage_clients_delete'] == true;
    bool canAddWorker = selectedWorker['can_add_worker'] == true;
    bool canEditWorker = selectedWorker['can_edit_worker'] == true;
    bool canDeleteWorker = selectedWorker['can_delete_worker'] == true;
    bool canAddWorkerAction = selectedWorker['can_add_worker_action'] == true;
    bool canReadArchive = selectedWorker['can_read_archive'] == true;
    bool canAddArchive = selectedWorker['can_add_archive'] == true;
    bool canRestoreArchive = selectedWorker['can_restore_archive'] == true;
    bool canDeleteArchive = selectedWorker['can_delete_archive'] == true;
    bool canIssueJobOrders = selectedWorker['can_issue_job_orders'] == true;

    final departments = await _loadDepartmentOptions();
    if (!mounted) return null;

    String selectedDept = workerDeptCode;
    List<String> jobs = await _loadJobsForDepartment(selectedDept);
    if (!mounted) return null;
    String selectedJob = workerJob.isNotEmpty
        ? workerJob
        : (jobs.isNotEmpty ? jobs.first : 'عامل');

    return await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) {
          Widget permTile(String label, bool value, ValueChanged<bool> onCh) =>
              CheckboxListTile(
                title: Text(label, style: const TextStyle(fontSize: 13)),
                value: value,
                dense: true,
                controlAffinity: ListTileControlAffinity.leading,
                contentPadding: EdgeInsets.zero,
                onChanged: (v) => setDlg(() => onCh(v ?? false)),
              );

          return AlertDialog(
            title: const Text('مراجعة وربط العامل الموجود',
                textDirection: TextDirection.rtl),
            content: SizedBox(
              width: 500,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    // مقارنة البيانات
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: Colors.amber.withValues(alpha: 0.08),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text('مقارنة البيانات:',
                              style: TextStyle(fontWeight: FontWeight.bold)),
                          const SizedBox(height: 8),
                          _buildComparisonRow('الاسم', workerName, requestName),
                          _buildComparisonRow(
                              'الهاتف', workerPhone, requestPhone),
                          Text('القسم الحالي: $workerDeptLabel',
                              style: const TextStyle(fontSize: 12)),
                          Text('الوظيفة الحالية: $workerJob',
                              style: const TextStyle(fontSize: 12)),
                        ],
                      ),
                    ),
                    const SizedBox(height: 12),
                    // تعديل القسم والوظيفة (اختياري)
                    DropdownButtonFormField<String>(
                      initialValue: selectedDept,
                      decoration: const InputDecoration(
                        labelText: 'القسم (يمكن تعديله)',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                      items: departments
                          .map((d) => DropdownMenuItem(
                                value: d['code'],
                                child: Text(d['label']!,
                                    style: const TextStyle(fontSize: 13),
                                    overflow: TextOverflow.ellipsis),
                              ))
                          .toList(),
                      onChanged: (v) async {
                        if (v == null) return;
                        setDlg(() => selectedDept = v);
                        final newJobs = await _loadJobsForDepartment(v);
                        setDlg(() {
                          jobs = newJobs;
                          selectedJob =
                              newJobs.isNotEmpty ? newJobs.first : 'عامل';
                        });
                      },
                    ),
                    const SizedBox(height: 10),
                    DropdownButtonFormField<String>(
                      initialValue: selectedJob,
                      decoration: const InputDecoration(
                        labelText: 'الوظيفة (يمكن تعديلها)',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                      items: jobs
                          .map((j) => DropdownMenuItem(
                                value: j,
                                child: Text(j,
                                    style: const TextStyle(fontSize: 13)),
                              ))
                          .toList(),
                      onChanged: (v) {
                        if (v != null) setDlg(() => selectedJob = v);
                      },
                    ),
                    const SizedBox(height: 12),
                    const Divider(),
                    const Text('الصلاحيات الحالية (يمكن تعديلها)',
                        style: TextStyle(
                            fontWeight: FontWeight.bold, fontSize: 14)),
                    const SizedBox(height: 4),
                    ExpansionTile(
                      title: const Text('🏭 صلاحيات الإنتاج',
                          style: TextStyle(fontSize: 13)),
                      dense: true,
                      tilePadding: EdgeInsets.zero,
                      children: [
                        permTile('إضافة تقارير', canAdd, (v) => canAdd = v),
                        permTile('تعديل تقارير', canEdit, (v) => canEdit = v),
                        permTile('حذف تقارير', canDelete, (v) => canDelete = v),
                      ],
                    ),
                    ExpansionTile(
                      title: const Text('📦 صلاحيات العملاء والأصناف',
                          style: TextStyle(fontSize: 13)),
                      dense: true,
                      tilePadding: EdgeInsets.zero,
                      children: [
                        permTile('إضافة عملاء وأصناف', canClientsAdd,
                            (v) => canClientsAdd = v),
                        permTile('تعديل عملاء وأصناف', canClientsEdit,
                            (v) => canClientsEdit = v),
                        permTile('حذف عملاء وأصناف', canClientsDelete,
                            (v) => canClientsDelete = v),
                      ],
                    ),
                    ExpansionTile(
                      title: const Text('📄 صلاحيات أوامر التشغيل',
                          style: TextStyle(fontSize: 13)),
                      dense: true,
                      tilePadding: EdgeInsets.zero,
                      children: [
                        permTile('إصدار أوامر التشغيل', canIssueJobOrders,
                            (v) => canIssueJobOrders = v),
                      ],
                    ),
                    ExpansionTile(
                      title: const Text('👥 صلاحيات شؤون العاملين',
                          style: TextStyle(fontSize: 13)),
                      dense: true,
                      tilePadding: EdgeInsets.zero,
                      children: [
                        permTile('إضافة عامل', canAddWorker,
                            (v) => canAddWorker = v),
                        permTile('تعديل عامل', canEditWorker,
                            (v) => canEditWorker = v),
                        permTile('حذف عامل', canDeleteWorker,
                            (v) => canDeleteWorker = v),
                        permTile('إضافة حركة عامل', canAddWorkerAction,
                            (v) => canAddWorkerAction = v),
                      ],
                    ),
                    ExpansionTile(
                      title: const Text('🗄️ صلاحيات الأرشيف',
                          style: TextStyle(fontSize: 13)),
                      dense: true,
                      tilePadding: EdgeInsets.zero,
                      children: [
                        permTile('قراءة الأرشيف (جميع الأقسام)', canReadArchive,
                            (v) => canReadArchive = v),
                        permTile('إضافة للأرشيف (نفس القسم فقط)', canAddArchive,
                            (v) => canAddArchive = v),
                        permTile('استعادة الأرشيف (نفس القسم فقط)',
                            canRestoreArchive, (v) => canRestoreArchive = v),
                        permTile('حذف من الأرشيف (نفس القسم فقط)',
                            canDeleteArchive, (v) => canDeleteArchive = v),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('إلغاء'),
              ),
              ElevatedButton(
                onPressed: () => Navigator.pop(ctx, {
                  'worker': selectedWorker,
                  'department': selectedDept,
                  'job': selectedJob,
                  'canAdd': canAdd,
                  'canEdit': canEdit,
                  'canDelete': canDelete,
                  'canClientsAdd': canClientsAdd,
                  'canClientsEdit': canClientsEdit,
                  'canClientsDelete': canClientsDelete,
                  'canAddWorker': canAddWorker,
                  'canEditWorker': canEditWorker,
                  'canDeleteWorker': canDeleteWorker,
                  'canAddWorkerAction': canAddWorkerAction,
                  'canReadArchive': canReadArchive,
                  'canAddArchive': canAddArchive,
                  'canRestoreArchive': canRestoreArchive,
                  'canDeleteArchive': canDeleteArchive,
                  'canIssueJobOrders': canIssueJobOrders,
                }),
                style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.green,
                    foregroundColor: Colors.white),
                child: const Text('تأكيد الربط'),
              ),
            ],
          );
        },
      ),
    );
  }

  /// بناء صف مقارنة بين قيمتين.
  Widget _buildComparisonRow(String label, String oldValue, String newValue) {
    final isDifferent = oldValue != newValue;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        children: [
          SizedBox(
              width: 80,
              child: Text('$label:',
                  style: const TextStyle(
                      fontWeight: FontWeight.bold, fontSize: 12))),
          Expanded(
            child: Text(oldValue.isNotEmpty ? oldValue : 'غير محدد',
                style: TextStyle(
                    fontSize: 12,
                    color: isDifferent ? Colors.grey : Colors.black)),
          ),
          if (newValue.isNotEmpty)
            Text(' → $newValue',
                style: const TextStyle(fontSize: 12, color: Colors.green)),
        ],
      ),
    );
  }

  /// المسار الرئيسي لربط طلب الانضمام بعامل موجود.
  Future<void> _linkToExistingWorker({
    required Map<String, dynamic> request,
    required String factoryId,
  }) async {
    final code = request['code']?.toString() ?? '';
    final requestEmail = request['email']?.toString() ?? '';
    final requestName = request['name']?.toString() ?? '';
    final requestPhone = request['phone']?.toString() ?? '';

    // 1) اختيار العامل
    final selectedWorker = await _showWorkerSelectionDialog(factoryId);
    if (selectedWorker == null || !mounted) return;

    // 2) مراجعة البيانات والصلاحيات
    final reviewData = await _showWorkerReviewDialog(
      request: request,
      selectedWorker: selectedWorker,
      factoryId: factoryId,
    );
    if (reviewData == null || !mounted) return;

    // 3) تنفيذ الربط
    await _executeLinkExistingWorker(
      code: code,
      requestEmail: requestEmail,
      requestName: requestName,
      requestPhone: requestPhone,
      factoryId: factoryId,
      worker: selectedWorker,
      newDepartment: reviewData['department'] as String,
      newJob: reviewData['job'] as String,
      canAdd: reviewData['canAdd'] as bool,
      canEdit: reviewData['canEdit'] as bool,
      canDelete: reviewData['canDelete'] as bool,
      canClientsAdd: reviewData['canClientsAdd'] as bool,
      canClientsEdit: reviewData['canClientsEdit'] as bool,
      canClientsDelete: reviewData['canClientsDelete'] as bool,
      canAddWorker: reviewData['canAddWorker'] as bool,
      canEditWorker: reviewData['canEditWorker'] as bool,
      canDeleteWorker: reviewData['canDeleteWorker'] as bool,
      canAddWorkerAction: reviewData['canAddWorkerAction'] as bool,
      canReadArchive: reviewData['canReadArchive'] as bool,
      canAddArchive: reviewData['canAddArchive'] as bool,
      canRestoreArchive: reviewData['canRestoreArchive'] as bool,
      canDeleteArchive: reviewData['canDeleteArchive'] as bool,
      canIssueJobOrders: reviewData['canIssueJobOrders'] as bool,
    );
  }

  /// تنفيذ عملية ربط العامل الموجود (تحديث سجله دون إنشاء جديد).
  Future<void> _executeLinkExistingWorker({
    required String code,
    required String requestEmail,
    required String requestName,
    required String requestPhone,
    required String factoryId,
    required Map<String, dynamic> worker,
    required String newDepartment,
    required String newJob,
    required bool canAdd,
    required bool canEdit,
    required bool canDelete,
    required bool canClientsAdd,
    required bool canClientsEdit,
    required bool canClientsDelete,
    required bool canAddWorker,
    required bool canEditWorker,
    required bool canDeleteWorker,
    required bool canAddWorkerAction,
    required bool canReadArchive,
    required bool canAddArchive,
    required bool canRestoreArchive,
    required bool canDeleteArchive,
    required bool canIssueJobOrders,
  }) async {
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => const AlertDialog(
        content: Row(
          children: [
            CircularProgressIndicator(),
            SizedBox(width: 20),
            Text('جاري ربط العامل الموجود...',
                textDirection: TextDirection.rtl),
          ],
        ),
      ),
    );

    try {
      // التحقق من أن العامل والطلب والمصنع متطابقون
      final workerFactoryId = worker['factory_id']?.toString();
      if (workerFactoryId != factoryId) {
        throw Exception('العامل المختار لا ينتمي لهذا المصنع');
      }

      final workerId = (worker['id'] ?? worker['sync_id'])?.toString();
      if (workerId == null || workerId.isEmpty) {
        throw Exception('معرّف العامل غير صالح');
      }

      // تجهيز تحديث البيانات
      final updateData = <String, dynamic>{
        'name':
            requestName.trim().isNotEmpty ? requestName.trim() : worker['name'],
        'department': newDepartment,
        'job': newJob,
        'can_add': canAdd,
        'can_edit': canEdit,
        'can_delete': canDelete,
        'can_manage_clients_add': canClientsAdd,
        'can_manage_clients_edit': canClientsEdit,
        'can_manage_clients_delete': canClientsDelete,
        'can_add_worker': canAddWorker,
        'can_edit_worker': canEditWorker,
        'can_delete_worker': canDeleteWorker,
        'can_add_worker_action': canAddWorkerAction,
        'can_read_archive': canReadArchive,
        'can_add_archive': canAddArchive,
        'can_restore_archive': canRestoreArchive,
        'can_delete_archive': canDeleteArchive,
        'can_issue_job_orders': canIssueJobOrders,
      };

      // تحديث الهاتف فقط إذا أدخل العامل رقمًا في الطلب
      if (requestPhone.trim().isNotEmpty) {
        updateData['phone'] = requestPhone.trim();
      }

      // تحديث البريد من طلب الانضمام: ربط جهاز العامل خادميًا
      // (link_approved_worker_device) يبحث عن سجل العامل بهذا البريد
      // بالضبط، وبدونه يبقى البريد null ويرفض الخادم الربط رغم اعتماد
      // الطلب (نفس ما يفعله مسار _approveJoinRequest عند الإنشاء).
      if (requestEmail.trim().isNotEmpty) {
        updateData['email'] = requestEmail.trim();
      }

      // تحديث سجل العامل الموجود (لا إنشاء جديد)
      await _supabase.from('workers').update(updateData).eq('id', workerId);

      // تحديث worker_name في جميع سجلات worker_actions التابعة لهذا العامل
      final oldWorkerName = worker['name']?.toString() ?? '';
      final newWorkerName = updateData['name'] as String;
      if (oldWorkerName != newWorkerName) {
        try {
          await _supabase
              .from('worker_actions')
              .update({'worker_name': newWorkerName}).eq('worker_id', workerId);
          debugPrint(
              '✅ LinkedAccounts: تم تحديث worker_name في worker_actions من "$oldWorkerName" إلى "$newWorkerName"');
        } catch (e) {
          debugPrint(
              '⚠️ LinkedAccounts: فشل تحديث worker_name في worker_actions: $e');
        }
      }

      // تحديث الصندوق المحلي
      try {
        if (Hive.isBoxOpen('workers')) {
          final box = Hive.box<Worker>('workers');
          final existingWorker = box.get(workerId);
          if (existingWorker != null) {
            existingWorker.name = updateData['name'] as String;
            if (requestEmail.trim().isNotEmpty) {
              existingWorker.email = requestEmail.trim();
            }
            existingWorker.department = newDepartment;
            existingWorker.job = newJob;
            existingWorker.canAdd = canAdd;
            existingWorker.canEdit = canEdit;
            existingWorker.canDelete = canDelete;
            existingWorker.canManageClientsAdd = canClientsAdd;
            existingWorker.canManageClientsEdit = canClientsEdit;
            existingWorker.canManageClientsDelete = canClientsDelete;
            existingWorker.canAddWorker = canAddWorker;
            existingWorker.canEditWorker = canEditWorker;
            existingWorker.canDeleteWorker = canDeleteWorker;
            existingWorker.canAddWorkerAction = canAddWorkerAction;
            existingWorker.canReadArchive = canReadArchive;
            existingWorker.canAddArchive = canAddArchive;
            existingWorker.canRestoreArchive = canRestoreArchive;
            existingWorker.canDeleteArchive = canDeleteArchive;
            existingWorker.canIssueJobOrders = canIssueJobOrders;
            if (requestPhone.trim().isNotEmpty) {
              existingWorker.phone = requestPhone.trim();
            }
            await box.put(workerId, existingWorker);
          }
        }

        // تحديث worker_name في worker_actions المحلي
        if (oldWorkerName != newWorkerName &&
            Hive.isBoxOpen('worker_actions')) {
          final actionsBox = Hive.box<WorkerAction>('worker_actions');
          for (var i = 0; i < actionsBox.length; i++) {
            final action = actionsBox.getAt(i);
            if (action != null &&
                action.workerName == oldWorkerName &&
                action.workerId == workerId) {
              action.workerName = newWorkerName;
              await action.save();
            }
          }
          debugPrint(
              '✅ LinkedAccounts: تم تحديث worker_name في worker_actions المحلي');
        }
      } catch (e) {
        debugPrint('⚠️ LinkedAccounts: فشل تحديث Hive المحلي: $e');
      }

      // تعليم طلب الانضمام كـ approved (idempotent: إعادة المحاولة آمنة)
      final marked =
          await JoinRequestService().updateRequestStatus(code, 'approved');
      if (!marked) {
        // تحقق: قد يكون الطلب معتمدًا بالفعل (retry آمن)
        final status = await JoinRequestService().getRequestStatus(code);
        if (status['status']?.toString() != 'approved') {
          throw Exception('تم تحديث العامل لكن تعذر تحديث حالة الطلب');
        }
      }

      if (mounted) Navigator.pop(context); // إغلاق نافذة التحميل
      if (mounted) {
        UIUtils.showInfoSnackBar(
          message:
              'تم ربط الطلب بالعامل "${worker['name']}" بنجاح. سيظهر حسابه مرتبطاً فوراً.',
          backgroundColor: Colors.green,
        );
      }
      _fetchLinkedAccounts();
    } catch (e) {
      if (mounted) Navigator.pop(context); // إغلاق نافذة التحميل
      debugPrint('❌ LinkedAccounts._executeLinkExistingWorker: $e');
      if (mounted) {
        UIUtils.showInfoSnackBar(
          message: 'فشل ربط العامل الموجود: $e',
          backgroundColor: Colors.red,
        );
      }
    }
  }

  /// رفض طلب الانضمام — تحديث حالته في pairing_codes.
  Future<void> _rejectJoinRequest(String code) async {
    final ok = await JoinRequestService().updateRequestStatus(code, 'rejected');
    if (!mounted) return;
    UIUtils.showInfoSnackBar(
      message: ok ? 'تم رفض طلب الانضمام' : 'تعذر تحديث حالة الطلب',
      backgroundColor: ok ? Colors.orange : Colors.red,
    );
    _fetchLinkedAccounts();
  }

  /// اعتماد طلب الانضمام — إنشاء/تحديث سجل العامل في Supabase بالصلاحيات
  /// المحددة، ثم تعليم الطلب كـ approved ليتمكن العامل من إتمام الربط.
  Future<void> _approveJoinRequest({
    required String code,
    required String requestEmail,
    required String factoryId,
    required String name,
    required String phone,
    required String department,
    required String job,
    required bool canAdd,
    required bool canEdit,
    required bool canDelete,
    required bool canClientsAdd,
    required bool canClientsEdit,
    required bool canClientsDelete,
    required bool canAddWorker,
    required bool canEditWorker,
    required bool canDeleteWorker,
    required bool canAddWorkerAction,
    required bool canReadArchive,
    required bool canAddArchive,
    required bool canRestoreArchive,
    required bool canDeleteArchive,
    required bool canIssueJobOrders,
  }) async {
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (_) => const AlertDialog(
        content: Row(
          children: [
            CircularProgressIndicator(),
            SizedBox(width: 20),
            Text('جاري اعتماد العامل...', textDirection: TextDirection.rtl),
          ],
        ),
      ),
    );

    try {
      // 1) البحث عن سجل عامل موجود بنفس البريد لتجنّب تعارض unique_worker_email
      String? existingSyncId;
      try {
        final existing = await _supabase
            .from('workers')
            .select('sync_id, id')
            .eq('email', requestEmail)
            .maybeSingle();
        existingSyncId = (existing?['sync_id'] ?? existing?['id'])?.toString();
      } catch (_) {}

      final worker = Worker(
        id: existingSyncId,
        name: name,
        phone: phone,
        job: job,
        department: department,
        factoryId: factoryId,
        email: requestEmail,
        canAdd: canAdd,
        canEdit: canEdit,
        canDelete: canDelete,
        canManageClientsAdd: canClientsAdd,
        canManageClientsEdit: canClientsEdit,
        canManageClientsDelete: canClientsDelete,
        canAddWorker: canAddWorker,
        canEditWorker: canEditWorker,
        canDeleteWorker: canDeleteWorker,
        canAddWorkerAction: canAddWorkerAction,
        canReadArchive: canReadArchive,
        canAddArchive: canAddArchive,
        canRestoreArchive: canRestoreArchive,
        canDeleteArchive: canDeleteArchive,
        canIssueJobOrders: canIssueJobOrders,
        status: 'active',
      );

      final payload = worker.toJson();
      if (existingSyncId != null) {
        payload['sync_id'] = existingSyncId;
        payload['id'] = existingSyncId;
      }

      // 2) رفع سجل العامل للسحابة (upsert على sync_id مثل طابور المزامنة)
      try {
        await _supabase
            .from('workers')
            .upsert(payload, onConflict: 'sync_id')
            .select();
      } on PostgrestException catch (e) {
        // تعارض البريد الإلكتروني — جلب sync_id الموجود وإعادة المحاولة
        if (e.code == '23505' && e.message.contains('unique_worker_email')) {
          final existing = await _supabase
              .from('workers')
              .select('sync_id, id')
              .eq('email', requestEmail)
              .maybeSingle();
          final serverSyncId =
              (existing?['sync_id'] ?? existing?['id'])?.toString();
          if (serverSyncId == null) rethrow;
          payload['sync_id'] = serverSyncId;
          payload['id'] = serverSyncId;
          await _supabase
              .from('workers')
              .upsert(payload, onConflict: 'sync_id')
              .select();
        } else {
          rethrow;
        }
      }

      // 3) تحديث الصندوق المحلي حتى يظهر العامل فوراً على جهاز المدير
      try {
        if (Hive.isBoxOpen('workers')) {
          final box = Hive.box<Worker>('workers');
          await box.put(worker.syncId!, worker);
        }
      } catch (e) {
        debugPrint('⚠️ LinkedAccounts: فشل تحديث Hive المحلي: $e');
      }

      // 4) تعليم طلب الانضمام كـ approved — يلتقطه جهاز العامل خلال ثوانٍ
      final marked =
          await JoinRequestService().updateRequestStatus(code, 'approved');
      if (!marked) {
        throw Exception('تم إنشاء العامل لكن تعذر تحديث حالة الطلب');
      }

      if (mounted) Navigator.pop(context); // إغلاق نافذة التحميل
      if (mounted) {
        UIUtils.showInfoSnackBar(
          message: 'تم اعتماد العامل "$name" بنجاح. سيظهر حسابه مرتبطاً فوراً.',
          backgroundColor: Colors.green,
        );
      }
      _fetchLinkedAccounts();
    } catch (e) {
      if (mounted) Navigator.pop(context); // إغلاق نافذة التحميل
      debugPrint('❌ LinkedAccounts._approveJoinRequest: $e');
      if (mounted) {
        UIUtils.showInfoSnackBar(
          message: 'فشل اعتماد العامل: $e',
          backgroundColor: Colors.red,
        );
      }
    }
  }

  /// تحديث يدوي لحالة ربط جهاز عامل محدد من السحاب.
  /// يُستخدم للتصحيح عندما لا يتطابق العرض مع الحالة السحابية الفعلية.
  Future<void> _refreshWorkerDeviceStatus(String workerId) async {
    try {
      final worker = await _supabase
          .from('workers')
          .select(
              'id, sync_id, name, email, device_id, is_device_linked, factory_id')
          .or('id.eq.$workerId,sync_id.eq.$workerId')
          .maybeSingle()
          .then((value) => value); // يُفرض Supabase تخطي الكاش (fresh read)
      if (worker == null) {
        UIUtils.showInfoSnackBar(
          message: 'لم يُعثر على سجل العامل في السحاب',
          backgroundColor: Colors.red,
        );
        return;
      }
      final deviceId = worker['device_id']?.toString() ?? '';
      final isLinked = worker['is_device_linked'] == true;
      final factoryId = worker['factory_id']?.toString() ?? '';
      final email = worker['email']?.toString() ?? '';
      debugPrint(
          '🔄 _refreshWorkerDeviceStatus: workerId=$workerId | factory_id=$factoryId | email=$email | device_id=$deviceId | is_device_linked=$isLinked');
      UIUtils.showInfoSnackBar(
        message: isLinked
            ? 'الحالة السحابية: الجهاز مرتبط (device_id: $deviceId)'
            : 'الحالة السحابية: بانتظار ربط الجهاز (device_id: $deviceId)',
        backgroundColor: isLinked ? Colors.green : Colors.orange,
      );
      await _fetchLinkedAccounts();
    } catch (e) {
      debugPrint('❌ _refreshWorkerDeviceStatus: $e');
      UIUtils.showInfoSnackBar(
        message: 'فشل تحديث الحالة: $e',
        backgroundColor: Colors.red,
      );
    }
  }

  /// فك ربط جهاز عامل معتمد (device worker) — يصفّر device_id و
  /// is_device_linked في سجل العامل بالسحابة عبر KillSwitchService.
  Future<void> _unlinkWorkerDevice(Map<String, dynamic> worker) async {
    final name = worker['name']?.toString() ?? '';
    final email = worker['email']?.toString() ?? '';
    final workerId = (worker['id'] ?? worker['sync_id'])?.toString() ?? '';

    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('فك ربط الجهاز'),
        content: Text(
            'هل أنت متأكد من فك ربط جهاز "$name"؟ سيُطلب من الجهاز إعادة إرسال طلب انضمام.',
            textDirection: TextDirection.rtl),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('إلغاء'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(backgroundColor: Colors.red),
            child:
                const Text('فك الربط', style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );
    if (confirm != true) return;

    try {
      await KillSwitchService.instance.unlinkDevice(workerId, email: email);
      if (!mounted) return;
      UIUtils.showInfoSnackBar(
          message: 'تم فك ربط جهاز "$name"', backgroundColor: Colors.green);
      _fetchLinkedAccounts();
    } catch (e) {
      if (!mounted) return;
      UIUtils.showInfoSnackBar(
          message: 'فشل فك الربط: $e', backgroundColor: Colors.red);
    }
  }

  /// قسم عرض عمال الأجهزة المعتمدين (join request) الذين لا يملكون
  /// حساب Supabase مسجل — يظهرون هنا ببياناتهم وحالة ربط أجهزتهم.
  Widget _buildDeviceWorkersSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          margin: const EdgeInsets.only(bottom: 12),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: Colors.blue.withValues(alpha: 0.10),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: Colors.blue.withValues(alpha: 0.35)),
          ),
          child: Row(
            children: [
              const Icon(Icons.smartphone, color: Colors.blue),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'أجهزة العمال المعتمدة (${_deviceWorkers.length})',
                  style: const TextStyle(
                      fontWeight: FontWeight.bold, fontSize: 14),
                ),
              ),
            ],
          ),
        ),
        ..._deviceWorkers.map((w) {
          final name = w['name']?.toString() ?? '';
          final email = w['email']?.toString() ?? '';
          final isGuestEmail =
              email.toLowerCase().endsWith('@guest.smartsheet');
          final displayEmail = isGuestEmail ? 'حساب جهاز العامل' : email;
          final job = w['job']?.toString() ?? '';
          final deptCode = w['department']?.toString() ?? '';
          final deptLabel = _departmentOptions[deptCode] ?? deptCode;
          final deviceLinked = w['is_device_linked'] == true ||
              (w['device_id']?.toString() ?? '').isNotEmpty;
          final isTerminated = w['status']?.toString() == 'terminated';

          final statusText = isTerminated
              ? 'منتهي الخدمة'
              : deviceLinked
                  ? 'الجهاز مرتبط'
                  : 'بانتظار ربط الجهاز';
          final statusColor = isTerminated
              ? Colors.red
              : deviceLinked
                  ? Colors.green
                  : Colors.orange;

          return SmartSheetCard(
            margin: const EdgeInsets.only(bottom: 12),
            child: ListTile(
              contentPadding: const EdgeInsets.all(14),
              leading: CircleAvatar(
                backgroundColor: Colors.blue.withValues(alpha: 0.15),
                child: const Icon(Icons.smartphone, color: Colors.blue),
              ),
              title: Text(
                name.isNotEmpty ? name : displayEmail,
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
              subtitle: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (job.isNotEmpty || deptLabel.isNotEmpty)
                    Text(
                      [job, deptLabel].where((s) => s.isNotEmpty).join(' — '),
                      style: const TextStyle(fontSize: 12),
                    ),
                  Text('الحساب: $displayEmail',
                      style: const TextStyle(fontSize: 12)),
                  Text('الحالة: $statusText',
                      style: TextStyle(
                          fontSize: 12,
                          color: statusColor,
                          fontWeight: FontWeight.bold)),
                ],
              ),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (!deviceLinked && !isTerminated)
                    IconButton(
                      tooltip: 'تحديث حالة الجهاز من السحاب',
                      icon: const Icon(Icons.sync, size: 20),
                      onPressed: () => _refreshWorkerDeviceStatus(
                          (w['id'] ?? w['sync_id'])?.toString() ?? ''),
                    ),
                  IconButton(
                    tooltip: 'إدارة الصلاحيات',
                    icon: const Icon(Icons.security, color: Colors.blueGrey),
                    onPressed: () => _managePermissions(
                        (w['id'] ?? w['sync_id'])?.toString() ?? '',
                        'worker_device',
                        email,
                        name.isNotEmpty ? name : null),
                  ),
                  IconButton(
                    tooltip: 'فك ربط الجهاز',
                    icon: const Icon(Icons.link_off, color: Colors.red),
                    onPressed: () => _unlinkWorkerDevice(w),
                  ),
                ],
              ),
            ),
          );
        }),
        const SizedBox(height: 8),
      ],
    );
  }

  /// قسم طلبات انضمام العمال المعلقة في أعلى القائمة.
  Widget _buildPendingRequestsSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          margin: const EdgeInsets.only(bottom: 12),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
          decoration: BoxDecoration(
            color: Colors.orange.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: Colors.orange.withValues(alpha: 0.4)),
          ),
          child: Row(
            children: [
              const Icon(Icons.person_add_alt, color: Colors.orange),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'طلبات انضمام جديدة (${_pendingRequests.length}) — بانتظار اعتمادك',
                  style: const TextStyle(
                      fontWeight: FontWeight.bold, fontSize: 14),
                ),
              ),
            ],
          ),
        ),
        ..._pendingRequests.map((req) {
          final name = req['name']?.toString() ?? '';
          final email = req['email']?.toString() ?? '';
          final phone = req['phone']?.toString() ?? '';
          final ts = req['ts']?.toString() ?? '';
          return SmartSheetCard(
            margin: const EdgeInsets.only(bottom: 12),
            child: ListTile(
              contentPadding: const EdgeInsets.all(14),
              leading: const CircleAvatar(
                backgroundColor: Colors.orange,
                child: Icon(Icons.hourglass_top, color: Colors.white),
              ),
              title: Text(
                name.isNotEmpty ? name : email,
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
              subtitle: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('الحساب: $email', style: const TextStyle(fontSize: 12)),
                  if (phone.isNotEmpty)
                    Text('الهاتف: $phone',
                        style: const TextStyle(fontSize: 12)),
                  if (ts.isNotEmpty)
                    Text(
                        'أُرسل: ${ts.substring(0, ts.length > 16 ? 16 : ts.length)}',
                        style:
                            const TextStyle(fontSize: 11, color: Colors.grey)),
                ],
              ),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    tooltip: 'اعتماد',
                    icon: const Icon(Icons.check_circle, color: Colors.green),
                    onPressed: () => _showJoinRequestApproval(req),
                  ),
                  IconButton(
                    tooltip: 'رفض',
                    icon: const Icon(Icons.cancel, color: Colors.red),
                    onPressed: () =>
                        _rejectJoinRequest(req['code']?.toString() ?? ''),
                  ),
                ],
              ),
            ),
          );
        }),
        const SizedBox(height: 8),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('إدارة الحسابات المرتبطة'),
        centerTitle: true,
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            tooltip: 'تحديث الحالات من السحاب',
            onPressed: _isLoading ? null : _fetchLinkedAccounts,
          ),
        ],
      ),
      body: Directionality(
        textDirection: TextDirection.rtl,
        child: Center(
          child: Container(
            margin:
                const EdgeInsets.symmetric(vertical: 24.0, horizontal: 16.0),
            decoration: BoxDecoration(
              color: Theme.of(context).brightness == Brightness.dark
                  ? const Color(0xFF1E293B)
                  : Theme.of(context)
                      .colorScheme
                      .surfaceContainerHighest
                      .withValues(alpha: 0.3),
              borderRadius: BorderRadius.circular(24.0),
            ),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 600),
              child: _isLoading
                  ? const Center(child: CircularProgressIndicator())
                  : (_profiles.isEmpty &&
                          _pendingRequests.isEmpty &&
                          _deviceWorkers.isEmpty)
                      ? const Center(
                          child: Text('لا توجد حسابات مرتبطة حالياً.'))
                      : ListView.builder(
                          padding: const EdgeInsets.all(16),
                          itemCount: _profiles.length +
                              (_pendingRequests.isNotEmpty ? 1 : 0) +
                              (_deviceWorkers.isNotEmpty ? 1 : 0),
                          itemBuilder: (context, index) {
                            var i = index;
                            if (_pendingRequests.isNotEmpty) {
                              if (i == 0) return _buildPendingRequestsSection();
                              i--;
                            }
                            if (_deviceWorkers.isNotEmpty) {
                              if (i == 0) return _buildDeviceWorkersSection();
                              i--;
                            }
                            final profile = _profiles[i];
                            final isSuspended =
                                profile['status'] == 'suspended';
                            final role = profile['role'] ?? 'employee';
                            final email =
                                profile['email']?.toString() ?? 'غير متوفر';
                            final workerName =
                                _workerNames[email.toLowerCase().trim()];

                            return SmartSheetCard(
                                margin: const EdgeInsets.only(bottom: 12),
                                child: Container(
                                  decoration: BoxDecoration(
                                    borderRadius: BorderRadius.circular(16),
                                    border: Border.all(
                                      color: isSuspended
                                          ? Colors.redAccent
                                          : Colors.grey.shade300,
                                      width: isSuspended ? 2 : 1,
                                    ),
                                  ),
                                  child: ListTile(
                                    contentPadding: const EdgeInsets.all(16),
                                    leading: CircleAvatar(
                                      backgroundColor: isSuspended
                                          ? Colors.red.withValues(alpha: 0.2)
                                          : Colors.blue.withValues(alpha: 0.2),
                                      child: Icon(
                                        role == 'admin'
                                            ? Icons.admin_panel_settings
                                            : Icons.computer,
                                        color: isSuspended
                                            ? Colors.red
                                            : Colors.blue,
                                      ),
                                    ),
                                    title: Text(workerName ??
                                        'حساب غير مسمى (ID: ${profile['id'].toString().substring(0, 8)})'),
                                    subtitle: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        const SizedBox(height: 4),
                                        Text('الإيميل: $email',
                                            style: TextStyle(
                                                color: Colors.grey.shade700)),
                                        const SizedBox(height: 2),
                                        Text(
                                            'الدور: ${role == 'admin' ? 'مدير' : 'جهاز مرتبط'}'),
                                        const SizedBox(height: 4),
                                        Text(
                                          isSuspended
                                              ? 'الحالة: موقوف مؤقتاً'
                                              : 'الحالة: نشط',
                                          style: TextStyle(
                                            color: isSuspended
                                                ? Colors.red
                                                : Colors.green,
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                      ],
                                    ),
                                    trailing: Wrap(
                                      spacing: 0,
                                      children: [
                                        IconButton(
                                          tooltip: 'إدارة الصلاحيات',
                                          icon: const Icon(Icons.security,
                                              color: Colors.blueGrey),
                                          onPressed: () => _managePermissions(
                                              profile['id'],
                                              role,
                                              email,
                                              workerName),
                                        ),
                                        IconButton(
                                          tooltip: isSuspended
                                              ? 'تفعيل الحساب'
                                              : 'إيقاف مؤقت',
                                          icon: Icon(
                                            isSuspended
                                                ? Icons.play_arrow
                                                : Icons.pause,
                                            color: isSuspended
                                                ? Colors.green
                                                : Colors.orange,
                                          ),
                                          onPressed: () => _toggleSuspend(
                                              profile['id'],
                                              profile['status'] ?? 'active'),
                                        ),
                                        IconButton(
                                          tooltip: 'فك الارتباط والطرد',
                                          icon: const Icon(Icons.link_off,
                                              color: Colors.red),
                                          onPressed: () =>
                                              _unlinkAccount(profile['id']),
                                        ),
                                      ],
                                    ),
                                  ),
                                ));
                          },
                        ),
            ),
          ),
        ),
      ),
    );
  }
}
