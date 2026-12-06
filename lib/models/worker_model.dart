import 'dart:math';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:flutter/material.dart';
import 'package:smart_sheet/models/day_schedule.dart';
import 'worker_action_model.dart';

part 'worker_model.g.dart';

@HiveType(typeId: 1)
class Worker extends HiveObject {
  @HiveField(0)
  late String name;

  @HiveField(1)
  late String phone;

  @HiveField(2)
  late String job;

  @HiveField(26)
  late String? secondaryPhone;

  @HiveField(27)
  late String? whatsappPhone;

  @HiveField(3)
  // ignore: experimental_member_use
  HiveList<WorkerAction>? _actions;

  // ignore: experimental_member_use
  HiveList<WorkerAction> get actions {
    if (_actions == null) {
      if (Hive.isBoxOpen('worker_actions')) {
        final box = Hive.box<WorkerAction>('worker_actions');
        // ignore: experimental_member_use
        _actions = HiveList(box);
      } else {
        debugPrint(
            '❌ Error: worker_actions box is closed. Returning temporary empty HiveList container.');
      }
    }
    return _actions ??
        (throw StateError(
            'worker_actions box must be open to access actions.'));
  }

  // ignore: experimental_member_use
  set actions(HiveList<WorkerAction> value) => _actions = value;

  @HiveField(4, defaultValue: false)
  late bool hasMedicalInsurance;

  @HiveField(5)
  late String? factoryId;

  @HiveField(6)
  late String? id; // Unique ID for Supabase sync

  @HiveField(7, defaultValue: 'flexo')
  late String
      department; // flexo, production_line, die_cutting, staples, stores, silicates

  @HiveField(8, defaultValue: false)
  late bool canAdd;

  @HiveField(9, defaultValue: false)
  late bool canEdit;

  @HiveField(10, defaultValue: false)
  late bool canDelete;

  @HiveField(11)
  late String? email;

  @HiveField(12, defaultValue: false)
  late bool canManageClientsAdd;

  @HiveField(13, defaultValue: false)
  late bool canManageClientsEdit;

  @HiveField(14, defaultValue: false)
  late bool canManageClientsDelete;

  /// معرّف جهاز العامل المرتبط (null = لا يوجد جهاز مرتبط)
  @HiveField(15)
  String? deviceId;

  /// هل الجهاز مرتبط حالياً بهذا العامل؟
  @HiveField(16, defaultValue: false)
  late bool isDeviceLinked;

  /// صلاحية إضافة عامل جديد في شؤون العاملين
  @HiveField(17, defaultValue: false)
  late bool canAddWorker;

  /// صلاحية تعديل بيانات عامل في شؤون العاملين
  @HiveField(18, defaultValue: false)
  late bool canEditWorker;

  /// صلاحية حذف عامل في شؤون العاملين
  @HiveField(19, defaultValue: false)
  late bool canDeleteWorker;

  /// صلاحية قراءة الأرشيف (عامة لجميع الأقسام)
  @HiveField(20, defaultValue: false)
  late bool canReadArchive;

  /// صلاحية إضافة للأرشيف (محدودة بالقسم)
  @HiveField(21, defaultValue: false)
  late bool canAddArchive;

  /// صلاحية استعادة الأرشيف (محدودة بالقسم)
  @HiveField(22, defaultValue: false)
  late bool canRestoreArchive;

  /// صلاحية حذف من الأرشيف (محدودة بالقسم)
  @HiveField(23, defaultValue: false)
  late bool canDeleteArchive;

  /// صلاحية إضافة حركة عامل
  @HiveField(24, defaultValue: false)
  late bool? canAddWorkerAction;

  /// صلاحية إصدار أوامر التشغيل
  @HiveField(25, defaultValue: false)
  late bool canIssueJobOrders;

  /// حالة العامل: 'active' أو 'terminated'
  @HiveField(28, defaultValue: 'active')
  late String status;

