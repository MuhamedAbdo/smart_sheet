import 'dart:io';
import 'package:flutter/material.dart';
import 'package:file_picker/file_picker.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';
import 'package:flutter/foundation.dart';
import '../../models/maintenance_record_model.dart';
import '../../services/storage_service.dart';
import '../../utils/ui_utils.dart';
import 'package:smart_sheet/widgets/desktop_image_picker.dart';

class MaintenanceForm extends StatefulWidget {
  final MaintenanceRecord? existing;
  final Function(MaintenanceRecord record) onSave;

  const MaintenanceForm({
    super.key,
    this.existing,
    required this.onSave,
  });

  @override
  State<MaintenanceForm> createState() => _MaintenanceFormState();
}

class _MaintenanceFormState extends State<MaintenanceForm> {
  late TextEditingController issueDateController;
  late TextEditingController machineController;
  late TextEditingController issueDescController;
  late TextEditingController reportDateController;
  late TextEditingController reportedToTechnicianController;
  late TextEditingController actionController;
  late TextEditingController actionDateController;
  late TextEditingController repairedByController;
  late TextEditingController notesController;

  bool isFixed = false;
  String repairLocation = 'في المصنع';
  List<String> _imagePaths = [];
  bool _isUploading = false;
  bool _isProcessing = false;

  @override
  void initState() {
    super.initState();
    _initializeControllers();
  }

  @override
  void dispose() {
    _disposeControllers();
    super.dispose();
  }

  void _initializeControllers() {
    final e = widget.existing;
    issueDateController = TextEditingController(text: e?.issueDate ?? _today());
    machineController = TextEditingController(text: e?.machine ?? '');
    issueDescController =
        TextEditingController(text: e?.issueDescription ?? '');
    reportDateController =
        TextEditingController(text: e?.reportDate ?? _today());
    reportedToTechnicianController =
        TextEditingController(text: e?.reportedToTechnician ?? '');
    actionController = TextEditingController(text: e?.actionTaken ?? '');
    actionDateController =
        TextEditingController(text: e?.actionDate ?? _today());
    repairedByController = TextEditingController(text: e?.repairedBy ?? '');
    notesController = TextEditingController(text: e?.notes ?? '');

    isFixed = e?.isFixed ?? false;
    repairLocation = e?.repairLocation ?? 'في المصنع';

    if (e?.imagePaths != null) {
      _imagePaths = List<String>.from(e!.imagePaths);
    }
  }

  void _disposeControllers() {
    issueDateController.dispose();
    machineController.dispose();
    issueDescController.dispose();
    reportDateController.dispose();
    reportedToTechnicianController.dispose();
    actionController.dispose();
    actionDateController.dispose();
    repairedByController.dispose();
    notesController.dispose();
  }

  String _today() => DateTime.now().toString().split(' ')[0];

  Future<void> _pickImages([ImageSource? source]) async {
    setState(() => _isProcessing = true);
    try {
      final appDir = await getApplicationDocumentsDirectory();
      final imageDir = Directory('${appDir.path}/images');
      if (!await imageDir.exists()) {
        await imageDir.create(recursive: true);
      }

      if (!kIsWeb && Platform.isAndroid && source != null) {
        final ImagePicker picker = ImagePicker();
        if (source == ImageSource.gallery) {
          final List<XFile> images = await picker.pickMultiImage();
          if (images.isNotEmpty) {
            for (var img in images) {
              final String fileName =
                  'IMG_${DateTime.now().millisecondsSinceEpoch}_${img.name}';
              final targetPath = '${imageDir.path}/$fileName';
              final savedFile = await File(img.path).copy(targetPath);
              setState(() => _imagePaths.add(savedFile.path));
            }
          }
        } else {
          final XFile? image =
              await picker.pickImage(source: ImageSource.camera);
          if (image != null) {
            final String fileName =
                'IMG_${DateTime.now().millisecondsSinceEpoch}_${image.name}';
            final targetPath = '${imageDir.path}/$fileName';
            final savedFile = await File(image.path).copy(targetPath);
            setState(() => _imagePaths.add(savedFile.path));
          }
        }
      } else {
        FilePickerResult? result = await FilePicker.platform.pickFiles(
          type: FileType.image,
          allowMultiple: true,
        );

        if (result != null) {
          for (var file in result.files) {
            if (file.path != null) {
              final String fileName =
                  'IMG_${DateTime.now().millisecondsSinceEpoch}_${file.name}';
              final targetPath = '${imageDir.path}/$fileName';
              final savedFile = await File(file.path!).copy(targetPath);
              setState(() => _imagePaths.add(savedFile.path));
            }
          }
        }
      }
    } catch (e) {
      debugPrint("Error picking files: $e");
    } finally {
      if (mounted) setState(() => _isProcessing = false);
    }
  }

