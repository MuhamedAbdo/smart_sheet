// lib/widgets/shift_picker_field.dart
//
// حقل اختيار الوردية الموحد لنماذج بدء الأوردر في جميع الأقسام.
// يُحدَّد تلقائياً على الوردية الحالية حسب التوقيت الفعلي وجدول الورديات
// في الإعدادات، مع إمكانية التعديل اليدوي في أي وقت.

import 'package:flutter/material.dart';
import 'package:smart_sheet/models/day_schedule.dart';
import 'package:smart_sheet/utils/shift_utils.dart';

class ShiftPickerField extends StatelessWidget {
  final String? value;
  final ValueChanged<String?> onChanged;
  final String label;

  const ShiftPickerField({
    super.key,
    required this.value,
    required this.onChanged,
    this.label = 'الوردية',
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    final shifts = ShiftUtils.shiftsForPicker();
    final names = shifts.map((s) => s.name).toList();

    // التأكد من وجود القيمة الحالية ضمن الخيارات (مثلاً وردية قديمة محفوظة)
    if (value != null && value!.isNotEmpty && !names.contains(value)) {
      names.add(value!);
    }

    String? effectiveValue = (value != null && value!.isNotEmpty)
        ? value
        : (names.isEmpty ? null : names.first);
    if (effectiveValue != null && !names.contains(effectiveValue)) {
      effectiveValue = names.isEmpty ? null : names.first;
    }

    return DropdownButtonFormField<String>(
      initialValue: effectiveValue,
      isExpanded: true,
      dropdownColor: isDark ? const Color(0xFF1E293B) : Colors.white,
      decoration: InputDecoration(
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 10, vertical: 14),
        labelText: label,
        labelStyle: TextStyle(color: Colors.blueGrey.shade400, fontSize: 13),
        prefixIcon:
            const Icon(Icons.work_history, color: Colors.blueAccent, size: 20),
        prefixIconConstraints:
            const BoxConstraints(minWidth: 36, minHeight: 36),
        filled: true,
        fillColor: isDark ? const Color(0xFF0F172A) : Colors.white,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide(color: Colors.blueGrey.withValues(alpha: 0.3)),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: BorderSide(color: Colors.blueGrey.withValues(alpha: 0.3)),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: const BorderSide(color: Colors.blueAccent, width: 2),
        ),
      ),
      items: names.map((String name) {
        // عرض وقت بداية/نهاية الوردية إن وُجدت
        Shift? shift;
        for (final s in shifts) {
          if (s.name == name) {
            shift = s;
            break;
          }
        }
        final label = (shift != null &&
                ShiftUtils.parseMinutes(shift.startTime) != null &&
                ShiftUtils.parseMinutes(shift.endTime) != null)
            ? '$name  (${shift.startTime} - ${shift.endTime})'
            : name;
        return DropdownMenuItem<String>(
          value: name,
          child: Text(
            label,
            style: TextStyle(color: isDark ? Colors.white : Colors.black87),
            overflow: TextOverflow.ellipsis,
          ),
        );
      }).toList(),
      onChanged: onChanged,
    );
  }
}
