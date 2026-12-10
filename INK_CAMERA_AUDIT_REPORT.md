# تقرير تدقيق ميزة كاميرا الأحبار وتركيب الألوان في Smart Sheet

> **ملاحظة:** هذا تقرير استكشافي للقراءة فقط (Read-Only Audit). لم يتم تعديل أي ملفات في المشروع.

---

## 1. ملخص تنفيذي

**النتيجة:** توجد **نواة أولية** لميزة الألوان (Color Palette + Color Detail) ولكن **لا توجد** ميزة كاميرا الأحبار أو محرك تركيب ألوان فعلي. الكاميرا مُستخدمة حالياً فقط لالتقاط صور الصيانة وتقارير الإنتاج، وليس لتحليل عينات الألوان. نظام المستخدمين والأقسام والماكينات والبنية التحتية للتخزين/المزامنة **موجودة بالكامل** وجاهزة للتكامل.

---

## 2. الملفات الموجودة

| المسار | الوظيفة | مدى الارتباط بالميزة | الحالة |
|----------|----------|----------------------|--------|
| `lib/screens/color_palette_screen.dart` | شاشة بالتة ألوان CMYK (200 لون مولد) + تنقل لشاشة التفاصيل | **عالي** — واجهة الألوان الأساسية | **مستخدمة فعليًا** (مُربوطة من `FlexoScreen`) |
| `lib/screens/color_detail_screen.dart` | شاشة تفصيل لون: عرض CMYK/RGB/HEX، تطبيع إلى 100%، محاكاة إضافة حبر أبيض بنسب يدوية | **عالي** — أدوات مساعدة للتركيب | **مستخدمة فعليًا** (مُستدعاة من `ColorPaletteScreen`) |
| `lib/widgets/color_field.dart` | كلاس بسيط لتحكم حقول اللون والكمية (`TextEditingController`) | **منخفض** — عنصر واجهة مساعد | **موجود، غير مستخدم** (لا يوجد استدعاء في الكود) |
| `lib/widgets/desktop_image_picker.dart` | ويدجت اختيار صور موحد (كاميرا/معرض/ملفات) مع عرض مصغر وحذف/استبدال | **عالي** — البنية التحتية للكاميرا | **مستخدمة فعليًا** (في `maintenance_form.dart`, `add_sheet_size_screen.dart`) |
| `lib/widgets/maintenance_form.dart` | نموذج صيانة يستخدم `image_picker` لالتقاط صور من الكاميرا/المعرض | **متوسط** — مثال عملي لاستخدام الكاميرا | **مستخدمة فعليًا** |
| `lib/screens/add_sheet_size_screen.dart` | شاشة إضافة مقاسات تستخدم `desktop_image_picker` للصور | **منخفض** — استخدام ثانوي للكاميرا | **مستخدمة فعليًا** |
| `lib/models/flexo_machine.dart` | نموذج مكنة مع `getMachinesForDepartment` (دعم fallback لوهمي) | **عالي** — مصدر بيانات الماكينات للتركيب | **مستخدمة فعليًا** |
| `lib/screens/machine_management_screen.dart` | إدارة الماكينات لكل قسم (flexo, crushing, production_line, staples) | **عالي** — واجهة إضافة/حذف الماكينات | **مستخدمة فعليًا** |
| `lib/services/sync_service.dart` + mixins | محرك المزامنة المركزي (Offline-First + Real-time) | **عالي** — مسار تخزين/مزامنة بيانات التركيبات | **مستخدمة فعليًا** |
| `lib/services/image_sync_service.dart` | خدمة مزامنة الصور إلى Cloudinary مع طابور إعادة محاولة | **عالي** — مسار تخزين صور عينات الألوان | **مستخدمة فعليًا** |
| `lib/utils/auth_helper.dart` | نظام RBAC مركزي: `currentWorker`, `currentUserDepartment`, صلاحيات | **عالي** — تحديد الفني تلقائيًا | **مستخدمة فعليًا** |
| `lib/services/auth_service.dart` | خدمة المصادقة مع Supabase، ربط الجهاز، factory_id | **عالي** — سياق المستخدم الحالي | **مستخدمة فعليًا** |
| `lib/models/worker_model.dart` | نموذج عامل مع `department`, `email`, `deviceId`, `isDeviceLinked` | **عالي** — ربط الفني بالسجل | **مستخدمة فعليًا** |
| `lib/models/finished_product_model.dart` | منتج نهائي مع `technician`, `imagePaths`, `factoryId` | **متوسط** — نموذج مرجعي لسجلات التركيب | **مستخدمة فعليًا** |

