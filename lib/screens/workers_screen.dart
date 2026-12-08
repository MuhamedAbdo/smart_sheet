import 'package:flutter/material.dart';
import 'package:smart_sheet/widgets/worker_form.dart';
import 'package:smart_sheet/widgets/worker_list.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:smart_sheet/models/worker_model.dart';
import 'package:smart_sheet/widgets/active_absences_dashboard.dart';
import 'package:smart_sheet/utils/ui_utils.dart';
import 'package:smart_sheet/utils/auth_helper.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:smart_sheet/services/sync_service.dart';

class WorkersScreen extends StatelessWidget {
  final String departmentBoxName;
  final String departmentTitle;
  final bool isTerminatedSection;

  const WorkersScreen({
    super.key,
    required this.departmentBoxName,
    required this.departmentTitle,
    this.isTerminatedSection = false,
  });

  @override
  Widget build(BuildContext context) {
    // تحديد كود القسم المفلتر بناءً على departmentBoxName المُمرر
    String? filterDept;
    if (departmentBoxName == 'workers_flexo') {
      filterDept = 'flexo';
    } else if (departmentBoxName == 'workers_production') {
      filterDept = 'production_line';
    } else if (departmentBoxName == 'workers_crushing') {
      filterDept = 'die_cutting';
    } else if (departmentBoxName == 'workers_staple') {
      filterDept =
          'staples'; // الدبوس والتعبئة — كود مستقل عن die_cutting (التكسير)
    } else if (departmentBoxName == 'workers_general_mgmt') {
      filterDept = 'general_mgmt';
    } else if (departmentBoxName == 'workers_technical_support') {
      filterDept = 'technical_support';
    } else if (departmentBoxName == 'workers_quality_control') {
      filterDept = 'quality_control';
    } else if (departmentBoxName == 'workers_accounting') {
      filterDept = 'accounting';
    } else if (departmentBoxName == 'workers_stores') {
      filterDept = 'stores';
    } else if (departmentBoxName == 'workers_sales') {
      filterDept = 'sales';
    } else if (departmentBoxName == 'workers_secretariat') {
      filterDept = 'secretariat';
    } else if (departmentBoxName == 'workers_maintenance') {
      filterDept = 'maintenance';
    } else if (departmentBoxName == 'workers_hr') {
      filterDept = 'hr';
    }

    if (Hive.isBoxOpen('workers')) {
      final box = Hive.box<Worker>('workers');
      return _buildScreenContent(context, box, filterDept);
    }

    return FutureBuilder<Box<Worker>>(
      future: Hive.openBox<Worker>('workers'),
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const Scaffold(
            body: Center(child: CircularProgressIndicator()),
          );
        }

        if (snapshot.hasError) {
          return Scaffold(
            appBar: AppBar(title: Text(departmentTitle)),
            body: const Center(
              child: Padding(
                padding: EdgeInsets.all(20.0),
                child: Text(
                  "❌ خطأ: الصندوق مفتوح بنوع مختلف.\nيرجى إعادة تشغيل التطبيق.",
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Colors.red),
                ),
              ),
            ),
          );
        }

