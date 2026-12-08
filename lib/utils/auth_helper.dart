// lib/utils/auth_helper.dart
//
// نظام التحقق المركزي من الصلاحيات (Enterprise Department-Scoped RBAC)
// يعتمد على: الصلاحية الأساسية + القسم + الوظيفة
//
// الاستخدام:
//   bool ok = AuthHelper.canManageProduction(currentUser, 'flexo', 'canAdd');
//   bool ok = AuthHelper.canManageWorkers(currentUser, 'flexo', 'canEditWorker');

import 'package:hive_flutter/hive_flutter.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:smart_sheet/models/worker_model.dart';
import 'package:smart_sheet/utils/permission_helper.dart';

/// الأقسام التي لها صلاحيات إنتاجية (تشغيل + تقارير)
/// أي قسم خارج هذه القائمة يُعامَل على أنه "قسم غير معني بالإنتاج"
// Removed _productionRelatedDepartments

class AuthHelper {
  // ─────────────────────────────────────────────────────────────────────────
  //  جلب العامل الحالي تلقائياً من Hive (نفس آلية PermissionHelper)
  // ─────────────────────────────────────────────────────────────────────────

  /// البريد الإلكتروني للمستخدم المسجل حالياً
  static String? get _currentEmail =>
      Supabase.instance.client.auth.currentUser?.email;

  /// البريد الإلكتروني للسوبر أدمن — يملك كل الصلاحيات دائماً
  static const String _superAdminEmail = 'mohamedabdo9999933@gmail.com';

  /// هل المستخدم الحالي هو السوبر أدمن أو مدير المصنع؟
  static bool get isSuperAdmin =>
      (_currentEmail?.toLowerCase().trim() ==
          _superAdminEmail.toLowerCase().trim()) ||
      PermissionHelper.isFactoryAdmin;

  /// هل المستخدم الحالي أدمن / مدير مصنع (FactoryAdmin) — يملك صلاحية الإدارة الكاملة.
  static bool get isAdminOrFactoryAdmin =>
      isSuperAdmin || PermissionHelper.isFactoryAdmin;

  /// قسم المستخدم الحالي من سجل Worker (كود القسم مثل 'hr', 'flexo' ...)
  static String? get currentUserDepartment => currentWorker?.department;

