import 'package:hive_flutter/hive_flutter.dart';
import 'package:smart_sheet/models/worker_model.dart';

class WorkerUtils {
  /// جلب قائمة العمال مرتبة بحسب:
  /// 1- القسم الحالي (يظهر أولاً)
  /// 2- الدور (مشرف، رئيس قسم، فني، مساعد، عامل)
  /// 3- باقي الأقسام مرتبة أيضاً بحسب الدور
  ///
  /// [includeTerminated] - إذا كان true، يُضمن العمال المنتهية خدمتهم (افتراضياً false)
  static List<Worker> getSortedWorkers(String currentDepartment,
      {bool includeTerminated = false}) {
    if (!Hive.isBoxOpen('workers')) return [];

    final box = Hive.box<Worker>('workers');
    final workers = box.values.toList();

    // استبعاد العمال المنتهية خدمتهم ما لم يُطلب خلاف ذلك
    if (!includeTerminated) {
      workers.removeWhere((w) => w.isTerminated || w.status == 'terminated');
    }

    return sortWorkers(workers, currentDepartment);
  }

  /// ترتيب قائمة عمال معطاة بنفس منطق [getSortedWorkers]:
  /// القسم الحالي أولاً، ثم الدور (مشرف، رئيس قسم، فني، مساعد، عامل)
  static List<Worker> sortWorkers(
      List<Worker> workers, String currentDepartment) {
    // خريطة ترتيب الأدوار (الرقم الأقل = أولوية أعلى)
    final rolePriority = {
      'مشرف': 1,
      'رئيس قسم': 2,
      'فني': 3,
      'مساعد': 4,
      'عامل': 5,
    };

    int getRolePriority(String jobTitle) {
      final title = jobTitle.trim().toLowerCase();

      // 1) مشرف القسم (بما يشمل "مشرف قسم" / "مشرف")
      if (title.contains('مشرف')) return rolePriority['مشرف']!;

      // 2) رئيس القسم (بما يشمل "رئيس قسم" / "رئيس القسم")
      if (title.contains('رئيس قسم') || title.contains('رئيس القسم')) {
        return rolePriority['رئيس قسم']!;
      }

      // 3) الفنيين (بما يشمل "فني" / "فني رئيسي")
      if (title.contains('فني')) return rolePriority['فني']!;

      // 4) المساعدين (بما يشمل "مساعد" / "مساعدة")
      if (title.contains('مساعد') || title.contains('مساعدة')) {
        return rolePriority['مساعد']!;
      }

      // 5) العمال (بما يشمل "عامل" / "عاملة")
      if (title.contains('عامل') || title.contains('عاملة')) {
        return rolePriority['عامل']!;
      }

      // أدوار أخرى (تظهر في النهاية)
      return 99;
    }

    // توحيد اسم القسم لمطابقة ما هو مسجل في بيانات العمال
    String normalizedDept = currentDepartment;
    if (normalizedDept == 'crushing') normalizedDept = 'die_cutting';
    if (normalizedDept == 'staple') normalizedDept = 'staples';

    workers.sort((a, b) {
      // 1. أولوية القسم الحالي (القسم الحالي يظهر أولاً)
      final aIsCurrentDept = (a.department == normalizedDept);
      final bIsCurrentDept = (b.department == normalizedDept);

      if (aIsCurrentDept && !bIsCurrentDept) return -1;
      if (!aIsCurrentDept && bIsCurrentDept) return 1;

      // 2. إذا تساووا في القسم (كلاهما في القسم الحالي، أو كلاهما في أقسام أخرى) -> نرتب حسب الدور
      final aRolePrio = getRolePriority(a.job);
      final bRolePrio = getRolePriority(b.job);

      if (aRolePrio != bRolePrio) {
        return aRolePrio.compareTo(bRolePrio);
      }

      // 3. إذا تساووا في الدور، الترتيب أبجدياً
      return a.name.compareTo(b.name);
    });

    return workers;
  }
}