        final Box<Worker> box = snapshot.data!;
        return _buildScreenContent(context, box, filterDept);
      },
    );
  }

  Widget _buildScreenContent(
      BuildContext context, Box<Worker> box, String? filterDept) {
    // إغلاق الإجراءات المؤقتة القديمة في الخلفية
    Worker.autoCloseHourlyActionsGlobal();

    // صلاحيات صفحة "المنتهية خدمتهم"
    final bool isAdminOrFactoryAdmin = AuthHelper.isAdminOrFactoryAdmin;
    final bool isHR = AuthHelper.currentUserIsHR();
    final bool isSupervisor = AuthHelper.currentUserIsSupervisor();
    final String? viewerDept = AuthHelper.currentUserDepartment;
    // مشاهدة فقط لرئيس/مشرف القسم على منتهية خدمة قسمه (وليس للأدمن/HR الذين يمتلكون وصولاً كاملاً)
    final bool terminatedPageReadOnly =
        !isAdminOrFactoryAdmin && !isHR && isSupervisor && viewerDept == filterDept;

    // إذا كان قسم المنتهية خدمتهم، حصر العرض على Admin / HR (كامل) ورئيس القسم (مشاهدة فقط لقسمه)
    if (isTerminatedSection &&
        !AuthHelper.currentUserCanViewTerminated(filterDept ?? '')) {
      return Scaffold(
        appBar: AppBar(title: Text("🚫 $departmentTitle")),
        body: const Center(
          child: Padding(
            padding: EdgeInsets.all(20.0),
            child: Text(
              "⛔ غير مسموح لك بالوصول إلى قسم المنتهية خدمتهم.\nهذا القسم محصور على مسؤول النظام (Admin) وإدارة الموارد البشرية (HR) ورؤساء الأقسام (مشاهدة قسمهم فقط).",
              textAlign: TextAlign.center,
              style: TextStyle(color: Colors.red),
            ),
          ),
        ),
      );
    }

    return Scaffold(
      resizeToAvoidBottomInset: true,
      appBar: AppBar(
        title: isTerminatedSection
            ? FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerRight,
                child: Text("🚫 $departmentTitle - المنتهية خدمتهم"),
              )
            : FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerRight,
                child: Text("👷‍♂️ $departmentTitle - العمال"),
              ),
        centerTitle: true,
        leading: isTerminatedSection
            ? IconButton(
                icon: const Icon(Icons.arrow_back),
                tooltip: "العودة للعمال النشطين",
                onPressed: () => Navigator.pop(context),
              )
            : null,
        actions: [
          // زر الوصول لقسم المنتهية خدمتهم (للأقسام العادية فقط)
          if (!isTerminatedSection)
            ValueListenableBuilder<Box<Worker>>(
              valueListenable: box.listenable(),
              builder: (context, _, __) {
                if (!AuthHelper.currentUserCanViewTerminated(
                    filterDept ?? '')) {
                  return const SizedBox.shrink();
                }
                final terminatedCount = box.values
                    .where((w) => w.isTerminated && w.department == filterDept)
                    .length;
                if (terminatedCount == 0) return const SizedBox.shrink();
                return IconButton(
                  icon: Stack(
                    children: [
                      const Icon(Icons.history_toggle_off, color: Colors.redAccent),
                      Positioned(
                        right: 0,
                        top: 0,
                        child: Container(
                          padding: const EdgeInsets.all(2),
                          decoration: BoxDecoration(
                            color: Colors.red,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          constraints: const BoxConstraints(minWidth: 16, minHeight: 16),
                          child: Text(
                            '$terminatedCount',
                            style: const TextStyle(color: Colors.white, fontSize: 10),
                            textAlign: TextAlign.center,
                          ),
                        ),
                      ),
                    ],
                  ),
                  tooltip: "المنتهية خدمتهم ($terminatedCount)",
                  onPressed: () {
                    Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => WorkersScreen(
                          departmentBoxName: departmentBoxName,
                          departmentTitle: departmentTitle,
                          isTerminatedSection: true,
                        ),
                      ),
                    );
                  },
                );
              },
            ),
          IconButton(
            icon: const Icon(Icons.auto_fix_high, color: Colors.blueAccent),
            tooltip: "حذف التكرارات",
            onPressed: () => _cleanDuplicates(context, box, filterDept),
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
              child: Column(
                children: [
                  if (!isTerminatedSection)
                    ActiveAbsencesDashboard(
                        workerBox: box, filterDepartment: filterDept),
                  Expanded(
                      child:
                          WorkerList(
                            box: box,
                            filterDepartment: filterDept,
                            isTerminatedSection: isTerminatedSection,
                            isReadOnly: terminatedPageReadOnly,
                            viewerDepartment: viewerDept,
                          ),
                      ),
                ],
              ),
            ),
          ),
        ),
      ),
      floatingActionButton: isTerminatedSection
          ? const SizedBox.shrink()
          : ValueListenableBuilder<Box<Worker>>(
              valueListenable: box.listenable(),
              builder: (context, _, __) {
                // فحص RBAC: هل يملك المستخدم صلاحية إضافة عامل في هذا القسم تحديداً؟
                if (!AuthHelper.currentUserCanManageWorkers(
                    filterDept ?? '', 'canAddWorker')) {
                  return const SizedBox.shrink();
                }
                return FloatingActionButton(
                  heroTag: "workers_fab",
                  onPressed: () => WorkerForm.show(context,
                      box: box, defaultDepartment: filterDept),
                  child: const Icon(Icons.add),
                );
              },
            ),
    );
  }

  void _cleanDuplicates(
      BuildContext context, Box<Worker> box, String? filterDept) async {
    final Map<String, Worker> uniqueWorkers = {};
    final List<dynamic> keysToDelete = [];

    // تحديد العمال الفريدين (الاسم + الهاتف)
    for (int i = 0; i < box.length; i++) {
      final worker = box.getAt(i);
      if (worker == null) continue;

      // في قسم المنتهية خدمتهم، نعرض فقط العمال المنتهية خدمتهم
      if (isTerminatedSection && !worker.isTerminated) continue;

      // في الأقسام العادية، نستبعد العمال المنتهية خدمتهم ونطبق تصفية القسم
      if (!isTerminatedSection) {
        if (worker.isTerminated) continue;
        if (filterDept != null && worker.department != filterDept) continue;
      }

      final identifier = "${worker.name.trim()}_${worker.phone.trim()}";

      if (uniqueWorkers.containsKey(identifier)) {
        // إذا وجدنا تكراراً، نضيف مفتاحه للحذف
        keysToDelete.add(box.keyAt(i));
      } else {
        uniqueWorkers[identifier] = worker;
      }
    }

    if (keysToDelete.isEmpty) {
      if (context.mounted) {
        UIUtils.showInfoSnackBar(
          message: "✅ لا يوجد تكرارات لحذفها",
          backgroundColor: Colors.green,
          icon: Icons.check_circle,
        );
      }
      return;
    }

    // تأكيد الحذف
    if (context.mounted) {
      UIUtils.showDeleteConfirmation(
        context: context,
        title: "حذف التكرارات",
        content:
            "تم العثور على ${keysToDelete.length} سجل مكرر. هل تريد حذفهم؟",
        confirmLabel: "حذف الكل",
        onConfirm: () async {
          for (final key in keysToDelete) {
            final w = box.get(key);
            if (w != null) {
              final syncId = w.syncId ?? key.toString();
              try {
                await Supabase.instance.client
                    .from('workers')
                    .delete()
                    .eq('sync_id', syncId);
                debugPrint(
                    '🗑️ [_cleanDuplicates] تم الحذف المباشر من السحابة [sync_id=$syncId]');
              } catch (e) {
                debugPrint('⚠️ [_cleanDuplicates] الحذف المباشر فشل: $e');
              }
              // اختياري: نضعه في الطابور احتياطاً لو انقطعت الشبكة
              SyncService.instance.pushToQueue(
                'workers',
                {'sync_id': syncId, 'id': syncId},
                operation: 'delete',
              );
            }
            await box.delete(key);
          }
          if (context.mounted) {
            UIUtils.showInfoSnackBar(
              message: "✅ تم حذف التكرارات بنجاح",
              backgroundColor: Colors.blue,
              icon: Icons.cleaning_services,
            );
          }
        },
      );
    }
  }
}