---

## 3. الكاميرا وتحليل الصور

### الموجود بالفعل:
| المكون | الموقع | التفاصيل |
|----------|---------|----------|
| **Plugin الكاميرا** | `pubspec.yaml:74` | `image_picker: ^1.2.2` — مستخدم في `maintenance_form.dart:103-124` و `add_sheet_size_screen.dart:867-877` |
| **Plugin معالجة الصور** | `pubspec.yaml:26` | `image: ^4.1.7` — مكتبة `package:image/image.dart` مستخدمة في `image_sync_service.dart:6` لتحويل WebP |
| **اختيار صور متعدد** | `maintenance_form.dart:105` | `picker.pickMultiImage()` للمعرض، `picker.pickImage(source: ImageSource.camera)` للكاميرا |
| **ويدجت موحد للصور** | `desktop_image_picker.dart` | يدعم: موبايل (كاميرا/معرض)، ديسكتوب (ملفات)، عرض مصغر، حذف، استبدال |
| **تخزين الصور محلياً** | `maintenance_form.dart:96-124` | حفظ في `getApplicationDocumentsDirectory()/images/` بأسماء فريدة |
| **مزامنة الصور للسحابة** | `image_sync_service.dart` | تحويل WebP → رفع لـ Cloudinary عبر Edge Function → ربط بـ Supabase RPC |
| **ضغط الصور** | `pubspec.yaml:83` | `flutter_image_compress: ^2.5.1` (موجود في dependencies) |

### الناقص لميزة تحليل عينات الألوان:
| القدرة | الحالة | ملاحظات |
|----------|--------|---------|
| **فتح كاميرا بغرض تحليل اللون** | ❌ غير موجود | الكاميرا تُستخدم فقط لالتقاط صور توثيقية |
| **مؤشر/علامة في منتصف الكاميرا (Crosshair/ROI)** | ❌ غير موجود | لا يوجد UI لتحديد منطقة التحليل |
| **قص/تحديد منطقة من الصورة (Crop/Region Selection)** | ❌ غير موجود | `desktop_image_picker` يعرض الصورة كاملة فقط |
| **استخراج RGB/HEX/HSV/LAB من بكسل أو متوسط منطقة** | ❌ غير موجود | لا يوجد كود لتحليل لون البكسلات |
| **معالجة إضاءة/توازن أبيض مسبق** | ❌ غير موجود | الصور تُخزن كما هي |
| **شاشة `CameraColorPickerScreen`** | ❌ غير موجودة | مُشار إليها في `color_palette_screen.dart:84` لكن الملف غير موجود |

---

## 4. محرك تركيب الألوان

### الموجود بالفعل:
| المكون | الموقع | الوصف |
|----------|---------|-------|
| **Class `CMYK`** | `color_palette_screen.dart:7-40` | حقول `c,m,y,k` (0-100) + دوال `toRGB()`, `toHex()`, `toString()` |
| **دالة `normalizeTo100`** | `color_palette_screen.dart:43-53` | تطبيع المجموع إلى 100% (أساس خلط الأحبار المائية) |
| **توليد بالتة 200 لون** | `color_palette_screen.dart:142-210` | 4 مجموعات (Cyan/Magenta/Yellow/Black Dominant) بخوارزمية بسيطة |
| **شاشة تفصيل اللون** | `color_detail_screen.dart` | عرض CMYK/RGB/HEX، المجموع الفعلي، النسبة المائية، **إضافة حبر أبيض يدوياً** مع Slider (0-100%)، حساب اللون النهائي المخلوط |
| **منطق اقتراح نسبة الأبيض** | `color_detail_screen.dart:25-40` | قواعد تجريبية بسيطة بناءً على قيم CMYK |
| **حساب اللون النهائي مع أبيض** | `color_detail_screen.dart:42-61` | خلط خطي: `final = original * (1-wp) + white * wp` |

