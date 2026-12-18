/// أداة بحث ذكية موحدة للغة العربية.
///
/// تقوم بتطبيع نص البحث والنص المستهدف دون تغيير النص المخزّن أو المعروض،
/// وتُستخدم حصرياً في عمليات البحث والفلترة.
///
/// التحويلات المطبقة على كلا النصين:
/// - تحويل الحروف الإنجليزية إلى أحرف صغيرة (lowercase).
/// - توحيد الأرقام العربية (`٠-٩`) والفارسية (`۰-۹`) إلى `0-9`.
/// - إزالة التشكيل والحركات (`\u064B-\u0652`) والتطويل (`ـ` / `\u0640`).
/// - توحيد أشكال الألف والهمزات:
///   `أ` `إ` `آ` `ٱ` ← `a`، `ؤ` ← `و`، `ئ` ← `ي`، وإزالة `ء` المنفردة.
/// - توحيد `ة` ← `h` و `ى` ← `y`.
/// - إزالة علامات الترقيم والنقاط الزائدة وتقليص المسافات المتكررة.
/// - دعم المطابقة بالكلمات بغض النظر عن الترتيب عبر [smartSearchMatch].
library smart_sheet.arabic_search_helper;

const String _arabicDigits = '٠١٢٣٤٥٦٧٨٩';
const String _persianDigits = '۰۱۲۳۴۵۶۷۸۹';

/// يطبع النص للبحث: توحيد الحروف والأرقام والأشكال دون تغيير النص المخزّن أو المعروض.
String normalizeArabicSearch(String input) {
  if (input.isEmpty) return '';
  var s = input.trim();

  // 1. الحروف الإنجليزية إلى lower case.
  s = s.toLowerCase();

  // 2. توحيد الأرقام العربية والفارسية إلى 0-9.
  for (int i = 0; i < 10; i++) {
    s = s.replaceAll(_arabicDigits[i], i.toString());
    s = s.replaceAll(_persianDigits[i], i.toString());
  }

  // 3. إزالة التشكيل والحركات والتطويل.
  s = s.replaceAll(RegExp(r'[\u064B-\u0652\u0640]'), '');

  // 4. توحيد الألف والهمزات.
  s = s.replaceAll(RegExp(r'[أإآٱ]'), 'ا');
  s = s.replaceAll('ؤ', 'و');
  s = s.replaceAll('ئ', 'ي');
  s = s.replaceAll('ء', '');

  // 5. توحيد تاء مربوطة وألف مقصورة.
  s = s.replaceAll('ة', 'ه');
  s = s.replaceAll('ى', 'ي');

  // 6. إزالة علامات الترقيم والإبقاء على الحروف والأرقام والنقطة والمسافات فقط.
  s = s.replaceAll(RegExp(r'[^\w\s\u0600-\u06FF.]'), ' ');

  // 7. تقليص النقاط المتكررة إلى نقطة واحدة ثم تقليص المسافات.
  s = s.replaceAll(RegExp(r'\.+'), '.');
  s = s.replaceAll(RegExp(r'\s+'), ' ').trim();

  return s;
}

/// يتحقق من تطابق [query] مع [target] بعد التطبيع، حيث يكفي أن تظهر كل كلمات
/// البحث في النص المستهدف بغض النظر عن ترتيبها. يعيد `true` إذا كان-query فارغاً.
bool smartSearchMatch(String query, String target) {
  final q = normalizeArabicSearch(query);
  if (q.isEmpty) return true;
  final t = normalizeArabicSearch(target);
  final words = q.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
  if (words.isEmpty) return true;
  return words.every((w) => t.contains(w));
}

/// يتحقق من تطابق [query] مع أي من نصوص [targets] بعد التطبيع.
bool smartSearchMatchAny(String query, Iterable<String> targets) {
  if (targets.isEmpty) return false;
  return targets.any((t) => smartSearchMatch(query, t));
}

/// يطبع قائمة من القيم النصية للفلترة بعد التطبيع (للاستخدام في `contains` يدوي).
List<String> normalizeSearchTerms(Iterable<String> inputs) =>
    inputs.map(normalizeArabicSearch).toList();