  /// تاريخ ووقت إنهاء الخدمة (null إذا لم ينتهَ)
  @HiveField(29)
  DateTime? terminatedAt;

  /// سبب إنهاء الخدمة
  @HiveField(30)
  late String? terminatedReason;

  /// الموظف الذي نفذ إنهاء الخدمة (بريد إلكتروني أو معرف)
  @HiveField(31)
  late String? terminatedBy;

  /// القسم السابق قبل آخر عملية نقل أو إنهاء
  @HiveField(32)
  late String? previousDepartment;

  /// سجل انتقالات الأقسام والإنهاء وإعادة التعيين (قائمة من الخرائط)
  @HiveField(33)
  late List<Map<String, dynamic>> transferHistory;

  /// Alias for [id] — kept for backward compatibility with SyncService
  String? get syncId => id;

  /// هل العامل منتهية خدمته؟
  bool get isTerminated => status == 'terminated';

  /// هل العامل نشط في الخدمة؟
  bool get isActive => status == 'active';

  Worker({
    this.id,
    required this.name,
    required this.phone,
    required this.job,
    this.secondaryPhone,
    this.whatsappPhone,
    List<WorkerAction>? actions,
    this.hasMedicalInsurance = false,
    this.factoryId,
    this.department = 'flexo',
    this.canAdd = false,
    this.canEdit = false,
    this.canDelete = false,
    this.email,
    this.canManageClientsAdd = false,
    this.canManageClientsEdit = false,
    this.canManageClientsDelete = false,
    this.deviceId,
    this.isDeviceLinked = false,
    this.canAddWorker = false,
    this.canEditWorker = false,
    this.canDeleteWorker = false,
    this.canReadArchive = false,
    this.canAddArchive = false,
    this.canRestoreArchive = false,
    this.canDeleteArchive = false,
    this.canAddWorkerAction = false,
    this.canIssueJobOrders = false,
    this.status = 'active',
    this.terminatedAt,
    this.terminatedReason,
    this.terminatedBy,
    this.previousDepartment,
    this.transferHistory = const [],
  }) {
    // Generate valid UUID v4 if not provided or invalid (fixes 22P02 error in Supabase)
    if (id == null || !id!.contains('-')) {
      id = _generateV4Uuid();
    }
    _initializeActions(actions);
  }

  static String _generateV4Uuid() {
    final Random random = Random();
    final List<int> values = List<int>.generate(16, (i) => random.nextInt(256));
    values[6] = (values[6] & 0x0f) | 0x40; // version 4
    values[8] = (values[8] & 0x3f) | 0x80; // variant 10
    final StringBuffer buffer = StringBuffer();
    for (int i = 0; i < 16; i++) {
      if (i == 4 || i == 6 || i == 8 || i == 10) buffer.write('-');
      buffer.write(values[i].toRadixString(16).padLeft(2, '0'));
    }
    return buffer.toString();
  }

  void _initializeActions(List<WorkerAction>? actionsList) {
    try {
      if (Hive.isBoxOpen('worker_actions')) {
        final box = Hive.box<WorkerAction>('worker_actions');
        // ignore: experimental_member_use
        _actions = HiveList(box, objects: actionsList ?? []);
      } else {
        debugPrint(
            "⚠️ Warning: worker_actions box is not open during Worker initialization.");
      }
    } catch (e) {
      debugPrint("⚠️ Error initializing actions: $e");
    }
  }

  void reconnectActionsBox() {
    try {
      if (Hive.isBoxOpen('worker_actions')) {
        final box = Hive.box<WorkerAction>('worker_actions');
        // ignore: experimental_member_use
        final currentObjects = _actions?.toList() ?? [];
        // ignore: experimental_member_use
        _actions = HiveList(box, objects: currentObjects);
      }
    } catch (e) {
      debugPrint("⚠️ Error reconnecting actions box: $e");
    }
  }