### الناقص لمحرك تركيب كامل:
| القدرة | الحالة | ملاحظات |
|----------|--------|---------|
| **نموذج بيانات `InkFormulation` / `ColorFormula`** | ❌ غير موجود | لا يوجد نموذج لحفظ تركيبة: لون مستهدف، نسب أحبار، ماكينة، فني، إصدار |
| **محرك خلط عكسي (Target → Formula)** | ❌ غير موجود | الموجود فقط: `Formula → Color` (محاكاة أمامية) |
| **معادلات CMYK حقيقية للطباعة الفلكسو** | ❌ غير موجود | `normalizeTo100` بسيطة، لا تراعي كثافات الأحبار، انكماش، تداخل |
| **قاعدة بيانات أصناف الأحبار (Ink Catalog)** | ❌ غير موجود | لا توجد قائمة أحبار متاحة (C, M, Y, K, White, Varnish, إلخ) |
| **محاكاة/معاينة اللون الناتج على مادة (Substrate)** | ❌ غير موجود | المعاينة على خلفية بيضاء فقط |
| **تعديل نسب يدوي مع إعادة حساب فوري** | ❌ جزئي | موجود فقط لإضافة أبيض في `ColorDetailScreen` |
| **حفظ/استرجاع تركيبة + إصدارات** | ❌ غير موجود | لا يوجد تخزين للتركيبات |
| **ربط اللون بعميل/صنف/أمر تشغيل** | ❌ غير موجود | لا يوجد ارتباط بالكيانات الموجودة |
| **سجل تعديلات (History/Versions)** | ❌ غير موجود | لا يوجد تتبع للتغييرات |

---

## 5. بنية المصنع والأقسام والماكينات

### الكيانات الموجودة:
| الكيان | النموذج | التخزين | المزامنة |
|--------|---------|---------|---------|
| **المصنع (Factory)** | معرّف بـ `factory_id` (String) في `SafeSecureStorage` + Hive `settings` | محلي + Supabase (RLS by `factory_id`) | عبر `SupabaseManager.getFactoryId()` |
| **الأقسام (Departments)** | حقل `department` في `Worker` و `FlexoMachine` | Hive boxes: `workers`, `workers_flexo`, `workers_production`, `workers_staple` | جدول `workers` في Supabase |
| **الماكينات (Machines)** | `FlexoMachine` (`id`, `name`, `department`, `dbId`) | Hive box: `flexo_machines` (typeId: 15) | جدول `machines` في Supabase عبر `MachinesSync` mixin |
| **العمال (Workers)** | `Worker` مع `department`, `job`, `email`, `deviceId`, `isDeviceLinked` | Hive boxes متعددة | جدول `workers` في Supabase عبر `WorkersSync` |

### منطق الأقسام المدعوم:
- `flexo` — الفلكسو
- `production_line` — خط الإنتاج (مع fallback لماكينة وهمية `'خط الإنتاج'`)
- `crushing` — التكسير
- `staples` / `staple` — الدبوس
- `stores` — المخازن
- `silicates` — السليكات
- `hr` — الموارد البشرية
- `general_mgmt` — الإدارة العامة

### آلية إضافة الماكينات:
- **المصدر:** `MachineManagementScreen` لكل قسم
- **الحفظ المحلي:** `Hive.box<FlexoMachine>('flexo_machines').put(syncId, machine)`
- **المزامنة:** عبر `SyncService.instance.pushToQueue('machines', payload, operation: 'upsert')`
- **المعرّف:** `syncId = '${factoryId}_machine_${timestamp}'` — ثابت وفريد

### التكامل مع ميزة التركيب:
✅ **جاهز:** يمكن إضافة حقل `machineId` اختياري في نموذج التركيب، وجلب القائمة عبر `FlexoMachine.getMachinesForDepartment(department)`.

---

## 6. حسابات الفنيين وتحديد الهوية

### الموجود:
| القدرة | التنفيذ | الموقع |
|----------|---------|---------|
| **جلب المستخدم الحالي** | `AuthHelper.currentWorker` → يبحث في `Hive.box<Worker>('workers')` بمطابقة `email` | `auth_helper.dart:45-57` |
| **معرف المستخدم الثابت** | `Worker.id` (UUID v4) + `Worker.email` | `worker_model.dart:57, 73` |
| **ربط البريد باسم الفني** | `Worker.email` ← من Supabase `profiles` / `auth.users` | `auth_service.dart:276-291` |
| **تحديد المصنع/القسم** | `currentWorker.factoryId` + `currentWorker.department` | `worker_model.dart:54, 61` |
| **الصلاحيات حسب القسم** | `AuthHelper.currentUserCanManageProduction/Workers/Terminated` | `auth_helper.dart:66-90` |
| **السوبر أدمن** | إيميل ثابت: `mohamedabdo9999933@gmail.com` | `auth_helper.dart:29` |

