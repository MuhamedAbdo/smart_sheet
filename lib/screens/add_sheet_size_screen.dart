import 'package:flutter/material.dart';
import 'dart:async';
import 'package:file_picker/file_picker.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'dart:io';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:smart_sheet/utils/ui_utils.dart';
import 'package:smart_sheet/screens/client_items_screen.dart';
import 'package:smart_sheet/models/die_cutting_form.dart';
import 'package:smart_sheet/controllers/item_history_controller.dart';
// الويدجات التالية محجوبة مؤقتاً من الـ UI لكنها تُستخدم في منطق التعديل
// ignore: unused_import
import 'package:smart_sheet/widgets/sheet_size_buttons.dart';
// ignore: unused_import
import 'package:smart_sheet/widgets/sheet_size_calculations.dart';
// ignore: unused_import
import 'package:smart_sheet/widgets/desktop_image_picker.dart';
// ignore: unused_import
import 'package:smart_sheet/widgets/sheet_size_checkboxes.dart';
// ignore: unused_import
import 'package:smart_sheet/widgets/sheet_size_form.dart';
// ignore: unused_import
import 'package:smart_sheet/widgets/sheet_size_production_table.dart';
import 'package:smart_sheet/services/sync_service.dart';
import 'package:smart_sheet/utils/image_utils.dart';
import 'package:smart_sheet/services/image_sync_service.dart';
import 'package:smart_sheet/services/supabase_manager.dart';
import 'package:uuid/uuid.dart';
import 'package:flutter/foundation.dart';
import 'package:smart_sheet/utils/cache_helper.dart';
import 'package:smart_sheet/utils/edited_image_selection.dart';

class AddSheetSizeScreen extends StatefulWidget {
  final Map? existingData;
  final dynamic existingDataKey;

  /// إذا مُرِّر هذا المتغير، يُعبَأ حقل اسم العميل ويُغلق تلقائياً
  final String? clientName;

  /// وضع "إدارة العميل" (تعديل اسم أو كود العميل فقط)
  final bool isClientOnlyMode;

  const AddSheetSizeScreen({
    super.key,
    this.existingData,
    this.existingDataKey,
    this.clientName,
    this.isClientOnlyMode = false,
  });

  @override
  State<AddSheetSizeScreen> createState() => _AddSheetSizeScreenState();
}

class _AddSheetSizeScreenState extends State<AddSheetSizeScreen> {
  String _processType = "تفصيل";
  String _cuttingType = 'دوبل';

  final clientNameController = TextEditingController();
  final productNameController = TextEditingController();
  final productCodeController = TextEditingController();
  final lengthController = TextEditingController();
  final widthController = TextEditingController();
  final heightController = TextEditingController();
  final sheetLengthManualController = TextEditingController();
  final sheetWidthManualController = TextEditingController();
  final formNumberController = TextEditingController();
  final numberOfBoxesController = TextEditingController();
  final notesController = TextEditingController();
  String _productState = "مطبوع";

  bool _isProcessing = true;
  List<dynamic> _capturedImages = []; // يدعم File محلي و String لرابط Supabase
  // الصور المحذوفة مؤقتاً — لا يُعتمد حذفها إلا بعد نجاح حفظ السجل
  final List<dynamic> _pendingImageDeletions = [];
  final Map<String, String> _existingImageReferencesByPath = {};
  String _legacyImagesDirectory = '';

  bool isSheet = false;
  bool isOverFlap = false;
  bool isFlap = true;

  bool isOneFlap = false;
  bool isTwoFlap = true;
  bool addTwoMm = false;
  bool isFullSize = true;
  bool isQuarterSize = false;
  bool isQuarterWidth = true;

  String sheetLengthResult = "";
  String sheetWidthResult = "";
  String productionWidth1 = "";
  String productionHeight = "";
  String productionWidth2 = "";

  String? _originalClientName;
  String? _originalClientCode;

