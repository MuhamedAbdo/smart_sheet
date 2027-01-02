// lib/utils/shift_utils.dart
//
// أدوات مساعدة لحساب الورديات الحالية والمتاحة بناءً على:
// • الورديات الأساسية (master_shifts) في صندوق 'settings'
// • تخصيص الأيام والاستثناءات في صندوق 'factory_schedule'
// • دعم الورديات العابرة لمنتصف الليل (end <= start)
// • fallback آمن إلى 'الوردية الأولى' عند عدم توفر جدول

import 'package:hive_flutter/hive_flutter.dart';
import 'package:smart_sheet/models/day_schedule.dart';
import 'package:smart_sheet/services/server_time_service.dart';

class ShiftUtils {
  ShiftUtils._();

  static const String fallbackShiftName = 'الوردية الأولى';

  /// اسم اليوم بالإنجليزية المطابق لتاريخ معين
  static String dayNameFor(DateTime date) {
    switch (date.weekday) {
      case DateTime.monday:
        return 'Monday';
      case DateTime.tuesday:
        return 'Tuesday';
      case DateTime.wednesday:
        return 'Wednesday';
      case DateTime.thursday:
        return 'Thursday';
      case DateTime.friday:
        return 'Friday';
      case DateTime.saturday:
        return 'Saturday';
      case DateTime.sunday:
        return 'Sunday';
      default:
        return 'Saturday';
    }
  }

  /// تحويل '08:00 AM' أو '8:00' إلى دقائق منذ منتصف الليل
  static int? parseMinutes(String? raw) {
    if (raw == null || raw.trim().isEmpty) return null;
    try {
      final parts = raw.trim().split(' ');
      final hm = parts[0].split(':');
      int hour = int.parse(hm[0]);
      final minute = hm.length > 1 ? int.parse(hm[1]) : 0;
      if (parts.length > 1) {
        final period = parts[1].toUpperCase();
        if (period == 'PM' && hour != 12) hour += 12;
        if (period == 'AM' && hour == 12) hour = 0;
      }
      if (hour < 0 || hour > 23 || minute < 0 || minute > 59) return null;
      return hour * 60 + minute;
    } catch (_) {
      return null;
    }
  }

  /// جلب الورديات (مع الأوقات) ليوم معين مع التدرج: تخصيص اليوم ← الورديات الأساسية ← افتراضي
  static List<Shift> shiftsForDay(String dayName) {
    try {
      if (Hive.isBoxOpen('factory_schedule')) {
        final scheduleBox = Hive.box<DaySchedule>('factory_schedule');
        final schedule = scheduleBox.get(dayName);
        if (schedule != null) {
          if (schedule.shifts != null && schedule.shifts!.isNotEmpty) {
            return schedule.shifts!
                .map((s) => Shift(
                    name: s.name, startTime: s.startTime, endTime: s.endTime))
                .toList();
          }
          if (schedule.shiftNames != null && schedule.shiftNames!.isNotEmpty) {
            return schedule.shiftNames!
                .map((name) => Shift(
                    name: name,
                    startTime: schedule.shiftStart,
                    endTime: schedule.shiftEnd))
                .toList();
          }
        }
      }
    } catch (_) {}

    // fallback: الورديات الأساسية من إعدادات المصنع
    try {
      if (Hive.isBoxOpen('settings')) {
        final settingsBox = Hive.box('settings');
        final raw = settingsBox.get('master_shifts');
        if (raw is List && raw.isNotEmpty) {
          return raw
              .map((e) => Shift.fromJson(Map<String, dynamic>.from(e as Map)))
              .toList();
        }
      }
    } catch (_) {}

    return [
      Shift(name: fallbackShiftName, startTime: '08:00 AM', endTime: '04:00 PM')
    ];
  }

  /// قائمة أسماء الورديات المتاحة لليوم المحدد (أو اليوم الحالي)
  static List<String> availableShiftNames({DateTime? date}) {
    final d = date ?? ServerTimeService.nowLocal;
    final names = shiftsForDay(dayNameFor(d)).map((s) => s.name).toList();
    if (names.isEmpty) return [fallbackShiftName];
    return names;
  }

  /// هل الوقت [minutes] يقع داخل الوردية؟ (يدعم العابرة لمنتصف الليل)
  static bool _isWithinShift(int minutes, Shift shift) {
    final start = parseMinutes(shift.startTime);
    final end = parseMinutes(shift.endTime);
    if (start == null || end == null) return false;
    if (end > start) {
      // وردية عادية ضمن نفس اليوم
      return minutes >= start && minutes < end;
    }
    // وردية عابرة لمنتصف الليل (أو 24 ساعة عند التساوي)
    return minutes >= start || minutes < end;
  }

  /// اسم الوردية الحالية حسب التوقيت الفعلي وجدول الورديات
  /// يبحث في ورديات اليوم، ثم في الورديات العابرة لمنتصف الليل التي بدأت أمس
  static String currentShiftName({DateTime? now}) {
    try {
      final local = (now ?? ServerTimeService.nowLocal);
      final minutes = local.hour * 60 + local.minute;

      // 1) ورديات اليوم الحالي
      for (final shift in shiftsForDay(dayNameFor(local))) {
        if (_isWithinShift(minutes, shift)) return shift.name;
      }

      // 2) الورديات العابرة لمنتصف الليل التي بدأت أمس وما زالت سارية
      final yesterday = local.subtract(const Duration(days: 1));
      for (final shift in shiftsForDay(dayNameFor(yesterday))) {
        final start = parseMinutes(shift.startTime);
        final end = parseMinutes(shift.endTime);
        if (start == null || end == null) continue;
        // فقط الورديات التي تنتهي بعد منتصف الليل
        if (end <= start && minutes < end) return shift.name;
      }
    } catch (_) {}
    return fallbackShiftName;
  }

  /// قائمة الورديات لواجهة الاختيار: ورديات اليوم + أي وردية حالية عابرة من الأمس غير موجودة فيها
  static List<Shift> shiftsForPicker({DateTime? now}) {
    final local = now ?? ServerTimeService.nowLocal;
    final result = List<Shift>.from(shiftsForDay(dayNameFor(local)));

    final yesterday = local.subtract(const Duration(days: 1));
    for (final shift in shiftsForDay(dayNameFor(yesterday))) {
      final start = parseMinutes(shift.startTime);
      final end = parseMinutes(shift.endTime);
      if (start == null || end == null) continue;
      if (end <= start &&
          (local.hour * 60 + local.minute) < end &&
          !result.any((s) => s.name == shift.name)) {
        result.add(shift);
      }
    }
    if (result.isEmpty) {
      result.add(Shift(
          name: fallbackShiftName, startTime: '08:00 AM', endTime: '04:00 PM'));
    }
    return result;
  }
}