  /// Returns the currently active live-session action (leave/absence/permission/etc
  /// with no returnDate), or null if the worker is present.
  WorkerAction? get activeAction {
    try {
      return actions.cast<WorkerAction?>().firstWhere(
            (a) => a != null && a.isActive,
            orElse: () => null,
          );
    } catch (_) {
      return null;
    }
  }

  /// Returns true if the worker is currently out (on leave, absence, etc.).
  bool get isOut => activeAction != null;

  /// Closes all active hourly actions (permissions, health insurance) that have passed their shift end time.
  static Future<void> autoCloseHourlyActionsGlobal() async {
    if (!Hive.isBoxOpen('workers') ||
        !Hive.isBoxOpen('factory_schedule') ||
        !Hive.isBoxOpen('settings')) {
      return;
    }

    final workersBox = Hive.box<Worker>('workers');
    final scheduleBox = Hive.box<DaySchedule>('factory_schedule');
    final settingsBox = Hive.box('settings');

    final String defaultShiftEndStr =
        settingsBox.get('shift_end', defaultValue: '17:00');
    final parts = defaultShiftEndStr.split(':');
    final defaultShiftEndHour = int.tryParse(parts[0]) ?? 17;
    final defaultShiftEndMinute =
        parts.length > 1 ? (int.tryParse(parts[1]) ?? 0) : 0;
    final TimeOfDay defaultShiftEnd =
        TimeOfDay(hour: defaultShiftEndHour, minute: defaultShiftEndMinute);

    final now = DateTime.now();

    for (final worker in workersBox.values) {
      final activeAction = worker.activeAction;
      if (activeAction != null &&
          activeAction.isTimeBased &&
          activeAction.returnDate == null) {
        // Find shift end for the action's date
        final dayName = _weekdayName(activeAction.date.weekday);
        final schedule = scheduleBox.get(dayName);

        TimeOfDay shiftEnd = defaultShiftEnd;
        if (schedule != null) {
          shiftEnd = _parseTime(schedule.shiftEnd);
        }

        final shiftEndDateTime = DateTime(
          activeAction.date.year,
          activeAction.date.month,
          activeAction.date.day,
          shiftEnd.hour,
          shiftEnd.minute,
        );

        if (now.isAfter(shiftEndDateTime)) {
          debugPrint(
              '🔄 Auto-closing action for ${worker.name} (action type: ${activeAction.type})');
          activeAction.returnDate = activeAction.date;
          activeAction.endTimeHour = shiftEnd.hour;
          activeAction.endTimeMinute = shiftEnd.minute;

          if (activeAction.isInBox) {
            await activeAction.save();
          }
          await worker.save();
        }
      }
    }
  }

  static String _weekdayName(int weekday) {
    const map = {
      1: 'Monday',
      2: 'Tuesday',
      3: 'Wednesday',
      4: 'Thursday',
      5: 'Friday',
      6: 'Saturday',
      7: 'Sunday',
    };
    return map[weekday] ?? 'Monday';
  }

  static TimeOfDay _parseTime(String timeString) {
    try {
      final parts = timeString.split(' ');
      final timeParts = parts[0].split(':');
      int hour = int.parse(timeParts[0]);
      int minute = int.parse(timeParts[1]);

      if (parts.length > 1) {
        final period = parts[1].toUpperCase();
        if (period == 'PM' && hour != 12) {
          hour += 12;
        } else if (period == 'AM' && hour == 12) {
          hour = 0;
        }
      }
      return TimeOfDay(hour: hour, minute: minute);
    } catch (e) {
      return const TimeOfDay(hour: 17, minute: 0);
    }
  }

