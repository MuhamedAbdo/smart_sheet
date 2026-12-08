import 'package:flutter/material.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:smart_sheet/models/worker_model.dart';
import 'package:smart_sheet/models/live_session.dart';
import 'package:smart_sheet/widgets/worker_card.dart';
import 'package:smart_sheet/screens/worker_details_screen.dart';
import 'package:smart_sheet/widgets/worker_form.dart';
import 'package:smart_sheet/utils/ui_utils.dart';
import 'package:smart_sheet/services/sync_service.dart';
import 'package:smart_sheet/services/supabase_manager.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:smart_sheet/utils/auth_helper.dart';
import 'package:uuid/uuid.dart';

class WorkerList extends StatelessWidget {
  final Box<Worker> box; // ✅ إضافة الحقل
  final String? filterDepartment; // ✅ تصفية حية حسب القسم
  final bool isTerminatedSection; // ✅ قسم المنتهية خدمتهم
  final bool isReadOnly; // ✅ مشاهدة فقط (رئيس/مشرف قسم على منتهية خدمة قسمه)
  final String? viewerDepartment; // ✅ قسم المشاهد (لتصفية منتهية خدمته في وضع القراءة فقط)

  const WorkerList({
    super.key,
    required this.box,
    this.filterDepartment,
    this.isTerminatedSection = false,
    this.isReadOnly = false,
    this.viewerDepartment,
  });

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<Box<Worker>>(
      valueListenable: box.listenable(),
      builder: (context, Box<Worker> box, _) {
        final allWorkers = box.values.toList();
        final filteredWorkers = isTerminatedSection
            ? allWorkers.where((w) {
                if (isReadOnly && viewerDepartment != null) {
                  // رئيس/مشرف قسم: يشاهد فقط منتهية خدمة قسمه
                  return w.isTerminated && w.department == viewerDepartment;
                }
                // أدمن / HR: جميع المنتهية خدمتهم
                return w.isTerminated;
              }).toList()
            : filterDepartment == null
                ? allWorkers.where((w) => !w.isTerminated).toList()
                : allWorkers
                    .where((w) => w.department == filterDepartment && !w.isTerminated)
                    .toList();

        // ✅ ترتيب تصاعدي بناءً على الرتبة الإدارية والتشغيلية
        filteredWorkers.sort(
            (a, b) => _getJobWeight(a.job).compareTo(_getJobWeight(b.job)));

        if (filteredWorkers.isEmpty) {
          return const Center(child: Text("🚫 لا يوجد عمال في هذا القسم بعد"));
        }

        return ListView.builder(
          itemCount: filteredWorkers.length,
          itemBuilder: (context, index) {
            final worker = filteredWorkers[index];
            // ✅ فحص RBAC لكل عامل بناءً على قسمه الفعلي — يمنع التعديل/الحذف على عمال أقسام أخرى
            // في وضع القراءة فقط (رئيس/مشرف قسم) تُعطّل كل إجراءات التعديل تمامًا
            final bool canEditWorker =
                !isReadOnly && AuthHelper.currentUserCanManageWorkers(worker.department, 'canEditWorker');
            final bool canDeleteWorker =
                !isReadOnly && AuthHelper.currentUserCanManageWorkers(worker.department, 'canDeleteWorker');
            // تعديل المنتهية خدمتهم (إنهاء/إعادة تعيين/نقل/تعديل تاريخ) محصور على الأدمن و HR فقط
            final bool canManageTerminated =
                !isReadOnly &&
                AuthHelper.currentUserCanManageTerminated(worker.department, 'canEditWorker');
            return WorkerCard(
              worker: worker,
              isTerminatedSection: isTerminatedSection,
              onEdit: canEditWorker
                  ? () => WorkerForm.show(
                        context,
                        existingWorker: worker,
                        box: box,
                        defaultDepartment: filterDepartment,
                      )
                  : null,
              onDelete: canDeleteWorker
                  ? () {
                      final hiveKey = worker.key;
                      final syncId = worker.syncId ?? hiveKey.toString();
                      UIUtils.showDeleteConfirmation(
                        context: context,
                        title: "حذف العامل",
                        content:
                            "هل أنت متأكد من حذف العامل \"${worker.name}\"؟",
                        onConfirm: () async {
                          final messenger = ScaffoldMessenger.of(context);
                          final workerJson = worker.toJson();
                          if (hiveKey != null) {
                            await box.delete(hiveKey);
                          }
                          try {
                            // ✅ الحذف المباشر لتجنب عودة العامل المحذوف عند إعادة التشغيل قبل معالجة الطابور
                            await Supabase.instance.client
                                .from('workers')
                                .delete()
                                .eq('sync_id', syncId);
                            debugPrint(
                                '🗑️ [WorkerList] تم الحذف المباشر من السحابة [sync_id=$syncId]');
                          } catch (e) {
                            debugPrint(
                                '⚠️ [WorkerList] الحذف المباشر فشل، سيتم الاعتماد على الطابور: $e');
                          }
                          SyncService.instance.pushToQueue(
                            'workers',
                            {'sync_id': syncId, 'id': syncId},
                            operation: 'delete',
                          );
                          debugPrint(
                              '🗑️ [WorkerList] تم إرسال طلب حذف [sync_id=$syncId] إلى Queue');
                          if (!context.mounted) return;
                          messenger.clearSnackBars();
                          UIUtils.showUndoSnackBar(
                            context: context,
                            message: "تم حذف العامل",
                            onUndo: () async {
                              messenger.clearSnackBars();
                              if (hiveKey != null) {
                                await box.put(hiveKey, worker);
                              }
                              SyncService.instance
                                  .pushToQueue('workers', workerJson);
                              debugPrint(
                                  '↩️ [WorkerList] إلغاء الحذف — تم إعادة sync_id=$syncId');
                            },
                          );
                        },
                      );
                    }
                  : null,
              onTerminate: canManageTerminated && !worker.isTerminated
                  ? () => _terminateWorker(context, worker, box)
                  : null,
              onReinstate: canManageTerminated && worker.isTerminated
                  ? () => _reinstateWorker(context, worker, box)
                  : null,
              onTransfer: canManageTerminated && !worker.isTerminated
                  ? () => _transferWorker(context, worker, box)
                  : null,
              onEditTerminatedAt:
                  canManageTerminated && worker.isTerminated
                      ? () => _editTerminatedAt(context, worker, box)
                      : null,
              onTap: () {
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) =>
                        WorkerDetailsScreen(worker: worker, box: box),
                  ),
                );
              },
            );
          }
        );
      }
    );
  }

  // ═══════════════════════════════════════════════════════════════════════════════
  // إجراءات إنهاء الخدمة وإعادة التعيين والنقل بين الأقسام
  // ═══════════════════════════════════════════════════════════════════════════════

  Future<void> _terminateWorker(
      BuildContext context, Worker worker, Box<Worker> box) async {
    final TextEditingController reasonCtrl = TextEditingController();
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('إنهاء خدمة العامل'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('هل أنت متأكد من إنهاء خدمة "${worker.name}"؟'),
            const SizedBox(height: 12),
            TextField(
              controller: reasonCtrl,
              decoration: const InputDecoration(
                labelText: 'سبب إنهاء الخدمة',
                border: OutlineInputBorder(),
              ),
              maxLines: 2,
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('إلغاء'),
          ),
          ElevatedButton.icon(
            onPressed: () => Navigator.pop(ctx, true),
            icon: const Icon(Icons.cancel_schedule_send, color: Colors.red),
            label: const Text('تأكيد إنهاء الخدمة', style: TextStyle(color: Colors.red)),
            style: ElevatedButton.styleFrom(backgroundColor: Colors.red.withValues(alpha: 0.1)),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    final hiveKey = worker.key;
    final syncId = worker.syncId ?? hiveKey?.toString();
    if (syncId == null) return;

    final now = DateTime.now().toUtc().toIso8601String();
    final factoryId = await SupabaseManager.getFactoryId();
    final currentEmail = Supabase.instance.client.auth.currentUser?.email ?? 'system';

    // تحديث السجل محلياً في Hive
    try {
      if (worker.isInBox) {
        // ✅ إغلاق أي حركات نشطة (إجازات/غياب/إذن/تأمين) عند إنهاء الخدمة
        for (final action in worker.actions) {
          if (action.isActive && action.returnDate == null) {
            action.returnDate = DateTime.now();
            action.endTimeHour = DateTime.now().hour;
            action.endTimeMinute = DateTime.now().minute;
            await action.save();
          }
        }

        worker.status = 'terminated';
        worker.terminatedAt = DateTime.now();
        worker.terminatedReason = reasonCtrl.text.trim();
        worker.terminatedBy = currentEmail;
        worker.previousDepartment = worker.department;
        final history = List<Map<String, dynamic>>.from(worker.transferHistory);
        history.add({
          'action_type': 'terminate',
          'from_department': worker.department,
          'to_department': null,
          'transferred_at': now,
          'transferred_by': currentEmail,
          'reason': reasonCtrl.text.trim(),
        });
        worker.transferHistory = history;
        await worker.save();
      } else {
        // ✅ إغلاق أي حركات نشطة للنسخة غير المحفوظة في الصندوق
        final updatedActions = worker.actions.map((action) {
          if (action.isActive && action.returnDate == null) {
            return action.copyWith(
              returnDate: DateTime.now(),
              endTimeHour: DateTime.now().hour,
              endTimeMinute: DateTime.now().minute,
            );
          }
          return action;
        }).toList();

        final updated = worker.copyWith(
          status: 'terminated',
          terminatedAt: DateTime.now(),
          terminatedReason: reasonCtrl.text.trim(),
          terminatedBy: currentEmail,
          previousDepartment: worker.department,
          actions: updatedActions,
          transferHistory: [
            ...worker.transferHistory,
            {
              'action_type': 'terminate',
              'from_department': worker.department,
              'to_department': null,
              'transferred_at': now,
              'transferred_by': currentEmail,
              'reason': reasonCtrl.text.trim(),
            }
          ],
        );
        await box.put(hiveKey ?? syncId, updated);
      }
    } catch (e) {
      debugPrint('❌ [WorkerList] فشل تحديث العامل محلياً عند إنهاء الخدمة: $e');
    }

    // ✅ إنهاء وحذف الجلسات الحية المرتبطة بالعامل عند إنهاء الخدمة
    await _endLiveSessionsForWorker(worker);

    // دفع إلى طابور المزامنة (Supabase)
    final payload = worker.toJson();
    payload['status'] = 'terminated';
    payload['terminated_at'] = worker.terminatedAt?.toIso8601String();
    payload['terminated_reason'] = reasonCtrl.text.trim();
    payload['terminated_by'] = currentEmail;
    payload['previous_department'] = worker.department;
    payload['transfer_history'] = worker.transferHistory;
    SyncService.instance.pushToQueue('workers', payload, operation: 'upsert');

    // تسجيل عملية الإنهاء في جدول الانتقالات
    final transferPayload = <String, dynamic>{
      'id': const Uuid().v4(),
      'worker_sync_id': syncId,
      'factory_id': factoryId,
      'from_department': worker.department,
      'to_department': null,
      'transferred_at': now,
      'transferred_by': currentEmail,
      'reason': reasonCtrl.text.trim(),
      'action_type': 'terminate',
      'created_at': now,
    };
    SyncService.instance.pushToQueue(
      'worker_department_transfers',
      transferPayload,
      operation: 'upsert',
    );

    if (!context.mounted) return;
    UIUtils.showInfoSnackBar(
      message: "✅ تم إنهاء خدمة العامل ونقله إلى قسم المنتهية خدمتهم",
      backgroundColor: Colors.red,
      icon: Icons.cancel_schedule_send,
    );
  }

  Future<void> _reinstateWorker(
      BuildContext context, Worker worker, Box<Worker> box) async {
    // جلب قائمة الأقسام المتاحة من عمال الصندوق
    final List<String> availableDepartments = [];
    if (Hive.isBoxOpen('workers')) {
      final allWorkers = Hive.box<Worker>('workers');
      for (final w in allWorkers.values) {
        if (w.department.isNotEmpty && !availableDepartments.contains(w.department)) {
          availableDepartments.add(w.department);
        }
      }
    }
    // إضافة القسم السابق للعامل إذا لم يكن في القائمة
    if (worker.previousDepartment != null &&
        worker.previousDepartment!.isNotEmpty &&
        !availableDepartments.contains(worker.previousDepartment)) {
      availableDepartments.add(worker.previousDepartment!);
    }
    // إضافة القسم الحالي للعامل
    if (worker.department.isNotEmpty &&
        !availableDepartments.contains(worker.department)) {
      availableDepartments.add(worker.department);
    }

    // أولاً: تأكيد إعادة التعيين
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('إعادة تعيين العامل'),
        content: Text(
            'هل أنت متأكد من إعادة تعيين "${worker.name}" إلى الخدمة Active؟'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('إلغاء'),
          ),
          ElevatedButton.icon(
            onPressed: () => Navigator.pop(ctx, true),
            icon: const Icon(Icons.restore, color: Colors.green),
            label: const Text('تأكيد إعادة التعيين', style: TextStyle(color: Colors.green)),
            style: ElevatedButton.styleFrom(backgroundColor: Colors.green.withValues(alpha: 0.1)),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    if (!context.mounted) return;

    // ثانياً: اختيار القسم (نفس القسم أو نقل لقسم آخر)
    String? selectedDepartment = await showDialog<String>(
      context: context,
      builder: (ctx) {
        String? dialogSelectedDept;
        return StatefulBuilder(
          builder: (ctx, setDialogState) => AlertDialog(
            title: const Text('اختر القسم لإعادة التعيين'),
            content: SizedBox(
              width: double.maxFinite,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                        'سيتم إعادة تعيين "${worker.name}" إلى:',
                        style: const TextStyle(fontWeight: FontWeight.bold)),
                    const SizedBox(height: 12),
                    ...availableDepartments.map((dept) {
                  final isPreviousDept = dept == worker.previousDepartment;
                  final isCurrentDept = dept == worker.department;
                  return RadioListTile<String>(
                    title: Text(_getDepartmentArabicName(dept)),
                    subtitle: Text(
                      isPreviousDept ? 'القسم السابق' : (isCurrentDept ? 'القسم الحالي' : ''),
                      style: const TextStyle(fontSize: 12, color: Colors.grey),
                    ),
                    value: dept,
                    groupValue: dialogSelectedDept,
                    onChanged: (val) => setDialogState(() => dialogSelectedDept = val),
                  );
                }),
                const Divider(),
                ListTile(
                  leading: const Icon(Icons.add_circle_outline, color: Colors.blue),
                  title: const Text('➕ قسم آخر غير موجود في القائمة...', style: TextStyle(color: Colors.blue)),
                  onTap: () async {
                    final result = await _showAddDepartmentDialog(ctx);
                    if (result != null && result.isNotEmpty && ctx.mounted) {
                      Navigator.pop(ctx, result);
                    }
                  },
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
              if (dialogSelectedDept != null)
                ElevatedButton(
                  onPressed: () => Navigator.pop(ctx, dialogSelectedDept),
                  child: const Text('تأكيد'),
                ),
            ],
          ),
        );
      },
    );

    if (selectedDepartment == null || selectedDepartment.isEmpty) return;

    final hiveKey = worker.key;
    final syncId = worker.syncId ?? hiveKey?.toString();
    if (syncId == null) return;

    final now = DateTime.now().toUtc().toIso8601String();
    final factoryId = await SupabaseManager.getFactoryId();
    final currentEmail = Supabase.instance.client.auth.currentUser?.email ?? 'system';
    final fromDepartment = worker.previousDepartment ?? worker.department;

    // تحديث السجل محلياً في Hive
    try {
      if (worker.isInBox) {
        worker.status = 'active';
        worker.terminatedAt = null;
        worker.terminatedReason = null;
        worker.terminatedBy = null;
        worker.department = selectedDepartment;
        final history = List<Map<String, dynamic>>.from(worker.transferHistory);
        history.add({
          'action_type': 'reinstate',
          'from_department': fromDepartment,
          'to_department': selectedDepartment,
          'transferred_at': now,
          'transferred_by': currentEmail,
          'reason': selectedDepartment == worker.department
              ? 'إعادة تعيين إلى نفس القسم'
              : 'إعادة تعيين مع نقل إلى قسم ${_getDepartmentArabicName(selectedDepartment)}',
        });
        worker.transferHistory = history;
        await worker.save();
      } else {
        final updated = worker.copyWith(
          status: 'active',
          terminatedAt: null,
          terminatedReason: null,
          terminatedBy: null,
          department: selectedDepartment,
          transferHistory: [
            ...worker.transferHistory,
            {
              'action_type': 'reinstate',
              'from_department': fromDepartment,
              'to_department': selectedDepartment,
              'transferred_at': now,
              'transferred_by': currentEmail,
              'reason': selectedDepartment == worker.department
                  ? 'إعادة تعيين إلى نفس القسم'
                  : 'إعادة تعيين مع نقل إلى قسم ${_getDepartmentArabicName(selectedDepartment)}',
            }
          ],
        );
        await box.put(hiveKey ?? syncId, updated);
      }
    } catch (e) {
      debugPrint('❌ [WorkerList] فشل تحديث العامل محلياً عند إعادة التعيين: $e');
    }

    // دفع إلى طابور المزامنة (Supabase)
    final payload = worker.toJson();
    payload['status'] = 'active';
    payload['terminated_at'] = null;
    payload['terminated_reason'] = null;
    payload['terminated_by'] = null;
    payload['department'] = selectedDepartment;
    payload['transfer_history'] = worker.transferHistory;
    SyncService.instance.pushToQueue('workers', payload, operation: 'upsert');

    // تسجيل عملية إعادة التعيين في جدول الانتقالات
    final transferPayload = <String, dynamic>{
      'id': const Uuid().v4(),
      'worker_sync_id': syncId,
      'factory_id': factoryId,
      'from_department': fromDepartment,
      'to_department': selectedDepartment,
      'transferred_at': now,
      'transferred_by': currentEmail,
      'reason': selectedDepartment == worker.department
          ? 'إعادة تعيين إلى نفس القسم'
          : 'إعادة تعيين مع نقل إلى قسم ${_getDepartmentArabicName(selectedDepartment)}',
      'action_type': 'reinstate',
      'created_at': now,
    };
    SyncService.instance.pushToQueue(
      'worker_department_transfers',
      transferPayload,
      operation: 'upsert',
    );

    if (!context.mounted) return;
    UIUtils.showInfoSnackBar(
      message: selectedDepartment == worker.department
          ? "✅ تم إعادة تعيين العامل إلى نفس القسم"
          : "✅ تم إعادة تعيين العامل ونقله إلى قسم ${_getDepartmentArabicName(selectedDepartment)}",
      backgroundColor: Colors.green,
      icon: Icons.restore,
    );
  }

  // ─── حوار إضافة قسم جديد (مستنسخ من WorkerForm) ───
  Future<String?> _showAddDepartmentDialog(BuildContext context) async {
    final controller = TextEditingController();
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.add_business, color: Colors.blue),
            SizedBox(width: 8),
            Text('إضافة قسم جديد'),
          ],
        ),
        content: TextField(
          controller: controller,
          autofocus: true,
          textDirection: TextDirection.rtl,
          decoration: const InputDecoration(
            labelText: 'اسم القسم',
            hintText: 'مثال: قسم التغليف...',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('إلغاء'),
          ),
          ElevatedButton.icon(
            icon: const Icon(Icons.check, size: 18),
            label: const Text('حفظ'),
            onPressed: () {
              final val = controller.text.trim();
              if (val.isNotEmpty) Navigator.pop(ctx, val);
            },
          ),
        ],
      ),
    );
  }

  // ─── دالة مساعدة للحصول على الاسم العربي للقسم ───
  String _getDepartmentArabicName(String dept) {
    switch (dept) {
      case 'flexo':
        return '🖨️ قسم الفلكسو';
      case 'die_cutting':
        return '✂️ قسم التكسير';
      case 'staples':
        return '📌 قسم الدبوس والتعبئة';
      case 'production_line':
        return '⚙️ خط الإنتاج';
      case 'general_mgmt':
        return '🏢 الإدارة العامة';
      case 'technical_support':
        return '🔧 الدعم الفني';
      case 'quality_control':
        return '🔬 مراقبة الجودة';
      case 'accounting':
        return '💰 الحسابات والمالية';
      case 'stores':
        return '📦 المخازن';
      case 'sales':
        return '🤝 المبيعات';
      case 'secretariat':
        return '📋 السكرتارية';
      case 'maintenance':
        return '🛠️ قسم الصيانة';
      case 'hr':
        return '👥 قسم الموارد البشرية (HR)';
      case 'silicates':
        return '🧪 السليكات';
      default:
        return dept.isNotEmpty ? '🏭 $dept' : '❓ غير محدد';
    }
  }

  Future<void> _transferWorker(
      BuildContext context, Worker worker, Box<Worker> box) async {
    final depts = <String>[];
    if (Hive.isBoxOpen('workers')) {
      final all = Hive.box<Worker>('workers');
      for (final w in all.values) {
        if (w.department.isNotEmpty && !depts.contains(w.department)) {
          depts.add(w.department);
        }
      }
    }
    depts.sort();
    depts.remove(worker.department);

    if (depts.isEmpty) {
      UIUtils.showInfoSnackBar(
        message: "لا توجد أقسام أخرى للنقل إليها",
        backgroundColor: Colors.orange,
        icon: Icons.info,
      );
      return;
    }

    String? selectedDept;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setState) => AlertDialog(
          title: const Text('نقل العامل إلى قسم آخر'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('النقل من: ${_getDeptLabel(worker.department)}'),
              const SizedBox(height: 12),
              const Text('اختر القسم الجديد:'),
              const SizedBox(height: 8),
              ...depts.map((d) => RadioListTile<String>(
                title: Text(_getDeptLabel(d)),
                value: d,
                groupValue: selectedDept,
                onChanged: (val) => setState(() => selectedDept = val),
              )),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('إلغاء'),
            ),
            ElevatedButton.icon(
              onPressed: selectedDept != null ? () => Navigator.pop(ctx, true) : null,
              icon: const Icon(Icons.swap_horiz, color: Colors.blue),
              label: const Text('تأكيد النقل', style: TextStyle(color: Colors.blue)),
              style: ElevatedButton.styleFrom(backgroundColor: Colors.blue.withValues(alpha: 0.1)),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true || selectedDept == null) return;

    final hiveKey = worker.key;
    final syncId = worker.syncId ?? hiveKey?.toString();
    if (syncId == null) return;

    final now = DateTime.now().toUtc().toIso8601String();
    final factoryId = await SupabaseManager.getFactoryId();
    final currentEmail = Supabase.instance.client.auth.currentUser?.email ?? 'system';
    final fromDept = worker.department;

    // تحديث السجل محلياً في Hive
    try {
      if (worker.isInBox) {
        worker.previousDepartment = fromDept;
        worker.department = selectedDept!;
        final history = List<Map<String, dynamic>>.from(worker.transferHistory);
        history.add({
          'action_type': 'transfer',
          'from_department': fromDept,
          'to_department': selectedDept,
          'transferred_at': now,
          'transferred_by': currentEmail,
          'reason': 'نقل بين الأقسام',
        });
        worker.transferHistory = history;
        await worker.save();
      } else {
        final updated = worker.copyWith(
          previousDepartment: fromDept,
          department: selectedDept,
          transferHistory: [
            ...worker.transferHistory,
            {
              'action_type': 'transfer',
              'from_department': fromDept,
              'to_department': selectedDept,
              'transferred_at': now,
              'transferred_by': currentEmail,
              'reason': 'نقل بين الأقسام',
            }
          ],
        );
        await box.put(hiveKey ?? syncId, updated);
      }
    } catch (e) {
      debugPrint('❌ [WorkerList] فشل تحديث العامل محلياً عند النقل: $e');
    }

    // دفع إلى طابور المزامنة (Supabase)
    final payload = worker.toJson();
    payload['department'] = selectedDept;
    payload['previous_department'] = fromDept;
    payload['transfer_history'] = worker.transferHistory;
    SyncService.instance.pushToQueue('workers', payload, operation: 'upsert');

    // تسجيل عملية النقل في جدول الانتقالات
    final transferPayload = <String, dynamic>{
      'id': const Uuid().v4(),
      'worker_sync_id': syncId,
      'factory_id': factoryId,
      'from_department': fromDept,
      'to_department': selectedDept,
      'transferred_at': now,
      'transferred_by': currentEmail,
      'reason': 'نقل بين الأقسام',
      'action_type': 'transfer',
      'created_at': now,
    };
    SyncService.instance.pushToQueue(
      'worker_department_transfers',
      transferPayload,
      operation: 'upsert',
    );

    if (!context.mounted) return;
    UIUtils.showInfoSnackBar(
      message: "✅ تم نقل العامل إلى ${_getDeptLabel(selectedDept!)}",
      backgroundColor: Colors.blue,
      icon: Icons.swap_horiz,
    );
  }

  String _getDeptLabel(String code) {
    switch (code) {
      case 'flexo': return 'قسم الفلكسو';
      case 'production_line': return 'خط الإنتاج';
      case 'die_cutting': return 'قسم التكسير';
      case 'staples': return 'قسم الدبوس والتعبئة';
      case 'general_mgmt': return 'الإدارة العامة';
      case 'technical_support': return 'الدعم الفني';
      case 'quality_control': return 'مراقبة الجودة';
      case 'accounting': return 'الحسابات والمالية';
      case 'stores': return 'المخازن';
      case 'sales': return 'المبيعات';
      case 'secretariat': return 'السكرتارية';
      case 'maintenance': return 'قسم الصيانة';
      case 'hr': return 'قسم الموارد البشرية (HR)';
      default: return code;
    }
  }

  /// دالة تحديد وزن كل وظيفة لأغراض الترتيب التصاعدي
  /// المجموعة 1 → الإدارة العليا ورؤساء الأقسام (تظهر أولاً)
  /// المجموعة 2 → الوظائف الإشرافية والتنفيذية الأولى
  /// المجموعة 3 → الفنيون والتجهيزات والمراقبة
  /// المجموعة 4 → المساعدون والدعم اللوجستي والمبيعات
  /// المجموعة 5 → العمال والحركة والأمن (تظهر أخيراً)
  int _getJobWeight(String? job) {
    switch (job?.trim()) {
      // ─── المجموعة 1: الإدارة العليا ورؤساء الأقسام ───────
      case 'مدير الإنتاج':
      case 'مدير حسابات':
      case 'مدير مخازن':
      case 'مدير الجودة':
      case 'رئيس القسم':
      case 'رئيس قسم':
        return 1;
      // ─── المجموعة 2: الوظائف الإشرافية والتنفيذية الأولى ───
      case 'مشرف عام الإنتاج':
      case 'مشرف':
      case 'مشرف القسم':
      case 'سكرتارية تنفيذية':
      case 'مدير مبيعات':
      case 'مدير HR / شؤون عاملين':
        return 2;
      // ─── المجموعة 3: الفنيون والتجهيزات والمراقبة ───────
      case 'فني مونتاج أكلاشيهات':
      case 'فني فورم وتكسير':
      case 'فني عينات / تصميم':
      case 'محاسب عملاء':
      case 'محاسب موردين':
      case 'أمين مخزن رولات':
      case 'أمين مخزن إنتاج تام':
      case 'أمين مخزن خامات مساعدة':
      case 'مراقب جودة (صالة الإنتاج)':
      case 'فني مختبر / معمل':
      case 'مسؤول إصدار أوامر التشغيل':
      case 'فني':
        return 3;
      // ─── المجموعة 4: المساعدون والدعم اللوجستي والمبيعات ─
      case 'مساعد':
      case 'خزينة / كاشير':
      case 'مسؤول مبيعات / مندوب':
      case 'موظف إداري':
      case 'مدخل بيانات إداري':
        return 4;
      // ─── المجموعة 5: العمال والحركة والأمن ───────────────
      case 'عامل':
      case 'سائق كلارك':
      case 'عامل إنتاج':
      case 'فرد أمن':
        return 5;
      default:
        return 6; // أي وظائف أخرى غير معرّفة تظهر في النهاية
    }
  }

  /// إنهاء وحذف الجلسات الحية المرتبطة بالعامل عند إنهاء الخدمة
  Future<void> _endLiveSessionsForWorker(Worker worker) async {
    if (!Hive.isBoxOpen('flexo_live_sessions')) return;
    final liveBox = Hive.box<LiveSession>('flexo_live_sessions');
    final toDelete = liveBox.values.where((session) {
      final byId =
          session.technicianId != null && session.technicianId == worker.id;
      final byName = session.technicianName.trim().isNotEmpty &&
          session.technicianName.trim() == worker.name.trim();
      return byId || byName;
    }).toList();
    for (final session in toDelete) {
      // ✅ حذف محلي فوري من Hive
      await session.delete();
      // ✅ إرسال طلب حذف للسحابة عبر طابور المزامنة لمنع العودة بعد Restart / Realtime
      SyncService.instance.pushToQueue(
        'live_sessions',
        {'sync_id': session.id, 'id': session.id},
        operation: 'delete',
      );
      debugPrint(
          '🗑️ [WorkerList] تم جدولة حذف الجلسة الحية [id=${session.id}, machine=${session.machineName}] للعامل ${worker.name}');
    }
  }

  /// تعديل تاريخ إنهاء الخدمة (terminatedAt) لعامل منتهية خدمته عبر منتقي تاريخ،
  /// مع الحفظ محلياً في Hive وتحديث سجل النقل/الإنهاء والمزامنة مع Supabase.
  Future<void> _editTerminatedAt(
      BuildContext context, Worker worker, Box<Worker> box) async {
    final current = worker.terminatedAt ?? DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: current,
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
      locale: const Locale('ar'),
    );
    if (picked == null) return;

    final nowUtc = DateTime.now().toUtc();
    final currentEmail =
        Supabase.instance.client.auth.currentUser?.email ?? 'system';

    // تحديث السجل محلياً في Hive
    try {
      worker.terminatedAt = picked;
      worker.terminatedBy = currentEmail;
      final history = List<Map<String, dynamic>>.from(worker.transferHistory);
      history.add({
        'action_type': 'edit_terminated_at',
        'from_department': worker.department,
        'to_department': worker.department,
        'transferred_at': nowUtc.toIso8601String(),
        'transferred_by': currentEmail,
        'reason':
            'تعديل تاريخ إنهاء الخدمة إلى ${picked.day}/${picked.month}/${picked.year}',
      });
      worker.transferHistory = history;
      await worker.save();
    } catch (e) {
      debugPrint('❌ [WorkerList] فشل تحديث تاريخ الإنهاء: $e');
      if (context.mounted) {
        UIUtils.showInfoSnackBar(
          message: "❌ فشل تحديث تاريخ إنهاء الخدمة",
          backgroundColor: Colors.red,
          icon: Icons.error,
        );
      }
      return;
    }

    // دفع التحديث إلى طابور المزامنة (Supabase public.workers.terminated_at)
    SyncService.instance.pushToQueue(
      'workers',
      worker.toJson(),
      operation: 'upsert',
    );

    if (context.mounted) {
      UIUtils.showInfoSnackBar(
        message: "✅ تم تحديث تاريخ إنهاء الخدمة",
        backgroundColor: Colors.green,
        icon: Icons.check_circle,
      );
    }
  }
}
