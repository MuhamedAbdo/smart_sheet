import 'package:flutter/services.dart';

/// منسّق إدخال مخصص للحقول العددية العشرية.
///
/// - يمنع تكرار العلامة العشرية أثناء الكتابة (مثل `5......` → `5.`).
/// - يحول الفاصلة العربية (`،`) والأجنبية (`,`) إلى نقطة عشرية (`.`).
/// - يسمح بنقطة عشرية واحدة فقط.
/// - يدعم تحديد حد أقصى للخانات العشرية عبر [maxDecimalPlaces] عند الحاجة.
class SingleDecimalFormatter extends TextInputFormatter {
  /// الحد الأقصى لعدد الخانات بعد العلامة العشرية، أو `null` لعدم تحديد حد.
  final int? maxDecimalPlaces;

  const SingleDecimalFormatter({this.maxDecimalPlaces});

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    var text = newValue.text;

    // 1. تحويل الفاصلة العربية/الأجنبية إلى نقطة عشرية.
    text = text.replaceAll('،', '.').replaceAll(',', '.');

    // 2. توحيد الأرقام العربية والفارسية إلى أرقام غربية.
    const arabicDigits = '٠١٢٣٤٥٦٧٨٩';
    const persianDigits = '۰۱۲۳۴۵۶۷۸۹';
    for (int i = 0; i < 10; i++) {
      text = text.replaceAll(arabicDigits[i], i.toString());
      text = text.replaceAll(persianDigits[i], i.toString());
    }

    // 3. الاحتفاظ بالأرقام والنقطة العشرية فقط.
    text = text.replaceAll(RegExp(r'[^0-9.]'), '');

    // 4. السماح بنقطة عشرية واحدة فقط (احتفظ بالأولى، احذف الباقي).
    final firstDot = text.indexOf('.');
    if (firstDot != -1) {
      text = text.substring(0, firstDot + 1) +
          text.substring(firstDot + 1).replaceAll('.', '');
    }

    // 5. تحديد عدد الخانات العشرية عند الطلب.
    if (maxDecimalPlaces != null && maxDecimalPlaces! >= 0 && firstDot != -1) {
      final decimals = text.substring(firstDot + 1);
      if (decimals.length > maxDecimalPlaces!) {
        text = text.substring(0, firstDot + 1 + maxDecimalPlaces!);
      }
    }

    return TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(
        offset: newValue.selection.start.clamp(0, text.length),
      ),
    );
  }
}

/// تحليل آمن للقيمة العددية العشريّة عند القراءة أو الحفظ.
///
/// يعالج القيم القادمة من مسودات أو لصق (فواصل عربية/أجنبية، أرقام عربية،
/// علامات زائدة) قبل استدعاء [double.tryParse]، ويُعيد [defaultValue] عند الفشل.
double safeDouble(dynamic value, {double defaultValue = 0.0}) {
  if (value == null) return defaultValue;
  if (value is num) return value.toDouble();

  var s = value.toString().trim();
  if (s.isEmpty) return defaultValue;

  // تحويل الفواصل إلى نقطة وتوحيد الأرقام العربية/الفارسية.
  s = s.replaceAll('،', '.').replaceAll(',', '.');
  const arabicDigits = '٠١٢٣٤٥٦٧٨٩';
  const persianDigits = '۰۱۲۳۴۵۶۷۸۹';
  for (int i = 0; i < 10; i++) {
    s = s.replaceAll(arabicDigits[i], i.toString());
    s = s.replaceAll(persianDigits[i], i.toString());
  }

  // الاحتفاظ بالأرقام والنقطة الأولى فقط قبل المحاولة.
  s = s.replaceAll(RegExp(r'[^0-9.]'), '');
  final firstDot = s.indexOf('.');
  if (firstDot != -1) {
    s = s.substring(0, firstDot + 1) +
        s.substring(firstDot + 1).replaceAll('.', '');
  }

  return double.tryParse(s) ?? defaultValue;
}

/// تحليل آمن للقيمة العددية الصحيحة عند القراءة أو الحفظ.
int safeInt(dynamic value, {int defaultValue = 0}) {
  if (value == null) return defaultValue;
  if (value is num) return value.toInt();
  final String s = value.toString().trim();
  if (s.isEmpty) return defaultValue;
  return int.tryParse(s.replaceAll(RegExp(r'[^0-9]'), '')) ?? defaultValue;
}