  Future<void> _replaceImage(int index) async {
    final ImageSource? source = await _showImageSourceDialog();
    if (source == null) {
      if (mounted) setState(() => _isProcessing = false);
      return;
    }

    setState(() => _isProcessing = true);
    try {
      final appDir = await getApplicationDocumentsDirectory();
      final imageDir = Directory('${appDir.path}/images');
      if (!await imageDir.exists()) {
        await imageDir.create(recursive: true);
      }

      String? newPath;
      if (!kIsWeb && (Platform.isAndroid || Platform.isIOS)) {
        final ImagePicker picker = ImagePicker();
        final XFile? image = await picker.pickImage(source: source);
        if (image != null) {
          final String fileName =
              'IMG_${DateTime.now().millisecondsSinceEpoch}_${image.name}';
          final targetPath = '${imageDir.path}/$fileName';
          newPath = (await File(image.path).copy(targetPath)).path;
        }
      } else {
        // Desktop/Web: Use file picker (source is ignored, always gallery)
        final FilePickerResult? result = await FilePicker.platform.pickFiles(
          type: FileType.image,
          allowMultiple: false,
        );
        if (result != null &&
            result.files.isNotEmpty &&
            result.files.first.path != null) {
          final String fileName =
              'IMG_${DateTime.now().millisecondsSinceEpoch}_${result.files.first.name}';
          final targetPath = '${imageDir.path}/$fileName';
          newPath = (await File(result.files.first.path!).copy(targetPath)).path;
        }
      }

      if (newPath != null && mounted) {
        setState(() => _imagePaths[index] = newPath!);
      }
    } catch (e) {
      debugPrint("Error replacing image: $e");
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

  Future<void> _saveRecord() async {
    if (machineController.text.trim().isEmpty) {
      UIUtils.showInfoSnackBar(
        message: "يرجى إدخال اسم الماكينة",
        backgroundColor: Colors.orange,
        icon: Icons.warning_amber_rounded,
      );
      return;
    }

    setState(() => _isUploading = true);

    try {
      // تم التعديل هنا لاستخدام الـ Bucket الموجود في حسابك وهو 'images'
      List<String> finalCloudUrls = await StorageService.uploadMultipleImages(
        _imagePaths,
        'images',
      );

      final record = MaintenanceRecord(
        id: widget.existing?.id,
        machine: machineController.text.trim(),
        isFixed: isFixed,
        issueDate: issueDateController.text,
        reportDate: reportDateController.text,
        actionDate: actionDateController.text,
        issueDescription: issueDescController.text.trim(),
        actionTaken: actionController.text.trim(),
        repairLocation: repairLocation,
        repairedBy: repairedByController.text.trim(),
        reportedToTechnician: reportedToTechnicianController.text.trim(),
        notes:
            notesController.text.isEmpty ? null : notesController.text.trim(),
        imagePaths: finalCloudUrls,
      );

      widget.onSave(record);
    } catch (e) {
      UIUtils.showInfoSnackBar(
        message: "حدث خطأ أثناء الحفظ",
        backgroundColor: Colors.redAccent,
        icon: Icons.error_outline,
      );
    } finally {
      if (mounted) setState(() => _isUploading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Stack(
        children: [
          Scaffold(
            appBar: AppBar(
              title: Text(
                  widget.existing == null ? "إضافة سجل صيانة" : "تعديل السجل"),
              actions: [
                if (!_isUploading)
                  IconButton(
                      onPressed: _saveRecord, icon: const Icon(Icons.check))
              ],
            ),
            body: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 16),
              child: Column(
                children: [
                  _buildTextField(
                      machineController, "اسم الماكينة", Icons.settings),
                  const SizedBox(height: 8),
                  _buildDateField(issueDateController, "تاريخ ظهور العطل"),
                  const SizedBox(height: 8),
                  _buildTextField(
                      issueDescController, "وصف العطل", Icons.warning_amber,
                      maxLines: 2),
                  const SizedBox(height: 8),
                  _buildDateField(reportDateController, "تاريخ التبليغ"),
                  const SizedBox(height: 8),
                  _buildTextField(reportedToTechnicianController,
                      "تم التبليغ إلى", Icons.person),
                  const Divider(height: 32),
                  _buildTextField(
                      actionController, "الإجراء المتخذ", Icons.build),
                  const SizedBox(height: 8),
                  _buildDateField(actionDateController, "تاريخ التنفيذ"),
                  const SizedBox(height: 8),
                  _buildTextField(repairedByController, "تم الإصلاح بواسطة",
                      Icons.engineering),
                  const SizedBox(height: 8),
                  _buildLocationDropdown(),
                  CheckboxListTile(
                    title: const Text("تم الإصلاح بالكامل؟"),
                    value: isFixed,
                    onChanged: (v) => setState(() => isFixed = v ?? false),
                  ),
                  const SizedBox(height: 20),
                  DesktopImagePicker(
                    isProcessing: _isProcessing,
                    capturedImages: _imagePaths
                        .map((p) => p.startsWith('http') ? p : File(p))
                        .toList(),
                    onPickDesktop: () => _pickImages(),
                    onPickCamera: () => _pickImages(ImageSource.camera),
                    onPickGallery: () => _pickImages(ImageSource.gallery),
                    onRemoveImage: (index) =>
                        setState(() => _imagePaths.removeAt(index)),
                    onReplaceImage: (index) => _replaceImage(index),
                  ),
                  const SizedBox(height: 100),
                ],
              ),
            ),
          ),
          if (_isUploading) _buildLoadingOverlay(),
        ],
      ),
    );
  }

  Widget _buildTextField(
      TextEditingController controller, String label, IconData icon,
      {int maxLines = 1}) {
    return TextFormField(
      controller: controller,
      maxLines: maxLines,
      style: const TextStyle(fontSize: 14),
      decoration: InputDecoration(
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 10, vertical: 14),
          labelText: label,
          labelStyle: const TextStyle(fontSize: 13),
          prefixIcon: Icon(icon, size: 20),
          prefixIconConstraints:
              const BoxConstraints(minWidth: 36, minHeight: 36),
          border: const OutlineInputBorder()),
    );
  }