  late Box _savedSheetSizesBox;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    _savedSheetSizesBox = await Hive.openBox('savedSheetSizes');
    if (widget.existingData != null) {
      await _loadExistingData(widget.existingData!);
      _originalClientName =
          widget.existingData!['clientName']?.toString().trim();
      _originalClientCode =
          widget.existingData!['productCode']?.toString().trim();
    } else if (widget.clientName != null && widget.clientName!.isNotEmpty) {
      // تعبئة اسم العميل تلقائياً عند الإضافة من شاشة تفاصيل العميل
      clientNameController.text = widget.clientName!;
      _originalClientName = widget.clientName!.trim();
    }
    if (mounted) {
      setState(() => _isProcessing = false);
    }
  }

  // دالة لتوحيد النصوص والأرقام العربية/الإنجليزية لتجنب التكرار
  String _normalizeString(String input) {
    if (input.isEmpty) return "";
    String normalized = input.trim().toLowerCase();

    // توحيد الحروف العربية (أ إ آ -> ا)، (ة -> ه)، (ى -> ي)
    normalized = normalized.replaceAll(RegExp(r'[أإآ]'), 'ا');
    normalized = normalized.replaceAll('ة', 'ه');
    normalized = normalized.replaceAll('ى', 'ي');

    // تحويل الأرقام العربية إلى إنجليزية
    const arabicNumbers = ['٠', '١', '٢', '٣', '٤', '٥', '٦', '٧', '٨', '٩'];
    for (int i = 0; i < arabicNumbers.length; i++) {
      normalized = normalized.replaceAll(arabicNumbers[i], i.toString());
    }

    return normalized;
  }

  // دالة للبحث عن مفتاح السجل المكرر (نفس العميل + نفس الكود)
  dynamic _getDuplicateKey(String clientName, String productCode) {
    if (clientName.trim().isEmpty) return null;

    final String newClient = _normalizeString(clientName);
    final String newCode = _normalizeString(productCode);

    for (var i = 0; i < _savedSheetSizesBox.length; i++) {
      final key = _savedSheetSizesBox.keyAt(i);
      final record = _savedSheetSizesBox.getAt(i);
      if (record is Map) {
        final existingClient =
            _normalizeString((record['clientName'] ?? '').toString());
        final existingCode =
            _normalizeString((record['productCode'] ?? '').toString());

        // سجل العميل الأساسي يستخدم حقل productCode لتخزين كود العميل، لذا يجب تجاهله عند البحث عن تكرار كود الصنف
        final isClientRecord = record['isClientRecord'] == true;
        if (isClientRecord) continue;

        // نتخطى السجل الحالي إذا كنا في وضع التعديل لمنع التصادم مع النفس
        if (widget.existingDataKey != null && key == widget.existingDataKey) {
          continue;
        }

        if (existingClient == newClient && existingCode == newCode) {
          return key;
        }
      }
    }
    return null;
  }

  Future<void> _saveSheetSize({
    dynamic duplicateKey,
    bool shouldDeleteOriginal = false,
  }) async {
    if (_isProcessing) return; // منع الضغط المزدوج
    setState(() => _isProcessing = true);

    try {
      // حساب المقاسات أوتوماتيكياً قبل الحفظ لتجنب نسيان المستخدم الضغط على "احسب"
      _calculateSheet();

      final clientName = clientNameController.text.trim();
      final productCode = productCodeController.text.trim();

      // ① التحقق من أن اسم العميل غير فارغ
      if (clientName.isEmpty) {
        UIUtils.showInfoSnackBar(
          message: 'يرجى إدخال اسم العميل أولاً.',
          backgroundColor: Colors.redAccent,
          icon: Icons.warning_amber_rounded,
        );
        return;
      }

      // ② التحقق من تكرار اسم العميل (في وضع الإضافة فقط)
      if (widget.existingDataKey == null && widget.clientName == null) {
        final String newClientNormalized = _normalizeString(clientName);
        bool clientAlreadyExists = false;

        for (var i = 0; i < _savedSheetSizesBox.length; i++) {
          final record = _savedSheetSizesBox.getAt(i);
          if (record is Map) {
            final existingClient =
                _normalizeString((record['clientName'] ?? '').toString());
            if (existingClient == newClientNormalized) {
              clientAlreadyExists = true;
              break;
            }
          }
        }

        if (clientAlreadyExists) {
          UIUtils.showInfoSnackBar(
            message: 'عذراً، هذا العميل مسجل بالفعل في النظام.',
            backgroundColor: Colors.orange,
            icon: Icons.error_outline,
          );
          return;
        }
      }

      // The edited selection is authoritative; removed references are not restored.
      final imageSelection = await buildEditedImageSelection(
        selectedImages: _capturedImages,
        existingReferencesByLocalPath: _existingImageReferencesByPath,
        legacyImagesDirectory: _legacyImagesDirectory,
        isWeb: kIsWeb,
        copyNewImage: saveImagePermanently,
        onImageError: (error, stackTrace) {
          debugPrint(
            '⚠️ فشل نسخ صورة مستقلة؛ سيستمر حفظ سجل العميل/الصنف: '
            '$error\n$stackTrace',
          );
        },
      );
      final finalImageUrls = imageSelection.imagePaths;
      final selectedLocalImagePaths = imageSelection.selectedLocalImagePaths;

      final String syncId = widget.existingData?['sync_id']?.toString() ??
          widget.existingData?['id']?.toString() ??
          const Uuid().v4();

      final newRecord = <String, dynamic>{
        'sync_id': syncId,
        'processType': _processType,
        'clientName': clientName,
        'productName': productNameController.text.trim(),
        'productCode': productCode,
        'length': lengthController.text,
        'width': widthController.text,
        'height': heightController.text,
        // ✅ نخزن فقط Public URLs — لا مسارات محلية تصل إلى الهاتف
        'imagePaths': finalImageUrls,
        'image_paths': finalImageUrls,
        'date': DateTime.now().toIso8601String(),
        'isSheet': isSheet,
        'isClientRecord': isAddingClientOnly,
        'productState': _productState,
        'product_state': _productState,
        'notes': notesController.text.trim(),
        'factoryId': '', // سيُملأ بواسطة SyncService
        'formNumber':
            _processType == 'تكسير' ? formNumberController.text.trim() : null,
        'form_number':
            _processType == 'تكسير' ? formNumberController.text.trim() : null,
        'numberOfBoxes': _processType == 'تكسير'
            ? double.tryParse(numberOfBoxesController.text.trim())
            : null,
        'number_of_boxes': _processType == 'تكسير'
            ? double.tryParse(numberOfBoxesController.text.trim())
            : null,
      };

      if (_processType == "تفصيل") {
        newRecord.addAll({
          'isOverFlap': isOverFlap,
          'isFlap': isFlap,
          'isOneFlap': isOneFlap,
          'isTwoFlap': isTwoFlap,
          'addTwoMm': addTwoMm,
          'isFullSize': isFullSize,
          'isQuarterSize': isQuarterSize,
          'isQuarterWidth': isQuarterWidth,
          'sheetLengthResult': sheetLengthResult,
          'sheetWidthResult': sheetWidthResult,
          'productionWidth1': productionWidth1,
          'productionHeight': productionHeight,
          'productionWidth2': productionWidth2,
        });
      } else {
        newRecord.addAll({
          'sheetLengthManual': sheetLengthManualController.text,
          'sheetWidthManual': sheetWidthManualController.text,
          'cuttingType': _cuttingType,
          'formNumber': formNumberController.text.trim(),
          'form_number': formNumberController.text.trim(),
          'numberOfBoxes': numberOfBoxesController.text.trim(),
          'number_of_boxes':
              double.tryParse(numberOfBoxesController.text.trim()),
        });
      }

      // --- ميزة "الحفظ العكسي" (Two-Way Sync to Forms Storage) ---
      if (_processType == 'تكسير' &&
          formNumberController.text.trim().isNotEmpty) {
        if (Hive.isBoxOpen('die_cutting_forms')) {
          final formsBox = Hive.box<DieCuttingForm>('die_cutting_forms');
          final currentFormNumber = formNumberController.text.trim();

          // البحث عن قالب بنفس رقم الفورمة
          DieCuttingForm? existingForm;
          for (var form in formsBox.values) {
            if (form.formNumber.toLowerCase() ==
                currentFormNumber.toLowerCase()) {
              existingForm = form;
              break;
            }
          }

          final double currentLength =
              double.tryParse(lengthController.text.trim()) ?? 0;
          final double currentWidth =
              double.tryParse(widthController.text.trim()) ?? 0;
          final double currentHeight =
              double.tryParse(heightController.text.trim()) ?? 0;
          final double currentSheetLength =
              double.tryParse(sheetLengthManualController.text.trim()) ?? 0;
          final double currentSheetWidth =
              double.tryParse(sheetWidthManualController.text.trim()) ?? 0;
          final double currentBoxes =
              double.tryParse(numberOfBoxesController.text.trim()) ?? 0;

          if (existingForm == null) {
            // لم يكن موجوداً: قم بإنشاء كائن جديد
            final newForm = DieCuttingForm(
              id: const Uuid().v4(),
              formNumber: currentFormNumber,
              length: currentLength,
              width: currentWidth,
              height: currentHeight,
              sheetLength: currentSheetLength,
              sheetWidth: currentSheetWidth,
              numberOfBoxes: currentBoxes,
              isSheet: isSheet,
              customerName: clientName,
              itemName: productNameController.text.trim(),
              itemCode: productCode,
            );
            await formsBox.put(newForm.id, newForm);
            SyncService.instance.pushToQueue(
                'die_cutting_forms', newForm.toJson(),
                operation: 'upsert');
          } else {
            // إذا كان موجوداً: تحديث مقاساته لضمان التحديث التلقائي
            existingForm.length = currentLength;
            existingForm.width = currentWidth;
            existingForm.height = currentHeight;
            existingForm.sheetLength = currentSheetLength;
            existingForm.sheetWidth = currentSheetWidth;
            existingForm.numberOfBoxes = currentBoxes;
            existingForm.isSheet = isSheet;
            existingForm.customerName = clientName;
            existingForm.itemName = productNameController.text.trim();
            existingForm.itemCode = productCode;
            await existingForm.save();
            SyncService.instance.pushToQueue(
                'die_cutting_forms', existingForm.toJson(),
                operation: 'upsert');
          }
        }
      }

      // --- المنطق المطور للطلب (Hybrid Logic) ---
      dynamic committedKey;
      final List<Map<String, dynamic>> cascadedItemUpdates = [];
      if (duplicateKey != null) {
        // 1. حالة الإستبدال: نحدث السجل الذي كان مكرراً بالبيانات الجديدة
        await _savedSheetSizesBox.put(duplicateKey, newRecord);
        committedKey = duplicateKey;
        // وحذف السجل الأصلي (القديم) إذا لزم الأمر لضمان نظافة البيانات
        if (shouldDeleteOriginal &&
            widget.existingDataKey != null &&
            widget.existingDataKey != duplicateKey) {
          await _savedSheetSizesBox.delete(widget.existingDataKey);
        }
      } else {
        // 2. الفحص الأولي قبل الحفظ
        if (widget.existingDataKey != null) {
          // وضع التعديل (Edit Mode)
          // في وضع تعديل العميل يكون productCode هو كود العميل نفسه،
          // لذا نحدّث السجل الحالي دائماً حتى لو تغيّر الكود ولا ننشئ سجلاً مكرراً.
          if (widget.isClientOnlyMode || productCode == _originalClientCode) {
            // لم يتغير الكود (أو نحن في وضع تعديل العميل): تحديث السجل الحالي مباشرة
            await _savedSheetSizesBox.put(widget.existingDataKey, newRecord);
            committedKey = widget.existingDataKey;
          } else {
            // تغير كود الصنف: نفحص هل الكود الجديد مكرر عند نفس العميل؟
            final foundKey = _getDuplicateKey(clientName, productCode);
            if (foundKey != null) {
              // كود مكرر: نظهر ديالوج الاستبدال
              _showReplaceDialog(foundKey);
              return;
            }
            // كود فريد: نحفظ كـ صنف جديد (Template) ونبقي على القديم
            committedKey = await _savedSheetSizesBox.add(newRecord);
          }
        } else {
          // وضع الإضافة (Add Mode) - نفحص التكرار أولاً
          // كود العميل ليس كود صنف، لذا لا نقارنه بأكواد الأصناف في وضع العميل.
          final foundKey = widget.isClientOnlyMode
              ? null
              : _getDuplicateKey(clientName, productCode);
          if (foundKey != null) {
            _showReplaceDialog(foundKey);
            return;
          }
          committedKey = await _savedSheetSizesBox.add(newRecord);
        }
      }

      // ④ المرحلة 3: تحديث متتالي لاسم العميل في الأصناف عند تعديل بيانات العميل
      // يتم هذا فقط إذا كنا في وضع "تعديل بيانات العميل" (isClientOnlyMode)
      if (widget.isClientOnlyMode && _originalClientName != null) {
        final newName = clientName;
        final bool clientNameChanged = newName != _originalClientName;

        if (clientNameChanged) {
          final box = _savedSheetSizesBox;
          for (var i = 0; i < box.length; i++) {
            final key = box.keyAt(i);
            final record = box.getAt(i);
            if (record is! Map) continue;
            if (record['isClientRecord'] == true) continue;
            if ((record['clientName']?.toString().trim() ?? '') !=
                _originalClientName) {
              continue;
            }

            final updatedRecord = Map<String, dynamic>.from(record);
            updatedRecord['clientName'] = newName;
            // لا نحدث الكود هنا للحفاظ على استقلالية أكواد الأصناف كما طلب المستخدم
            await box.put(key, updatedRecord);
            cascadedItemUpdates.add(updatedRecord);
          }
        }
      }

      await registerImagesAfterCommit(
        () => _registerSelectedLocalImages(
          committedKey: committedKey,
          selectedLocalImagePaths: selectedLocalImagePaths,
        ),
      );

      // بعد الحفظ المحلي وتسجيل الصور: نضع السجل في طابور المزامنة السحابية أولاً
      await SyncService.instance
          .pushToQueue('customers', _buildCustomerPayload(newRecord));

      // دفع سجلات الأصناف التي تغيّر اسم عميلها حتى لا تبقى بالاسم القديم سحابياً
      for (final updatedItem in cascadedItemUpdates) {
        await SyncService.instance
            .pushToQueue('customers', _buildCustomerPayload(updatedItem));
      }

      // اعتماد حذف الصور المعلّقة فقط بعد نجاح حفظ السجل وما بعده.
      // كل صورة تُعالَج باستقلالية حتى لا يمنع فشل واحدة معالجة البقية.
      if (_pendingImageDeletions.isNotEmpty) {
        final pendingDeletions = List<dynamic>.from(_pendingImageDeletions);
        final failedDeletions = <dynamic>[];
        for (final removedImage in pendingDeletions) {
          try {
            await _finalizeImageDeletion(removedImage);
          } catch (error, stackTrace) {
            failedDeletions.add(removedImage);
            debugPrint(
              '[ImageSync] Could not finalize image deletion: $error\n$stackTrace',
            );
          }
        }
        // نحتفظ بالصور الفاشلة فقط حتى لا نفقد عمليات الحذف التي لم تنجح.
        _pendingImageDeletions
          ..clear()
          ..addAll(failedDeletions);
      }

      if (mounted) {
        // تسجيل التعديل في سجل التعديلات (Edit History) عند تعديل صنف موجود (استثناء تام للصور)
        if (widget.existingData != null && !widget.isClientOnlyMode) {
          final originalMap = Map<String, dynamic>.from(widget.existingData!);
          unawaited(
            ItemHistoryController.recordHistory(
              itemId: syncId,
              oldData: originalMap,
              newData: newRecord,
            ),
          );
        }

        UIUtils.showInfoSnackBar(
          message: "تم حفظ البيانات وتحديث السجلات",
          backgroundColor: Colors.green,
          icon: Icons.check_circle_outline,
        );
        final nav = Navigator.of(context);
        bool isClientScreenInStack = false;
        nav.popUntil((route) {
          if (route.settings.name == 'ClientItemsScreen_$clientName') {
            isClientScreenInStack = true;
            return true;
          }
          if (route.isFirst) return true;
          return false;
        });

        if (!isClientScreenInStack) {
          nav.push(
            MaterialPageRoute(
              settings: RouteSettings(name: 'ClientItemsScreen_$clientName'),
              builder: (_) => ClientItemsScreen(clientName: clientName),
            ),
          );
        }
      }
    } finally {
      if (mounted) {
        setState(() => _isProcessing = false);
      }
    }
  }

  Future<void> _registerSelectedLocalImages({
    required dynamic committedKey,
    required List<String> selectedLocalImagePaths,
  }) async {
    if (selectedLocalImagePaths.isEmpty) return;
    if (committedKey == null) {
      debugPrint(
        '⚠️ [ImageSync] No committed Hive key; selected images were left unregistered',
      );
      return;
    }

    try {
      final committedRecord = _savedSheetSizesBox.get(committedKey);
      if (committedRecord is! Map) {
        debugPrint(
          '⚠️ [ImageSync] Committed record could not be reread; selected images were left unregistered',
        );
        return;
      }

      final recordSyncId = committedRecord['sync_id']?.toString().trim() ?? '';
      if (recordSyncId.isEmpty) {
        debugPrint(
          '⚠️ [ImageSync] Committed record has no sync_id; selected images were left unregistered',
        );
        return;
      }

      int matchingRecordCount = 0;
      for (final key in _savedSheetSizesBox.keys) {
        final record = _savedSheetSizesBox.get(key);
        if (record is Map &&
            record['sync_id']?.toString().trim() == recordSyncId) {
          matchingRecordCount++;
        }
      }
      if (matchingRecordCount != 1) {
        debugPrint(
          '⚠️ [ImageSync] sync_id is not unique ($matchingRecordCount matches); selected images were left unregistered',
        );
        return;
      }

      final factoryId = (await SupabaseManager.getFactoryId())?.trim() ?? '';
      if (factoryId.isEmpty) {
        debugPrint(
          '⚠️ [ImageSync] Local factory_id is missing; selected images were left unregistered',
        );
        return;
      }

      final committedFactoryId =
          committedRecord['factoryId']?.toString().trim() ??
              committedRecord['factory_id']?.toString().trim() ??
              '';
      if (committedFactoryId.isNotEmpty && committedFactoryId != factoryId) {
        debugPrint(
          '⚠️ [ImageSync] Local factory_id conflicts with the committed record; selected images were left unregistered',
        );
        return;
      }

      final service = ImageSyncService();
      await service.registerSelectedLocalImages(
        localImagePaths: selectedLocalImagePaths,
        factoryId: factoryId,
        recordSyncId: recordSyncId,
        recordType: 'customers',
      );
      unawaited(service.syncDueImages().catchError(
        (Object error, StackTrace stackTrace) {
          debugPrint(
            '❌ [ImageSync] Worker run after registration failed: $error\n$stackTrace',
          );
        },
      ));
    } catch (e) {
      debugPrint(
        '❌ [ImageSync] Post-save registration setup failed: $e',
      );
    }
  }

  Future<void> _finalizeImageDeletion(dynamic removedImage) async {
    final syncId =
        (widget.existingData?['sync_id'] ?? widget.existingData?['id'])
            ?.toString()
            .trim();
    debugPrint(
      '[ImageSync][DELETE] _finalizeImageDeletion start: syncId=$syncId, '
      'removedImage=$removedImage',
    );
    if (syncId == null || syncId.isEmpty) {
      debugPrint(
        '[ImageSync][DELETE] Cannot cancel an image without a customer ID; '
        'skipping cloudinary deletion.',
      );
      return;
    }

    final factoryId = (await SupabaseManager.getFactoryId())?.trim() ?? '';
    debugPrint(
      '[ImageSync][DELETE] factoryId=$factoryId',
    );
    if (factoryId.isEmpty) {
      debugPrint(
        '[ImageSync][DELETE] Cannot cancel an image without a factory ID; '
        'skipping cloudinary deletion.',
      );
      throw StateError('Cannot cancel an image without a factory ID');
    }

    final imageReference =
        removedImage is File ? removedImage.path : removedImage.toString();
    debugPrint(
      '[ImageSync][DELETE] calling ImageSyncService.cancelImage: '
      'factoryId=$factoryId, recordSyncId=$syncId, imageReference=$imageReference',
    );
    try {
      await ImageSyncService().cancelImage(
        factoryId: factoryId,
        recordSyncId: syncId,
        imageReference: imageReference,
      );
      debugPrint(
        '[ImageSync][DELETE] ImageSyncService.cancelImage completed: '
        'recordSyncId=$syncId, imageReference=$imageReference',
      );
    } catch (error, stackTrace) {
      debugPrint(
        '[ImageSync][DELETE] ImageSyncService.cancelImage FAILED: '
        'recordSyncId=$syncId, imageReference=$imageReference, error=$error\n'
        '$stackTrace',
      );
      rethrow;
    } finally {
      if (removedImage is String && removedImage.startsWith('http')) {
        debugPrint(
          '[ImageSync][DELETE] deleting cache for remote url: $removedImage',
        );
        await CacheHelper.deleteImageCache(removedImage);
      }
    }
  }

  /// تحويل سجل Hive إلى تنسيق جدول customers في Supabase
  Map<String, dynamic> _buildCustomerPayload(Map<String, dynamic> r) {
    final payload = <String, dynamic>{
      'sync_id': r['sync_id'],
      'client_name': r['clientName'],
      'product_name': r['productName'],
      'product_code': r['productCode'],
      'process_type': r['processType'],
      'length': r['length'],
      'width': r['width'],
      'height': r['height'],
      'is_sheet': r['isSheet'],
      'date': r['date'],
      'is_client_record': r['isClientRecord'],
      'product_state': r['product_state'] ?? r['productState'] ?? 'مطبوع',
      'notes': r['notes'] ?? '',
      'form_number': r['form_number'] ?? r['formNumber'],
      'number_of_boxes': r['number_of_boxes'] ??
          double.tryParse(r['numberOfBoxes']?.toString() ?? ''),
      'image_paths': r['image_paths'] ?? r['imagePaths'] ?? [],
      'sheet_details': {
        'isOverFlap': r['isOverFlap'],
        'isFlap': r['isFlap'],
        'isOneFlap': r['isOneFlap'],
        'isTwoFlap': r['isTwoFlap'],
        'addTwoMm': r['addTwoMm'],
        'isFullSize': r['isFullSize'],
        'isQuarterSize': r['isQuarterSize'],
        'isQuarterWidth': r['isQuarterWidth'],
        'sheetLengthResult': r['sheetLengthResult'],
        'sheetWidthResult': r['sheetWidthResult'],
        'productionWidth1': r['productionWidth1'],
        'productionHeight': r['productionHeight'],
        'productionWidth2': r['productionWidth2'],
        'sheetLengthManual': r['sheetLengthManual'],
        'sheetWidthManual': r['sheetWidthManual'],
        'cuttingType': r['cuttingType'],
        'formNumber': r['formNumber'] ?? r['form_number'],
        'form_number': r['form_number'] ?? r['formNumber'],
        'numberOfBoxes': r['numberOfBoxes'] ?? r['number_of_boxes'],
        'number_of_boxes': r['number_of_boxes'] ?? r['numberOfBoxes'],
      },
    };
    return payload;
  }

  // ديالوج التعارض (إستبدال أو إلغاء)
  void _showReplaceDialog(dynamic targetKey) {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.warning_amber_rounded, color: Colors.orange),
            SizedBox(width: 8),
            Flexible(
              child: Text(
                "هذا الكود مسجل بالفعل",
                softWrap: true,
                style: TextStyle(fontSize: 18),
              ),
            ),
          ],
        ),
        content: SingleChildScrollView(
          child: Text(
            "هذا العميل (${clientNameController.text.trim()}) لديه صنف آخر بنفس الكود (${productCodeController.text.trim()}).\n\nهل تريد استبدال الصنف الموجود بالجديد؟",
            style: const TextStyle(height: 1.4),
          ),
        ),
        actionsPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text("إلغاء"),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.blue,
              elevation: 0,
            ),
            onPressed: () {
              Navigator.pop(ctx);
              _saveSheetSize(
                  duplicateKey: targetKey, shouldDeleteOriginal: true);
            },
            child: const Text("إستبدال", style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );
  }

  // --- باقي الدوال (الكاميرا، الحسابات، إلخ) كما هي تماماً ---

  Future<void> _loadExistingData(Map data) async {
    final appDir = await getApplicationDocumentsDirectory();
    final imageDirPath = '${appDir.path}/images';
    _legacyImagesDirectory = imageDirPath;
    _existingImageReferencesByPath.clear();
    final loadedImages = <dynamic>[];

    void rememberExistingReference(File file, String reference) {
      _existingImageReferencesByPath.putIfAbsent(
        localImagePathKey(file.path),
        () => reference,
      );
    }

    final rawImages = data['imagePaths'] ?? data['image_paths'];
    if (rawImages is List) {
      for (final rawImage in rawImages) {
        final path = rawImage.toString();
        final scheme = Uri.tryParse(path)?.scheme.toLowerCase();
        if (scheme == 'http' || scheme == 'https') {
          loadedImages.add(path);
          continue;
        }

        late final File file;
        if (!path.contains('/') && !path.contains('\\')) {
          file = File('$imageDirPath/$path');
        } else {
          final candidate = File(path);
          if (candidate.existsSync()) {
            file = candidate;
          } else {
            final fallback = File(
              '$imageDirPath/${path.split('/').last.split('\\').last}',
            );
            file = fallback.existsSync() ? fallback : candidate;
          }
        }

        rememberExistingReference(file, path);
        loadedImages.add(file);
      }
    }

    setState(() {
      _processType = data['processType'] ?? 'تفصيل';
      _cuttingType = data['cuttingType'] ?? 'دوبل';
      clientNameController.text = data['clientName']?.toString() ?? '';
      productNameController.text = data['productName']?.toString() ?? '';
      productCodeController.text = data['productCode']?.toString() ?? '';
      lengthController.text = data['length']?.toString() ?? '';
      widthController.text = data['width']?.toString() ?? '';
      heightController.text = data['height']?.toString() ?? '';
      isSheet = data['isSheet'] ?? false;
      final loadedState =
          (data['productState'] ?? data['product_state'])?.toString().trim();
      _productState = (loadedState != null &&
              loadedState.isNotEmpty &&
              loadedState != 'null')
          ? loadedState
          : 'مطبوع';
      notesController.text = data['notes']?.toString() ?? '';

      _capturedImages = loadedImages;

      sheetLengthManualController.text =
          data['sheetLengthManual']?.toString() ??
              data['sheet_length']?.toString() ??
              data['sheetLength']?.toString() ??
              '';
      sheetWidthManualController.text = data['sheetWidthManual']?.toString() ??
          data['sheet_width']?.toString() ??
          data['sheetWidth']?.toString() ??
          '';
      formNumberController.text = data['formNumber']?.toString() ??
          data['form_number']?.toString() ??
          '';
      numberOfBoxesController.text = data['numberOfBoxes']?.toString() ??
          data['number_of_boxes']?.toString() ??
          '';
      isOverFlap = data['isOverFlap'] ?? false;
      isFlap = data['isFlap'] ?? true;
      isOneFlap = data['isOneFlap'] ?? false;
      isTwoFlap = data['isTwoFlap'] ?? true;
      addTwoMm = data['addTwoMm'] ?? false;
      isFullSize = data['isFullSize'] ?? true;
      isQuarterSize = data['isQuarterSize'] ?? false;
      isQuarterWidth = data['isQuarterWidth'] ?? true;
      sheetLengthResult = data['sheetLengthResult'] ?? "";
      sheetWidthResult = data['sheetWidthResult'] ?? "";
      productionWidth1 = data['productionWidth1'] ?? "";
      productionHeight = data['productionHeight'] ?? "";
      productionWidth2 = data['productionWidth2'] ?? "";
    });
  }

  // دالة المرفقات: تدعم الكاميرا والاستوديو في الموبايل، و FilePicker في الديسكتوب
  // يتم ضغط/تصغير الصور الملتقطة فوراً ثم نسخها للتخزين الدائم باسم فريد
  // (حتى لا تفقد عند إغلاق التطبيق أو تنظيف الكاش، ولتفادي OOM أثناء الالتقاط أو الحفظ)
  static const double _pickerMaxWidth = 1600;
  static const double _pickerMaxHeight = 1600;
  static const int _pickerImageQuality = 80;

  Future<String?> _persistPickedImage(File pickedFile) async {
    try {
      if (!await pickedFile.exists()) return null;
      return await saveImagePermanently(pickedFile);
    } catch (e, stackTrace) {
      debugPrint(
        '⚠️ فشل نسخ الصورة الملتقطة إلى التخزين الدائم: $e\n$stackTrace',
      );
      return null;
    }
  }

  Future<void> _pickImages([ImageSource? source]) async {
    if (_isProcessing) return;
    setState(() => _isProcessing = true);
    try {
      final List<File> pickedFiles = [];

      if (!kIsWeb && (Platform.isAndroid || Platform.isIOS)) {
        final ImagePicker picker = ImagePicker();
        if (source == ImageSource.gallery) {
          final List<XFile> images = await picker.pickMultiImage(
            maxWidth: _pickerMaxWidth,
            maxHeight: _pickerMaxHeight,
            imageQuality: _pickerImageQuality,
          );
          for (final img in images) {
            pickedFiles.add(File(img.path));
          }
        } else if (source == ImageSource.camera) {
          final XFile? image = await picker.pickImage(
            source: ImageSource.camera,
            maxWidth: _pickerMaxWidth,
            maxHeight: _pickerMaxHeight,
            imageQuality: _pickerImageQuality,
          );
          if (image != null) {
            pickedFiles.add(File(image.path));
          }
        } else {
          final List<XFile> images = await picker.pickMultiImage(
            maxWidth: _pickerMaxWidth,
            maxHeight: _pickerMaxHeight,
            imageQuality: _pickerImageQuality,
          );
          for (final img in images) {
            pickedFiles.add(File(img.path));
          }
        }
      } else {
        final FilePickerResult? result = await FilePicker.platform.pickFiles(
          type: FileType.image,
          allowMultiple: true,
        );

        if (result != null) {
          for (final file in result.files) {
            if (file.path != null) {
              pickedFiles.add(File(file.path!));
            }
          }
        }
      }

      // نعالج الصور واحدة تلو الأخرى (نسخ متسلسل) وليس دفعة واحدة في الذاكرة
      final List<File> persistedImages = [];
      for (final pickedFile in pickedFiles) {
        final permanentPath = await _persistPickedImage(pickedFile);
        if (permanentPath != null) {
          persistedImages.add(File(permanentPath));
        }
      }

      if (persistedImages.isNotEmpty && mounted) {
        setState(() => _capturedImages.addAll(persistedImages));
        debugPrint(
            '📂 تم إضافة ${persistedImages.length} صورة إلى التخزين الدائم — سيتم رفعها عند الحفظ');
      }
    } catch (e, stackTrace) {
      debugPrint('Error picking files: $e\n$stackTrace');
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  Future<void> _replaceImage(int index) async {
    if (_isProcessing) return;
    if (index < 0 || index >= _capturedImages.length) return;

    final ImageSource? source = await _showImageSourceDialog();
    if (source == null) return;

    if (mounted) setState(() => _isProcessing = true);
    try {
      File? pickedFile;
      if (!kIsWeb && (Platform.isAndroid || Platform.isIOS)) {
        final ImagePicker picker = ImagePicker();
        final XFile? image = await picker.pickImage(
          source: source,
          maxWidth: _pickerMaxWidth,
          maxHeight: _pickerMaxHeight,
          imageQuality: _pickerImageQuality,
        );
        if (image != null) pickedFile = File(image.path);
      } else {
        // Desktop/Web: Use file picker (source is ignored, always gallery)
        final FilePickerResult? result = await FilePicker.platform.pickFiles(
          type: FileType.image,
          allowMultiple: false,
        );
        if (result != null &&
            result.files.isNotEmpty &&
            result.files.first.path != null) {
          pickedFile = File(result.files.first.path!);
        }
      }

      if (pickedFile == null) return;

      // ننسخ الصورة الجديدة للتخزين الدائم باسم فريد قبل تحديث القائمة
      final permanentPath = await _persistPickedImage(pickedFile);
      if (permanentPath == null || !mounted) return;

      if (index >= _capturedImages.length) return;
      final oldImage = _capturedImages[index];
      final isOldRemote = oldImage is String && oldImage.startsWith('http');
      final isOldExistingLocal = oldImage is File &&
          _existingImageReferencesByPath
              .containsKey(localImagePathKey(oldImage.path));
      if (isOldRemote || isOldExistingLocal) {
        _pendingImageDeletions.add(oldImage);
      }

      setState(() => _capturedImages[index] = File(permanentPath));
      debugPrint(
        '🔄 تم استبدال الصورة رقم $index بصورة جديدة: $permanentPath',
      );
    } catch (e, stackTrace) {
      debugPrint('Error replacing image: $e\n$stackTrace');
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  Future<ImageSource?> _showImageSourceDialog() async {
    final isMobile = !kIsWeb && (Platform.isAndroid || Platform.isIOS);
    return showDialog<ImageSource>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('اختر مصدر الصورة'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.photo_library, color: Colors.blue),
              title: Text(isMobile ? 'الاستوديو' : 'ملفات الجهاز'),
              subtitle: Text(isMobile
                  ? 'اختيار صورة من المعرض/الجهاز'
                  : 'اختيار صورة من ملفات الجهاز'),
              onTap: () => Navigator.pop(ctx, ImageSource.gallery),
            ),
            if (isMobile)
              ListTile(
                leading: const Icon(Icons.camera_alt, color: Colors.green),
                title: const Text('الكاميرا'),
                subtitle: const Text('التقاط صورة جديدة مباشرة'),
                onTap: () => Navigator.pop(ctx, ImageSource.camera),
              ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('إلغاء'),
          ),
        ],
      ),
    );
  }

  // ignore: unused_element — محجوب مؤقتاً مع واجهة العميل المبسطة
  void _calculateSheet() {
    if (_processType != "تفصيل" || isAddingClientOnly) return;
    double L = double.tryParse(lengthController.text) ?? 0.0;
    double W = double.tryParse(widthController.text) ?? 0.0;
    double H = double.tryParse(heightController.text) ?? 0.0;
    double sL = 0.0;
    double sW = 0.0;

    if (isFullSize) {
      sL = ((L + W) * 2) + 4;
    } else if (isQuarterSize) {
      sL = isQuarterWidth ? W + 4 : L + 4;
    } else {
      sL = L + W + 4;
    }

    if (isOverFlap && isTwoFlap) {
      sW = addTwoMm ? H + (W * 2) + 0.4 : H + (W * 2);
    } else if (isOverFlap && isOneFlap) {
      sW = addTwoMm ? H + W + 0.2 : H + W;
    } else if (isFlap && isTwoFlap) {
      sW = addTwoMm ? H + W + 0.4 : H + W;
    } else if (isFlap && isOneFlap) {
      sW = addTwoMm ? H + (W / 2) + 0.2 : H + (W / 2);
    }

    productionHeight = H.toStringAsFixed(2);
    if (isOverFlap && isTwoFlap) {
      productionWidth1 =
          addTwoMm ? (W + 0.2).toStringAsFixed(2) : W.toStringAsFixed(2);
      productionWidth2 = productionWidth1;
    } else if (isOverFlap && isOneFlap) {
      productionWidth1 = ".....";
      productionWidth2 =
          addTwoMm ? (W + 0.2).toStringAsFixed(2) : W.toStringAsFixed(2);
    } else if (isFlap && isTwoFlap) {
      productionWidth1 = addTwoMm
          ? ((W / 2) + 0.2).toStringAsFixed(2)
          : (W / 2).toStringAsFixed(2);
      productionWidth2 = productionWidth1;
    } else if (isFlap && isOneFlap) {
      productionWidth1 = ".....";
      productionWidth2 = addTwoMm
          ? ((W / 2) + 0.2).toStringAsFixed(2)
          : (W / 2).toStringAsFixed(2);
    } else {
      productionWidth1 = productionWidth2 = ".....";
    }

    setState(() {
      sheetLengthResult = "طول الشيت: ${sL.toStringAsFixed(2)} سم";
      sheetWidthResult = "عرض الشيت: ${sW.toStringAsFixed(2)} سم";
    });
  }

  // خاصية لتحديد ما إذا كنا في وضع "إضافة/تعديل عميل" فقط (حقلين فقط)
  bool get isAddingClientOnly =>
      widget.isClientOnlyMode ||
      (widget.clientName == null &&
          widget.existingData == null &&
          widget.existingDataKey == null);

  @override
  void dispose() {
    clientNameController.dispose();
    productNameController.dispose();
    productCodeController.dispose();
    lengthController.dispose();
    widthController.dispose();
    heightController.dispose();
    sheetLengthManualController.dispose();
    sheetWidthManualController.dispose();
    formNumberController.dispose();
    numberOfBoxesController.dispose();
    notesController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bool isEditingItem =
        widget.existingDataKey != null && !widget.isClientOnlyMode;
    final bool isLockedMode = isEditingItem ||
        (!widget.isClientOnlyMode &&
            widget.clientName != null &&
            widget.existingDataKey == null);

    return Scaffold(
      appBar: AppBar(
        title: Text(widget.isClientOnlyMode
            ? "تعديل بيانات العميل"
            : widget.existingDataKey != null
                ? "تعديل الصنف"
                : isAddingClientOnly
                    ? "إضافة عميل جديد"
                    : "إضافة صنف"),
        centerTitle: true,
        actions: [
          if (_isProcessing)
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 16),
              child: SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(
                    strokeWidth: 2, color: Colors.white),
              ),
            )
          else
            IconButton(
                icon: const Icon(Icons.check_circle), onPressed: _saveSheetSize)
        ],
      ),
      resizeToAvoidBottomInset: false, // منع الفراغ الأبيض عند ظهور الكيبورد
      body: GestureDetector(
        onTap: () => FocusScope.of(context).unfocus(),
        child: Directionality(
          textDirection: TextDirection.rtl,
          child: Center(
            child: Container(
              margin:
                  const EdgeInsets.symmetric(vertical: 24.0, horizontal: 16.0),
              decoration: BoxDecoration(
                color: Theme.of(context).brightness == Brightness.dark
                    ? const Color(0xFF1E293B)
                    : Theme.of(context)
                        .colorScheme
                        .surfaceContainerHighest
                        .withValues(alpha: 0.3),
                borderRadius: BorderRadius.circular(24.0),
              ),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 600),
                child: SingleChildScrollView(
                  padding: EdgeInsets.fromLTRB(
                    16,
                    16,
                    16,
                    16 + MediaQuery.of(context).viewInsets.bottom,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      // --- نموذج الحقول الأساسية ---
                      Material(
                        color: Colors.transparent,
                        child: SheetSizeForm(
                          clientNameController: clientNameController,
                          productNameController: productNameController,
                          productCodeController: productCodeController,
                          lengthController: lengthController,
                          widthController: widthController,
                          heightController: heightController,
                          sheetLengthManualController:
                              sheetLengthManualController,
                          sheetWidthManualController:
                              sheetWidthManualController,
                          formNumberController: formNumberController,
                          numberOfBoxesController: numberOfBoxesController,
                          onImportForm: _showImportFormDialog,
                          cuttingType: _cuttingType,
                          onCuttingTypeChanged: (v) =>
                              setState(() => _cuttingType = v ?? 'دوبل'),
                          processType: _processType,
                          onProcessTypeChanged: (v) =>
                              setState(() => _processType = v),
                          isSheet: isSheet,
                          onSheetChanged: (v) {
                            setState(() {
                              isSheet = v ?? false;
                              if (isSheet) {
                                heightController.text = "0";
                              }
                            });
                          },
                          clientNameEnabled: !isLockedMode,
                          clientNameLocked: isLockedMode,
                          isAddingClientOnly: isAddingClientOnly,
                          productState: _productState,
                          onProductStateChanged: (v) =>
                              setState(() => _productState = v),
                          notesController: notesController,
                        ),
                      ),

                      const SizedBox(height: 16),

                      // في وضع إضافة عميل فقط، لا نعرض بقية الأقسام (كاميرا، خيارات، إلخ)
                      if (!isAddingClientOnly) ...[
                        // --- مرفقات سطح المكتب والموبايل ---
                        DesktopImagePicker(
                          isProcessing: _isProcessing,
                          capturedImages: _capturedImages,
                          onPickDesktop: () => _pickImages(),
                          onPickCamera: () => _pickImages(ImageSource.camera),
                          onPickGallery: () => _pickImages(ImageSource.gallery),
                          onRemoveImage: (index) {
                            final removedImage = _capturedImages[index];
                            UIUtils.showDeleteConfirmation(
                              context: context,
                              title: "حذف الصورة",
                              content: "هل أنت متأكد من حذف هذه الصورة؟",
                              onConfirm: () {
                                final messenger = ScaffoldMessenger.of(context);
                                setState(() {
                                  _capturedImages.removeAt(index);
                                  _pendingImageDeletions.add(removedImage);
                                });

                                messenger.clearSnackBars();
                                UIUtils.showUndoSnackBar(
                                  context: context,
                                  message: "تم حذف الصورة",
                                  onUndo: () {
                                    messenger.clearSnackBars();
                                    setState(() {
                                      _capturedImages.insert(
                                          index, removedImage);
                                      _pendingImageDeletions
                                          .remove(removedImage);
                                    });
                                  },
                                );
                              },
                            );
                          },
                          onReplaceImage: (index) => _replaceImage(index),
                        ),

                        const SizedBox(height: 16),

                        // --- خيارات التفصيل (مرئية فقط عند نوع "تفصيل") ---
                        if (_processType == 'تفصيل') ...[
                          SheetSizeCheckboxes(
                            isOverFlap: isOverFlap,
                            isFlap: isFlap,
                            isOneFlap: isOneFlap,
                            isTwoFlap: isTwoFlap,
                            addTwoMm: addTwoMm,
                            isFullSize: isFullSize,
                            isQuarterSize: isQuarterSize,
                            isQuarterWidth: isQuarterWidth,
                            onOverFlapChanged: (v) => setState(() {
                              isOverFlap = v!;
                              isFlap = !v;
                            }),
                            onFlapChanged: (v) => setState(() {
                              isFlap = v!;
                              isOverFlap = !v;
                            }),
                            onOneFlapChanged: (v) => setState(() {
                              isOneFlap = v!;
                              isTwoFlap = !v;
                            }),
                            onTwoFlapChanged: (v) => setState(() {
                              isTwoFlap = v!;
                              isOneFlap = !v;
                            }),
                            onAddTwoMmChanged: (v) =>
                                setState(() => addTwoMm = v ?? false),
                            onFullSizeChanged: (v) => setState(() {
                              isFullSize = v!;
                              isQuarterSize = false;
                            }),
                            onQuarterSizeChanged: (v) => setState(() {
                              isQuarterSize = v ?? false;
                              isFullSize = false;
                            }),
                            onQuarterWidthChanged: (v) =>
                                setState(() => isQuarterWidth = v!),
                          ),

                          const SizedBox(height: 12),

                          // --- زر الحساب (يأتي من ويدجت منفصل) ---
                          SheetSizeButtons(
                            onCalculate: _calculateSheet,
                            onSave: _saveSheetSize,
                          ),

                          const SizedBox(height: 12),

                          // --- نتائج الحساب ---
                          if (sheetLengthResult.isNotEmpty)
                            SheetSizeCalculations(
                              sheetLengthResult: sheetLengthResult,
                              sheetWidthResult: sheetWidthResult,
                            ),

                          const SizedBox(height: 12),

                          // --- جدول مقاسات الإنتاج ---
                          if (productionWidth1.isNotEmpty)
                            SheetSizeProductionTable(
                              productionWidth1: productionWidth1,
                              productionHeight: productionHeight,
                              productionWidth2: productionWidth2,
                            ),
                        ],
                      ],

                      const SizedBox(height: 40),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  void _showImportFormDialog() {
    if (!Hive.isBoxOpen('die_cutting_forms')) return;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (context) {
        return DraggableScrollableSheet(
          initialChildSize: 0.6,
          minChildSize: 0.4,
          maxChildSize: 0.9,
          expand: false,
          builder: (context, scrollController) {
            final box = Hive.box<DieCuttingForm>('die_cutting_forms');
            final forms = box.values.toList();

            return StatefulBuilder(
              builder: (context, setStateSB) {
                String searchQuery = "";
                return Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.all(16.0),
                      child: TextField(
                        decoration: const InputDecoration(
                          labelText: 'ابحث برقم الفورمة',
                          prefixIcon: Icon(Icons.search),
                          border: OutlineInputBorder(),
                        ),
                        onChanged: (val) {
                          setStateSB(() {
                            searchQuery = val.toLowerCase();
                          });
                        },
                      ),
                    ),
                    Expanded(
                      child: forms.isEmpty
                          ? const Center(
                              child: Text("لا توجد قوالب تكسير محفوظة"))
                          : ListView.builder(
                              controller: scrollController,
                              itemCount: forms.length,
                              itemBuilder: (context, index) {
                                final form = forms[index];
                                if (searchQuery.isNotEmpty &&
                                    !form.formNumber
                                        .toLowerCase()
                                        .contains(searchQuery)) {
                                  return const SizedBox.shrink();
                                }
                                return ListTile(
                                  title: Text('رقم الفورمة: ${form.formNumber}',
                                      style: const TextStyle(
                                          fontWeight: FontWeight.bold)),
                                  subtitle: Text(
                                      'المقاس: ${form.length}×${form.width}×${form.height} | مقاس الشيت: ${form.sheetLength}×${form.sheetWidth} | عدد العلب: ${form.numberOfBoxes.toStringAsFixed(0)}'),
                                  onTap: () {
                                    Navigator.pop(context);
                                    setState(() {
                                      formNumberController.text =
                                          form.formNumber;
                                      lengthController.text =
                                          form.length.toString();
                                      widthController.text =
                                          form.width.toString();
                                      if (!form.isSheet) {
                                        heightController.text =
                                            form.height.toString();
                                      } else {
                                        heightController.text = "0";
                                      }
                                      sheetLengthManualController.text =
                                          form.sheetLength.toString();
                                      sheetWidthManualController.text =
                                          form.sheetWidth.toString();
                                      numberOfBoxesController.text =
                                          form.numberOfBoxes.toString();
                                      isSheet = form.isSheet;
                                    });
                                  },
                                );
                              },
                            ),
                    ),
                  ],
                );
              },
            );
          },
        );
      },
    );
  }
}