  Map<String, dynamic> toJson() {
    List<Map<String, dynamic>> actionsJson = [];
    try {
      // Use the private field to avoid getter throw if box is closed
      if (_actions != null) {
        actionsJson = _actions!.map((action) => action.toJson()).toList();
      }
    } catch (e) {
      debugPrint("⚠️ Error serializing actions in toJson: $e");
    }

    return {
      'id': id,
      'sync_id': id, // Alias for compatibility with some schemas
      'name': name,
      'phone': phone,
      'secondary_phone': secondaryPhone,
      'whatsapp_phone': whatsappPhone,
      'job': job,
      'has_medical_insurance': hasMedicalInsurance,
      'factory_id': factoryId,
      'actions': actionsJson,
      'department': department,
      'can_add': canAdd,
      'can_edit': canEdit,
      'can_delete': canDelete,
      'email': email,
      'can_manage_clients_add': canManageClientsAdd,
      'can_manage_clients_edit': canManageClientsEdit,
      'can_manage_clients_delete': canManageClientsDelete,
      'device_id': deviceId,
      'is_device_linked': isDeviceLinked,
      'can_add_worker': canAddWorker,
      'can_edit_worker': canEditWorker,
      'can_delete_worker': canDeleteWorker,
      'can_read_archive': canReadArchive,
      'can_add_archive': canAddArchive,
      'can_restore_archive': canRestoreArchive,
      'can_delete_archive': canDeleteArchive,
      'can_add_worker_action': canAddWorkerAction,
      'can_issue_job_orders': canIssueJobOrders,
      'status': status,
      'terminated_at': terminatedAt?.toIso8601String(),
      'terminated_reason': terminatedReason,
      'terminated_by': terminatedBy,
      'previous_department': previousDepartment,
      'transfer_history': transferHistory,
    };
  }

  factory Worker.fromJson(Map<String, dynamic> map) {
    List<dynamic> actionsList = map['actions'] ?? [];
    List<WorkerAction> actions =
        actionsList.map((a) => WorkerAction.fromJson(a)).toList();

    return Worker(
      id: (map['sync_id'] ?? map['id'])?.toString(),
      name: map['name'] ?? '',
      phone: map['phone'] ?? '',
      secondaryPhone: map['secondary_phone']?.toString(),
      whatsappPhone: map['whatsapp_phone']?.toString(),
      job: map['job'] ?? '',
      actions: actions,
      hasMedicalInsurance: map['has_medical_insurance'] ?? false,
      factoryId: map['factory_id'],
      department: map['department'] ?? 'flexo',
      canAdd: map['can_add'] ?? map['canAdd'] ?? false,
      canEdit: map['can_edit'] ?? map['canEdit'] ?? false,
      canDelete: map['can_delete'] ?? map['canDelete'] ?? false,
      email: map['email']?.toString(),
      canManageClientsAdd:
          map['can_manage_clients_add'] ?? map['canManageClientsAdd'] ?? false,
      canManageClientsEdit: map['can_manage_clients_edit'] ??
          map['canManageClientsEdit'] ??
          false,
      canManageClientsDelete: map['can_manage_clients_delete'] ??
          map['canManageClientsDelete'] ??
          false,
      deviceId: map['device_id']?.toString(),
      isDeviceLinked: map['is_device_linked'] ?? false,
      canAddWorker: map['can_add_worker'] ?? map['canAddWorker'] ?? false,
      canEditWorker: map['can_edit_worker'] ?? map['canEditWorker'] ?? false,
      canDeleteWorker:
          map['can_delete_worker'] ?? map['canDeleteWorker'] ?? false,
      canReadArchive: map['can_read_archive'] ?? map['canReadArchive'] ?? false,
      canAddArchive: map['can_add_archive'] ?? map['canAddArchive'] ?? false,
      canRestoreArchive:
          map['can_restore_archive'] ?? map['canRestoreArchive'] ?? false,
      canDeleteArchive:
          map['can_delete_archive'] ?? map['canDeleteArchive'] ?? false,
      canAddWorkerAction:
          map['can_add_worker_action'] ?? map['canAddWorkerAction'] ?? false,
      canIssueJobOrders:
          map['can_issue_job_orders'] ?? map['canIssueJobOrders'] ?? false,
      status: map['status'] ?? 'active',
      terminatedAt: map['terminated_at'] != null
          ? DateTime.tryParse(map['terminated_at'])
          : null,
      terminatedReason: map['terminated_reason']?.toString(),
      terminatedBy: map['terminated_by']?.toString(),
      previousDepartment: map['previous_department']?.toString(),
      transferHistory: (map['transfer_history'] as List?)
          ?.map((e) => Map<String, dynamic>.from(e as Map))
          .toList() ?? [],
    );
  }