  /// سجل Worker المقابل للمستخدم الحالي (null إذا لم يُسجّل دخول أو لم يُعثر عليه)
  static Worker? get currentWorker {
    final email = _currentEmail;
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

  // ─────────────────────────────────────────────────────────────────────────
  //  دوال مريحة للاستخدام المباشر من الـ UI (تجلب currentUser تلقائياً)
  // ─────────────────────────────────────────────────────────────────────────

  /// فحص صلاحية الإنتاج للمستخدم الحالي على قسم معين.
  /// السوبر أدمن يملك الصلاحية دائماً.
  /// إذا لم يُعثر على سجل العامل → false.
  static bool currentUserCanManageProduction(
    String targetDepartment,
    String action,
  ) {
    if (PermissionHelper.isSuspended) return false;
    if (isSuperAdmin || PermissionHelper.isFactoryAdmin) return true;
    final user = currentWorker;
    if (user == null) return false;
    return canManageProduction(user, targetDepartment, action);
  }

  /// فحص صلاحية إدارة العمال للمستخدم الحالي على قسم مستهدف.
  /// السوبر أدمن يملك الصلاحية دائماً.
  /// إذا لم يُعثر على سجل العامل → false.
  static bool currentUserCanManageWorkers(
    String targetWorkerDepartment,
    String action,
  ) {
    if (PermissionHelper.isSuspended) return false;
    if (isSuperAdmin || PermissionHelper.isFactoryAdmin) return true;
    final user = currentWorker;
    if (user == null) return false;
    return canManageWorkers(user, targetWorkerDepartment, action);
  }

  // ─────────────────────────────────────────────────────────────────────────
  //  صلاحيات إدارة الإنتاج والتقارير
  // ─────────────────────────────────────────────────────────────────────────

  /// يتحقق من صلاحية [currentUser] لإدارة تقارير/إنتاج قسم [targetDepartment].
  ///
  /// المعاملات:
  /// - [currentUser]      : بيانات المستخدم الحالي من Hive
  /// - [targetDepartment] : كود القسم المستهدف (مثل 'flexo', 'production_line')
  /// - [action]           : الإجراء المطلوب: 'canAdd' | 'canEdit' | 'canDelete'
  ///
  /// القواعد (بالترتيب):
  ///   1. المدير الشامل: department == 'general_mgmt' && job == 'مدير الإنتاج'
  ///      → يُقيّم الصلاحية الأساسية على أي قسم
  ///   2. القسم غير المعني بالإنتاج → false دائماً
  ///   3. المشرف المحلي: currentUser.department == targetDepartment && يمتلك الصلاحية
  ///      → true فقط على قسمه
  static bool canManageProduction(
    Worker currentUser,
    String targetDepartment,
    String action,
  ) {
    final dept = currentUser.department;
    final job = currentUser.job.toLowerCase().trim();

    // التحقق من الصلاحية الأساسية في الداتا بيز
    final bool basePermission = _getProductionPermission(currentUser, action);
    if (!basePermission) return false;

    // القاعدة 1: المدير الشامل: الإدارة العليا (مدير عام / مدير الإنتاج)
    // يُقيّم الصلاحية الأساسية على أي قسم
    if (job.contains('مدير عام') || job.contains('مدير الإنتاج') || dept == 'general_mgmt') {
      return true;
    }

    // القاعدة 4: التوجيه المباشر ومطابقة القسم
    // الفني أو العامل لا يحق له إدارة إنتاج إلا في قسمه
    if (dept == targetDepartment) {
      return true;
    }
    
    // استثناء خاص بقسم التكسير (عمال التكسير قد يكون قسمهم die_cutting في النظام)
    if (targetDepartment == 'crushing' && dept == 'die_cutting') {
      return true;
    }

    // استثناء خاص بقسم الدبوس والتعبئة (قد يكون قسمهم staples في النظام)
    if (targetDepartment == 'staple' && dept == 'staples') {
      return true;
    }

    // قسم مختلف → false
    return false;
  }

  // ─────────────────────────────────────────────────────────────────────────
  //  صلاحيات إدارة بيانات العمال (شؤون العاملين)
  // ─────────────────────────────────────────────────────────────────────────

  /// يتحقق من صلاحية [currentUser] لإدارة عامل ينتمي إلى [targetWorkerDepartment].
  ///
  /// المعاملات:
  /// - [currentUser]             : بيانات المستخدم الحالي من Hive
  /// - [targetWorkerDepartment]  : كود القسم الذي ينتمي إليه العامل المستهدف
  /// - [action]                  : الإجراء: 'canAddWorker' | 'canEditWorker' | 'canDeleteWorker'
  ///
  /// القواعد (بالترتيب):
  ///   0. التحقق من الصلاحية الأساسية (canAddWorker / canEditWorker / canDeleteWorker)
  ///      إذا لم يمتلكها → false فوراً
  ///   1. الاستثناء الشامل: قسم الموارد البشرية (hr)
  ///      → يحق له إدارة عمال كل الأقسام
  ///   2. الإدارة المحلية: currentUser.department == targetWorkerDepartment
  ///      → true فقط على قسمه
  static bool canManageWorkers(
    Worker currentUser,
    String targetWorkerDepartment,
    String action,
  ) {
    // التحقق الأساسي: هل يمتلك الصلاحية أصلاً؟
    final bool basePermission = _getWorkerPermission(currentUser, action);
    if (!basePermission) return false;

    // القاعدة 1: قسم الموارد البشرية → صلاحية شاملة على كل المصنع
    if (currentUser.department == 'hr') {
      return true;
    }

    // القاعدة 2: الإدارة المحلية — قسمه فقط
    if (currentUser.department == targetWorkerDepartment) {
      return true;
    }

    // استثناء الدبوس والتعبئة
    if ((targetWorkerDepartment == 'staple' && currentUser.department == 'staples') ||
        (targetWorkerDepartment == 'staples' && currentUser.department == 'staple')) {
      return true;
    }

    // قسم مختلف ولا يعمل في HR → false
    return false;
  }

  // ─────────────────────────────────────────────────────────────────────────
  //  صلاحيات إدارة المنتهية خدمتهم
  // ─────────────────────────────────────────────────────────────────────────

  /// هل المستخدم الحالي من الموارد البشرية (HR)؟
  /// يُعرَف عبر القسم (كود 'hr' أو المسمى العربي الذي يحتوي "موارد بشرية")
  /// أو عبر الوظيفة ("مدير موارد بشرية" / "أخصائي موارد بشرية" / "شؤون عاملين").
  static bool currentUserIsHR() {
    final user = currentWorker;
    if (user == null) return false;
    final dept = user.department.trim().toLowerCase();
    final job = user.job.trim().toLowerCase();
    if (dept == 'hr') return true;
    if (dept.contains('موارد بشرية')) return true;
    if (job.contains('موارد بشرية') || job.contains('شؤون عاملين')) {
      return true;
    }
    return false;
  }

  /// هل المستخدم الحالي رئيس قسم / مشرف (للنطاقsection-based)؟
  static bool currentUserIsSupervisor() {
    final user = currentWorker;
    if (user == null) return false;
    final job = user.job.trim().toLowerCase();
    return job.contains('مشرف') || job.contains('رئيس قسم');
  }

  /// التحقق من صلاحية المستخدم الحالي لإدارة عمال المنتهية خدمتهم
  /// (إنهاء خدمة، إعادة تعيين، نقل بين أقسام، تعديل تاريخ الإنهاء، حذف).
  /// يُسمح فقط للأدمن / مدير المصنع / أعضاء الموارد البشرية (HR) فقط.
  static bool currentUserCanManageTerminated(
    String targetWorkerDepartment,
    String action,
  ) {
    if (PermissionHelper.isSuspended) return false;
    if (isAdminOrFactoryAdmin) return true;
    final user = currentWorker;
    if (user == null) return false;
    // التحقق الأساسي من الصلاحية المطلوبة
    final bool basePermission = _getWorkerPermission(user, action);
    if (!basePermission) return false;
    // الموارد البشرية فقط — صلاحية شاملة على كل الأقسام
    if (currentUserIsHR()) return true;
    // رئيس القسم / المشرف لا يملك تعديل المنتهية خدمتهم (مشاهدة فقط)
    return false;
  }

  /// صلاحية العرض (Read) على صفحة "المنتهية خدمتهم" للقسم [targetDepartment].
  /// - الأدمن / مدير المصنع / HR: عرض كل المنتهية خدمتهم في جميع الأقسام.
  /// - رئيس / مشرف القسم: عرض منتهية خدمة قسمه فقط (مشاهدة فقط، ללא تعديل).
  static bool currentUserCanViewTerminated(String targetDepartment) {
    if (PermissionHelper.isSuspended) return false;
    if (isAdminOrFactoryAdmin) return true;
    final user = currentWorker;
    if (user == null) return false;
    // الموارد البشرية — عرض شامل على كل المصنع
    if (currentUserIsHR()) return true;
    // رئيس / مشرف قسم — عرض منتهية خدمة قسمه فقط
    if (currentUserIsSupervisor() &&
        user.department == targetDepartment) {
      return true;
    }
    return false;
  }

  // ─────────────────────────────────────────────────────────────────────────
  //  صلاحية عرض أرقام الاتصال والواتساب (خصوصية الطاقم)
  // ─────────────────────────────────────────────────────────────────────────

  /// هل يحق للمستخدم الحالي عرض أرقام الاتصال والواتساب لـ [targetWorker]؟
  ///
  /// القواعد:
  ///   1. السوبر أدمن / مدير المصنع → جميع العاملين في المصنع.
  ///   2. قسم الموارد البشرية (hr) → جميع العاملين في المصنع.
  ///   3. مشرف / رئيس قسم → العاملين في قسمه فقط (نفس department).
  ///   4. العامل المستهدف هو المستخدم نفسه → رقمه الخاص مسموح (ليس زميلاً).
  ///   5. بخلاف ذلك → false (لا يُكشف رقم زميل خارج نطاق الصلاحية).
  static bool currentUserCanContactWorker(Worker targetWorker) {
    if (PermissionHelper.isSuspended) return false;
    if (isSuperAdmin || PermissionHelper.isFactoryAdmin) return true;
    final user = currentWorker;
    if (user == null) return false;

    // رقم العامل الخاص به — ليس تسريباً لزميل
    if (_sameUser(user, targetWorker)) return true;

    // الموارد البشرية — صلاحية شاملة على كل المصنع
    if (user.department == 'hr') return true;

    // المشرف / رئيس قسم — قسمه فقط
    if (_isSupervisor(user) && user.department == targetWorker.department) {
      return true;
    }

    // قسم مختلف وغير مصرح → false
    return false;
  }

  /// هل السجلان يمثلان نفس المستخدم المسجل دخولاً؟
  static bool _sameUser(Worker a, Worker b) {
    final aEmail = a.email?.trim().toLowerCase();
    final bEmail = b.email?.trim().toLowerCase();
    if (aEmail != null && aEmail.isNotEmpty && aEmail == bEmail) return true;
    return (a.id ?? '').isNotEmpty && a.id == b.id;
  }

  /// هل المستخدم مشرف أو رئيس قسم (للنطاقsection-based contact)
  static bool _isSupervisor(Worker user) {
    final job = user.job.toLowerCase().trim();
    return job.contains('مشرف') || job.contains('رئيس قسم');
  }

  /// يُرجع قيمة صلاحية الإنتاج المطلوبة من Worker
  static bool _getProductionPermission(Worker user, String action) {
    switch (action) {
      case 'canAdd':
        return user.canAdd;
      case 'canEdit':
        return user.canEdit;
      case 'canDelete':
        return user.canDelete;
      default:
        return false;
    }
  }

  /// يُرجع قيمة صلاحية شؤون العاملين المطلوبة من Worker
  static bool _getWorkerPermission(Worker user, String action) {
    switch (action) {
      case 'canAddWorker':
        return user.canAddWorker;
      case 'canEditWorker':
        return user.canEditWorker;
      case 'canDeleteWorker':
        return user.canDeleteWorker;
      default:
        return false;
    }
  }
}