### الاستنتاج:
✅ **يمكن تسجيل اللون تلقائيًا باسم الفني** باستخدام `AuthHelper.currentWorker?.name` أو `id` أو `email` دون إدخال يدوي. العامل الحالي متاح في أي مكان عبر `AuthHelper.currentWorker`.

---

## 7. التخزين والمزامنة

### صناديق Hive الموجودة (مرتبطة بالألوان/التركيبات محتملاً):
| الصندوق | النوع | المحتوى | المزامنة |
|----------|-------|---------|---------|
| `settings` | Map | إعدادات التطبيق، `factory_id`, `user_role`, `is_user_logged_in` | لا |
| `workers` / `workers_*` | `Worker` | سجلات العمال | `WorkersSync` |
| `flexo_machines` | `FlexoMachine` | الماكينات | `MachinesSync` |
| `finished_products` | `FinishedProduct` | منتجات نهائية | `CustomerSync` (customer_products) |
| `savedSheetSizes` | Map | العملاء/الأصناف | `CustomerSync` (customers) |
| `image_sync` | `ImageSyncMetadata` | بيانات مزامنة الصور | `ImageSyncService` → Cloudinary |
| `sync_queue` | Map | طابور عمليات المزامنة المعلقة | `SyncService._processQueue()` |
| `item_edit_history` | Map | سجل تعديلات الأصناف (Offline-First) | `ItemHistoryController` → Supabase |
| `worker_actions` | `WorkerAction` | حضور/انصراف/ساعات | `WorkersSync` |
| `flexo_live_sessions` | `LiveSession` | جلسات إنتاج حية | `ProductionSync` |

### آلية المزامنة الحالية:
1. **Offline-First:** الحفظ فوري في Hive → إضافة لطابور `sync_queue`
2. **طابور المزامنة:** `SyncService._processQueue()` يرسل لـ Supabase (upsert/delete)
3. **Real-time:** قنوات Supabase Realtime تستقبل التحديثات → تحدث Hive محلياً
4. **Delta Sync:** عند الإقلاع، جلب السجلات منذ `last_synced_at` فقط
5. **الصور:** مسار منفصل عبر `ImageSyncService` → Cloudinary → Supabase RPC

### المسار المقترح لبيانات التركيبات:
- **نموذج جديد:** `InkFormulation` (HiveObject) في صندوق مخصص `ink_formulations`
- **المزامنة:** إضافة `InkFormulationSync` mixin في `sync_service.dart` (على غرار `CustomerSync`)
- **الصور:** إعادة استخدام `ImageSyncService` لصور عينات الألوان (تسجيل عبر `registerSelectedLocalImages`)
- **النسخ الاحتياطي:** `BackupService` يشمل الصندوق الجديد تلقائياً

---

## 8. Dependencies

| المكتبة | الإصدار | الاستخدام الحالي | يخدم الميزة الجديدة؟ |
|----------|---------|----------------|---------------------|
| `image_picker` | ^1.2.2 | ✅ كاميرا/معرض في صيانة ومقاسات | ✅ نعم — لالتقاط عينات الألوان |
| `image` | ^4.1.7 | ✅ تحويل WebP في `image_sync_service` | ✅ نعم — معالجة البكسلات، تحويل فضاءات اللون |
| `flutter_image_compress` | ^2.5.1 | ⚠️ في dependencies، غير مستخدم مباشرة | ✅ نعم — ضغط صور العينات قبل الرفع |
| `photo_view` | ^0.15.0 | ✅ عرض صور بتكبير/تصغير | ✅ نعم — معاينة عينة اللون ملتقطة |
| `cached_network_image` | ^3.4.1 | ✅ عرض صور من Cloudinary | ✅ نعم — عرض صور العينات المحفوظة |
| `uuid` | ^4.3.3 | ✅ توليد معرفات فريدة | ✅ نعم — معرفات التركيبات |
| `path_provider` | ^2.1.5 | ✅ مسارات التخزين المحلي | ✅ نعم — حفظ صور العينات محلياً |
| `hive` / `hive_flutter` | ^2.2.0 / ^1.1.0 | ✅ التخزين المحلي بالكامل | ✅ نعم — صندوق التركيبات |
| `supabase_flutter` | ^2.12.0 | ✅ السحابة + Auth + Realtime | ✅ نعم — مزامنة التركيبات |
| `math_expressions` | ^3.0.0 | ✅ تقييم تعبيرات رياضية | ⚠️ قد يفيد في معادلات الخلط |