  Map<String, dynamic> toMap() => toJson();

  factory Worker.fromMap(Map<String, dynamic> map) => Worker.fromJson(map);

  Worker copyWith({
    String? id,
    String? name,
    String? phone,
    String? secondaryPhone,
    String? whatsappPhone,
    String? job,
    List<WorkerAction>? actions,
    bool? hasMedicalInsurance,
    String? factoryId,
    String? department,
    bool? canAdd,
    bool? canEdit,
    bool? canDelete,
    String? email,
    bool? canManageClientsAdd,
    bool? canManageClientsEdit,
    bool? canManageClientsDelete,
    String? deviceId,
    bool? isDeviceLinked,
    bool? canAddWorker,
    bool? canEditWorker,
    bool? canDeleteWorker,
    bool? canReadArchive,
    bool? canAddArchive,
    bool? canRestoreArchive,
    bool? canDeleteArchive,
    bool? canAddWorkerAction,
    bool? canIssueJobOrders,
    String? status,
    DateTime? terminatedAt,
    String? terminatedReason,
    String? terminatedBy,
    String? previousDepartment,
    List<Map<String, dynamic>>? transferHistory,
  }) {
    return Worker(
      id: id ?? this.id,
      name: name ?? this.name,
      phone: phone ?? this.phone,
      secondaryPhone: secondaryPhone ?? this.secondaryPhone,
      whatsappPhone: whatsappPhone ?? this.whatsappPhone,
      job: job ?? this.job,
      actions: actions ?? this.actions.toList(),
      hasMedicalInsurance: hasMedicalInsurance ?? this.hasMedicalInsurance,
      factoryId: factoryId ?? this.factoryId,
      department: department ?? this.department,
      canAdd: canAdd ?? this.canAdd,
      canEdit: canEdit ?? this.canEdit,
      canDelete: canDelete ?? this.canDelete,
      email: email ?? this.email,
      canManageClientsAdd: canManageClientsAdd ?? this.canManageClientsAdd,
      canManageClientsEdit: canManageClientsEdit ?? this.canManageClientsEdit,
      canManageClientsDelete:
          canManageClientsDelete ?? this.canManageClientsDelete,
      deviceId: deviceId ?? this.deviceId,
      isDeviceLinked: isDeviceLinked ?? this.isDeviceLinked,
      canAddWorker: canAddWorker ?? this.canAddWorker,
      canEditWorker: canEditWorker ?? this.canEditWorker,
      canDeleteWorker: canDeleteWorker ?? this.canDeleteWorker,
      canReadArchive: canReadArchive ?? this.canReadArchive,
      canAddArchive: canAddArchive ?? this.canAddArchive,
      canRestoreArchive: canRestoreArchive ?? this.canRestoreArchive,
      canDeleteArchive: canDeleteArchive ?? this.canDeleteArchive,
      canAddWorkerAction: canAddWorkerAction ?? this.canAddWorkerAction,
      canIssueJobOrders: canIssueJobOrders ?? this.canIssueJobOrders,
      status: status ?? this.status,
      terminatedAt: terminatedAt ?? this.terminatedAt,
      terminatedReason: terminatedReason ?? this.terminatedReason,
      terminatedBy: terminatedBy ?? this.terminatedBy,
      previousDepartment: previousDepartment ?? this.previousDepartment,
      transferHistory: transferHistory ?? this.transferHistory,
    );
  }
}
