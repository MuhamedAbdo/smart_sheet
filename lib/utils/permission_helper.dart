// lib/utils/permission_helper.dart
//
// Helper مشترك لفحص صلاحيات المستخدم الحالي (canAdd / canEdit / canDelete)
// يعتمد على: Supabase auth لمعرفة الـ email، و Hive box<Worker> لجلب السجل المقابل.
//
// الاستخدام:
//   bool canAdd = PermissionHelper.canAdd;    // true أو false

import 'package:hive_flutter/hive_flutter.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:smart_sheet/models/worker_model.dart';

const String _superAdminEmail = 'mohamedabdo9999933@gmail.com';

class PermissionHelper {
  /// البريد الإلكتروني للسوبر أدمن — يملك كل الصلاحيات دائماً
  static const String superAdminEmail = _superAdminEmail;

  /// حالة الإيقاف المؤقت (تُعين من AuthService)
  static bool isSuspended = false;

  /// البريد الإلكتروني للمستخدم المسجل حالياً (null إذا لم يسجل دخول)
  static String? get currentEmail =>
      Supabase.instance.client.auth.currentUser?.email;

  /// البريد الفعّال لقراءة صلاحيات العامل:
  /// 1) بريد حساب Supabase إن وُجد (المسار الطبيعي).
  /// 2) البريد الوهمي للجهاز المرتبط (linked_worker_email) المحفوظ محلياً
  ///    عند ربط جهاز عامل غير مسجل دخول بعد اعتماد طلب انضمامه.
  static String? get _permissionEmail {
    final authEmail = currentEmail;
    if (authEmail != null && authEmail.trim().isNotEmpty) {
      return authEmail;
    }
    if (Hive.isBoxOpen('settings')) {
      final deviceEmail =
          Hive.box('settings').get('linked_worker_email')?.toString();
      if (deviceEmail != null && deviceEmail.trim().isNotEmpty) {
        return deviceEmail;
      }
    }
    return null;
  }

  /// هل المستخدم الحالي هو السوبر أدمن أو مدير المصنع؟ (يُعامل مدير المصنع كسوبر أدمن داخل نطاق المصنع)
  static bool get isSuperAdmin =>
      (currentEmail?.toLowerCase().trim() ==
          _superAdminEmail.toLowerCase().trim()) ||
      isFactoryAdmin;

  /// هل هذا الجهاز مرتبط كـ "جهاز عامل" (عبر طلب انضمام معتمد) وليس
  /// جهاز مدير/مساعد؟ يُستخدم لإخفاء زر "تسجيل الدخول" عن هواتف العمال —
  /// فزر الدخول مخصص فقط للجهاز الذي سيمثل مدير المصنع.
  static bool get isWorkerDevice {
    if (!Hive.isBoxOpen('settings')) return false;
    final v = Hive.box('settings').get('linked_worker_email')?.toString();
    return v != null && v.trim().isNotEmpty;
  }

  /// هل المستخدم الحالي هو مدير للمصنع (Factory Admin)؟
  static bool get isFactoryAdmin {
    if (!Hive.isBoxOpen('settings')) return false;
    final role =
        Hive.box('settings').get('user_role')?.toString().trim().toLowerCase();
    return role == 'admin' || role == 'owner';
  }

  /// جلب سجل Worker المقابل للمستخدم الحالي من Hive (null إذا لم يوجد)
  static Worker? get currentWorker {
    final email = _permissionEmail;
    if (email == null || email.isEmpty) return null;
    if (!Hive.isBoxOpen('workers')) return null;
    final box = Hive.box<Worker>('workers');
    try {
      return box.values.firstWhere(
        (w) => w.email?.trim().toLowerCase() == email.trim().toLowerCase(),
      );
    } catch (_) {
      return null;
    }
  }

  /// صلاحية الإضافة — true للسوبر أدمن أو مدير المصنع أو للعامل الذي canAdd == true
  static bool get canAdd {
    if (isSuspended) return false;
    if (isSuperAdmin || isFactoryAdmin) return true;
    return currentWorker?.canAdd == true;
  }

  /// صلاحية التعديل — true للسوبر أدمن أو مدير المصنع أو للعامل الذي canEdit == true
  static bool get canEdit {
    if (isSuspended) return false;
    if (isSuperAdmin || isFactoryAdmin) return true;
    return currentWorker?.canEdit == true;
  }

  /// صلاحية الحذف — true للسوبر أدمن أو مدير المصنع أو للعامل الذي canDelete == true
  static bool get canDelete {
    if (isSuspended) return false;
    if (isSuperAdmin || isFactoryAdmin) return true;
    return currentWorker?.canDelete == true;
  }

  /// صلاحيات إدارة العملاء والأصناف
  static bool get canManageClientsAdd {
    if (isSuspended) return false;
    if (isSuperAdmin || isFactoryAdmin) return true;
    return currentWorker?.canManageClientsAdd == true;
  }

  static bool get canManageClientsEdit {
    if (isSuspended) return false;
    if (isSuperAdmin || isFactoryAdmin) return true;
    return currentWorker?.canManageClientsEdit == true;
  }

  static bool get canManageClientsDelete {
    if (isSuspended) return false;
    if (isSuperAdmin || isFactoryAdmin) return true;
    return currentWorker?.canManageClientsDelete == true;
  }

  /// صلاحية إضافة حركة عامل
  static bool get canAddWorkerAction {
    if (isSuspended) return false;
    if (isSuperAdmin || isFactoryAdmin) return true;
    return currentWorker?.canAddWorkerAction == true;
  }

  /// صلاحية إصدار أوامر التشغيل
  static bool get canIssueJobOrders {
    if (isSuspended) return false;
    if (isSuperAdmin || isFactoryAdmin) return true;
    return currentWorker?.canIssueJobOrders == true;
  }

  /// صلاحية الاعتماد (تحويل الحالة إلى approved)
  static bool get canApproveReports {
    if (isSuspended) return false;
    if (isSuperAdmin || isFactoryAdmin) return true;
    return currentWorker?.canEdit == true && currentWorker?.canDelete == true;
  }
}