### المكتبات الناقصة (قد تحتاج مستقبلاً):
| الحاجة | مكتبة مقترحة | ملاحظة |
|--------|--------------|--------|
| **حساب فرق اللون (ΔE)** | لا توجد حزمة قياسية؛ يمكن تنفيذ CIE76/CIEDE2000 يدوياً باستخدام `image` | ضروري لمقارنة اللون المستهدف بالمخلوط |
| **تحويل فضاءات اللون (RGB↔CMYK↔LAB↔HSV)** | `color` package أو تنفيذ يدوي | `image` يدعم RGB↔HSV جزئياً؛ CMYK↔LAB يحتاج كود مخصص |
| **معالجة صور متقدمة (Crop, ROI, White Balance)** | `image` يكفي للعمليات الأساسية؛ `opencv_dart` ثقيل | `image` يوفر `copyCrop`, `adjustColor`, `gaussianBlur` |

---

## 9. الفجوات (Gap Analysis)

| المجال | موجود | ناقص | أولوية |
|----------|-------|-------|--------|
| **واجهة بالتة ألوان** | ✅ `ColorPaletteScreen` (200 لون مولد) | بحث/فلترة، استيراد من صورة | متوسطة |
| **واجهة تفصيل لون** | ✅ `ColorDetailScreen` (CMYK/RGB/HEX + أبيض) | حفظ التركيبة، تعديل كامل CMYK | عالية |
| **الكاميرا للتصوير** | ✅ `image_picker` + `DesktopImagePicker` | شاشة مخصصة لتحليل اللون (Crosshair, ROI, Auto-focus lock) | **حرجة** |
| **تحليل لون من صورة** | ❌ | استخراج متوسط لون منطقة، معالجة إضاءة، تحويل لفضاءات اللون | **حرجة** |
| **محرك خلط عكسي** | ❌ | خوارزمية Target CMYK → Ink Ratios (مع قيود الأحبار المتاحة) | **حرجة** |
| **نموذج بيانات تركيبة** | ❌ | `InkFormulation` HiveObject + Supabase table | **حرجة** |
| **قاعدة بيانات أحبار** | ❌ | `InkCatalog` (أصناف، كثافات، موردين، أسعار) | عالية |
| **حفظ/إصدارات تركيبة** | ❌ | صندوق `ink_formulations` + مزامنة + تاريخ تعديلات | عالية |
| **ربط بعميل/أمر/ماكينه** | ⚠️ كيانت موجودة | حقول ربط في النموذج + UI للاختيار | متوسطة |
| **تسجيل تلقائي للفني** | ✅ `AuthHelper.currentWorker` | دمج في نموذج الحفظ | سهلة |
| **اختيار ماكينة اختياري** | ✅ `FlexoMachine.getMachinesForDepartment` | دمج في شاشة التركيب | سهلة |
| **مزامنة/نسخ احتياطي** | ✅ بنية تحتية كاملة | Mixin جديد للصندوق الجديد | متوسطة |

---

## 10. التوصية المعمارية

### القرار: **إعادة استخدام الموجود مع استكماله (Extend & Integrate)**

### الأسباب:
1. **لا يوجد كود ميت أو مكرر** — كل المكونات الموجودة (كاميرا، صور، مزامنة، مستخدمين، ماكينات، أقسام) **مستخدمة فعلياً** في ميزات الإنتاج/الصيانة/المخازن.
2. **البنية التحتية ناضجة** — Offline-First، Real-time، Delta Sync، طابور مزامنة، نسخ احتياطي، RLS — كلها جاهزة. إضافة صندوق `ink_formulations` و Mixin للمزامنة يتبع نمطاً ثابتاً ومختبراً.
3. **`ColorPaletteScreen` + `ColorDetailScreen`** توفران **واجهة ألوان عاملة** (عرض، تحويل، محاكاة أبيض). يمكن توسيعها بدلاً من إعادة كتابتها.
4. **`DesktopImagePicker`** مكون موحد وقابل لإعادة الاستخدام — يدعم موبايل/ديسكتوب، عرض مصغر، حذف/استبدال. يمكن تغليفه بشاشة `CameraColorPickerScreen` جديدة.
5. **نموذج `FlexoMachine` + `MachineManagementScreen`** يوفران مصدر بيانات الماكينات وجاهزان للربط الاختياري.
6. **`AuthHelper.currentWorker`** يوفر هوية الفني تلقائياً — لا حاجة لنظام موازٍ.