  Widget _buildDateField(TextEditingController controller, String label) {
    return TextFormField(
      controller: controller,
      readOnly: true,
      style: const TextStyle(fontSize: 14),
      decoration: InputDecoration(
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 10, vertical: 14),
          labelText: label,
          labelStyle: const TextStyle(fontSize: 13),
          prefixIcon: const Icon(Icons.calendar_today, size: 20),
          prefixIconConstraints:
              const BoxConstraints(minWidth: 36, minHeight: 36),
          border: const OutlineInputBorder()),
      onTap: () async {
        DateTime? picked = await showDatePicker(
            context: context,
            initialDate: DateTime.now(),
            firstDate: DateTime(2020),
            lastDate: DateTime(2100));
        setState(() => controller.text = picked.toString().split(' ')[0]);
      },
    );
  }

  Widget _buildLocationDropdown() {
    return DropdownButtonFormField<String>(
      initialValue: repairLocation,
      decoration: const InputDecoration(
          contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 14),
          labelText: "مكان الإصلاح",
          labelStyle: TextStyle(fontSize: 13),
          border: OutlineInputBorder()),
      items: ['في المصنع', 'ورشة خارجية']
          .map((l) => DropdownMenuItem(value: l, child: Text(l)))
          .toList(),
      onChanged: (v) => setState(() => repairLocation = v!),
    );
  }

  Widget _buildLoadingOverlay() {
    return Container(
      color: Colors.black54,
      child: const Center(
        child: Card(
          child: Padding(
            padding: EdgeInsets.all(24.0),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                CircularProgressIndicator(),
                SizedBox(height: 16),
                Text("جاري حفظ البيانات ورفع الصور..."),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