### ما **لا** يجب إعادة بناؤه:
- ❌ نظام المصادقة/الصلاحيات (`AuthService`, `AuthHelper`, `PermissionHelper`)
- ❌ مزامنة الصور (`ImageSyncService`, Cloudinary integration)
- ❌ صناديق Hive والمزامنة (`SyncService`, mixins, `sync_queue`)
- ❌ إدارة الماكينات (`FlexoMachine`, `MachineManagementScreen`)
- ❌ نماذج العمال/الأقسام (`Worker`, `WorkerModel`)

### ما يجب بناؤه جديداً (Extension Points):
1. **`CameraColorPickerScreen`** — شاشة كاميرا مخصصة مع Crosshair/ROI، تستخدم `image_picker` + `image` لتحليل المنطقة.
2. **`ColorAnalysisService`** — خدمة纯净 (Pure Dart) تستقبل `Image` من `package:image` وتعيد `ColorAnalysisResult` (RGB متوسط، CMYK مقترح، LAB، ثقة).
3. **`InkFormulation` Model + `ink_formulations` Box** — HiveObject مع حقول: `targetColor`, `formula`, `machineId?`, `technicianId`, `clientId?`, `version`, `createdAt`, `status`.
4. **`InkFormulationSync` Mixin** — يتبع نمط `CustomerSync` للمزامنة مع Supabase.
5. **`InkCatalog` Model** — اختياري، لقائمة الأحبار المتاحة (كثافات، أسماء تجارية).
6. **توسيع `ColorDetailScreen`** — إضافة زر "حفظ تركيبة"، حقول تعديل CMYK كاملة، ربط بعميل/ماكينه.

---

## 11. خطة التنفيذ المقترحة (مراحل)

### المرحلة 0: تأسيس البنية (أسبوع 1)
- [ ] إنشاء `lib/models/ink_formulation.dart` (HiveObject, typeId جديد)
- [ ] إنشاء `lib/models/ink_catalog.dart` (اختياري، للأحبار المتاحة)
- [ ] تسجيل TypeAdapters في `main.dart:_registerAdapters()`
- [ ] إضافة صندوق `ink_formulations` في `initializeHeavyData()`
- [ ] إنشاء `lib/services/sync/ink_formulation_sync.dart` (Mixin على `SyncServiceBase`)
- [ ] دمج الـ Mixin في `SyncService` class
- [ ] إنشاء جدول `ink_formulations` في Supabase (RLS by `factory_id`)

### المرحلة 1: كاميرا تحليل اللون (أسبوع 2-3)
- [ ] إنشاء `lib/screens/camera_color_picker_screen.dart`
  - Crosshair في المنتصف + منطقة ROI قابلة للتعديل (pinch/zoom)
  - قفل التركيز/التعرض (Lock AE/AF) إن أمكن عبر `camera` plugin متقدم
  - زر "تحليل" → يرسل صورة الـ ROI لـ `ColorAnalysisService`
- [ ] إنشاء `lib/services/color_analysis_service.dart`
  - `analyze(Image roiImage) → ColorAnalysisResult`
  - حساب متوسط RGB في المنطقة، تحويل لـ CMYK/LAB
  - تصحيح إضاءة بسيط (Gray World / White Patch إذا وجدت بطاقة مرجعية)
  - إرجاع `targetCmyk` مقترح + `confidence` score
- [ ] دمج في `ColorPaletteScreen`: تفعيل أيقونة الكاميرا (خط 77-88) للتنقل للشاشة الجديدة

### المرحلة 2: محرك الخلط العكسي (أسبوع 3-4)
- [ ] تنفيذ `InkMixingEngine` (Pure Dart):
  - مدخلات: `targetCmyk`, `availableInks` (من `InkCatalog`)، `constraints` (maxTotalInk, min/max لكل لون)
  - خوارزمية: Least Squares / Linear Programming بسيطة لتقريب الهدف
  - مخرجات: `List<InkRatio>` + `predictedCmyk` + `deltaE`
- [ ] إضافة `InkCatalog` مع بيانات أولية (C, M, Y, K, White, Varnish بكثافات قياسية)
- [ ] وحدة اختبار مستقلة (Dart VM) للتحقق من دقة المحرك

### المرحلة 3: واجهة التركيب والحفظ (أسبوع 4-5)
- [ ] توسيع `ColorDetailScreen`:
  - حقول تعديل CMYK مباشرة (Sliders/TextFields) مع إعادة حساب فوري
  - زر "حساب تركيبة" → يستدعي `InkMixingEngine` يعرض النسب المقترحة
  - زر "حفظ تركيبة" → ينشئ `InkFormulation` بحالة `draft`
- [ ] إنشاء `lib/screens/ink_formulation_list_screen.dart`:
  - قائمة التركيبات المحفوظة (مرشحة بالقسم/العميل/التاريخ)
  - إجراءات: عرض، تعديل، تكرار، تصدير PDF
- [ ] دمج `AuthHelper.currentWorker` لملء `technicianId` تلقائياً
- [ ] دمج `FlexoMachine.getMachinesForDepartment` لاختيار الماكينة اختيارياً
- [ ] ربط بعميل/صنف عبر `savedSheetSizes` (اختياري)

### المرحلة 4: المزامنة والإصدارات (أسبوع 5-6)
- [ ] تفعيل `InkFormulationSync` mixin (push/pull/realtime)
- [ ] دعم الإصدارات: حقل `version` + `parentFormulationId` + `changeLog`
- [ ] Delta Sync للتركيبات (جلب ما تغير منذ `last_synced_at`)
- [ ] اختبار Offline-First: إنشاء/تعديل بدون نت → مزامنة عند العودة

### المرحلة 5: التلميع والتكامل (أسبوع 6-7)
- [ ] تصدير تركيبة لـ PDF (استخدام `pdf` package الموجود)
- [ ] QR Code على التركيبة (استخدام `qr_flutter` الموجود)
- [ ] إشعارات عند تعيين تركيبة لفني/ماكينه (FCM موجود)
- [ ] نسخ احتياطي/استعادة يشمل صندوق التركيبات (يعمل تلقائياً عبر `BackupService`)
- [ ] اختبارات تكامل: كاميرا → تحليل → خلط → حفظ → مزامنة → عرض على جهاز آخر

---

## ملحق: مراجع الكود الرئيسية

| الملف | السطور ذات الصلة |
|--------|-----------------|
| `color_palette_screen.dart` | 7-53 (CMYK, normalizeTo100)، 55-140 (UI)، 142-210 (توليد البالتة) |
| `color_detail_screen.dart` | 7-9 (Constructor)، 15-40 (اقتراح أبيض)، 42-61 (خلط مع أبيض)، 63-235 (UI) |
| `desktop_image_picker.dart` | 26-173 (ويدجت موحد للكاميرا/معرض/ملفات) |
| `maintenance_form.dart` | 93-149 (`_pickImages` باستخدام `image_picker`) |
| `flexo_machine.dart` | 53-88 (`getMachinesForDepartment` مع fallback) |
| `machine_management_screen.dart` | 190-272 (`_showAddMachineDialog`، الحفظ المحلي + طابور المزامنة) |
| `auth_helper.dart` | 24-57 (`currentWorker`)، 66-90 (`currentUserCanManage...`) |
| `sync_service.dart` | 88-95 (Mixin composition)، 140-232 (`initialize`)، 243-300 (`_performDeltaSync`) |
| `image_sync_service.dart` | 1130-1209 (`registerSelectedLocalImages`، مسار تسجيل الصور) |
| `worker_model.dart` | 54-61 (`factoryId`, `department`)، 73-75 (`email`) |
| `pubspec.yaml` | 26 (`image`)، 74 (`image_picker`)، 83 (`flutter_image_compress`) |

---

**تاريخ التقرير:** 2026-12-08  
**النطاق:** Read-Only Audit فقط — لم يتم تعديل أي ملف.