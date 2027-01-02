// lib/widgets/production_report_form.dart

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:smart_sheet/models/flexo_machine.dart';
import 'package:smart_sheet/utils/ui_utils.dart';
import 'package:smart_sheet/utils/worker_utils.dart';
import 'package:smart_sheet/models/day_schedule.dart';
import 'package:smart_sheet/widgets/single_decimal_formatter.dart';

class ColorField {
  final TextEditingController colorController;
  final TextEditingController quantityController;

  ColorField({
    required this.colorController,
    required this.quantityController,
  });
}

class FlexoProductionReportForm extends StatefulWidget {
  final Map<String, dynamic>? initialData;
  final String? reportKey;
  final String? department;
  final void Function(Map<String, dynamic>) onSave;

  const FlexoProductionReportForm({
    super.key,
    this.initialData,
    this.reportKey,
    this.department,
    required this.onSave,
  });

  @override
  State<FlexoProductionReportForm> createState() =>
      _FlexoProductionReportFormState();
}

class _FlexoProductionReportFormState extends State<FlexoProductionReportForm> {
  bool get isProductionLine =>
      (widget.department == 'production_line') ||
      (widget.initialData?['department'] == 'production_line');

  bool get isCrushing =>
      (widget.department == 'crushing') ||
      (widget.initialData?['department'] == 'crushing');

  late TextEditingController dateController;
  late TextEditingController clientNameController;
  late TextEditingController productController;
  late TextEditingController productCodeController;
  late TextEditingController lengthController;
  late TextEditingController widthController;
  late TextEditingController heightController;
  late TextEditingController quantityController;
  late TextEditingController weightController;
  late TextEditingController notesController;
  List<TextEditingController> paperLayerControllers = [];

  // New Fields
  late TextEditingController orderNumberController;
  late TextEditingController startTimeController;
  late TextEditingController endTimeController;
  late TextEditingController formNumberController;
  late TextEditingController lineWasteController;
  late TextEditingController printWasteController;
  late TextEditingController downtimeStartController;
  late TextEditingController downtimeEndController;
  late TextEditingController totalDowntimeController;
  // الماكينة والفني — يُستخدمان فقط للقراءة/الكتابة عند التحميل والحفظ
  // القيمة المختارة من الـ Dropdown
  String? _selectedMachineName;
  String? _selectedTechnicianName;
  String? _selectedShiftName;

  List<ColorField> colors = [];
  final GlobalKey<FormState> _formKey = GlobalKey<FormState>();
  bool _isSaving = false;
  bool isSheet = false;
  List<String> selectedCrewMembers = [];
  String _productState = 'مطبوع';

  @override
  void initState() {
    super.initState();
    _initializeControllers();
  }

  void _initializeControllers() {
    dateController = TextEditingController();
    clientNameController = TextEditingController();
    productController = TextEditingController();
    productCodeController = TextEditingController();
    lengthController = TextEditingController();
    widthController = TextEditingController();
    heightController = TextEditingController();
    quantityController = TextEditingController();
    weightController = TextEditingController();
    notesController = TextEditingController();

    orderNumberController = TextEditingController();
    startTimeController = TextEditingController();
    endTimeController = TextEditingController();
    formNumberController = TextEditingController();
    lineWasteController = TextEditingController();
    printWasteController = TextEditingController();
    downtimeStartController = TextEditingController();
    downtimeEndController = TextEditingController();
    totalDowntimeController = TextEditingController();
    // Default values for waste as requested
    lineWasteController.text = "0";
    printWasteController.text = "0";
    paperLayerControllers = [];

    if (widget.initialData != null) {
      _loadInitialData(widget.initialData!);
      // Ensure date is set even if not in initialData
      if (dateController.text.isEmpty) {
        final now = DateTime.now();
        dateController.text =
            "${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}";
      }
    } else {
      final now = DateTime.now();
      dateController.text =
          "${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}";
    }

    if (isProductionLine && paperLayerControllers.isEmpty) {
      paperLayerControllers = [
        TextEditingController(),
        TextEditingController(),
        TextEditingController(),
      ];
    }
  }

  void _loadInitialData(Map<String, dynamic> data) {
    dateController.text = data['date']?.toString() ?? '';
    clientNameController.text = data['clientName']?.toString() ??
        data['client_name']?.toString() ??
        data['client']?.toString() ??
        '';
    productController.text = data['product']?.toString() ??
        data['productName']?.toString() ??
        data['product_name']?.toString() ??
        data['item_name']?.toString() ??
        '';
    productCodeController.text = data['productCode']?.toString() ??
        data['product_code']?.toString() ??
        data['item_code']?.toString() ??
        '';
    isSheet = data['isSheet'] ?? false;

    final dimensions = Map<String, dynamic>.from(data['dimensions'] ?? {});
    lengthController.text =
        dimensions['length']?.toString() ?? data['length']?.toString() ?? '';
    widthController.text =
        dimensions['width']?.toString() ?? data['width']?.toString() ?? '';
    heightController.text =
        dimensions['height']?.toString() ?? data['height']?.toString() ?? '';

    quantityController.text = data['quantity']?.toString() ?? '';
    weightController.text =
        data['weight']?.toString() ?? dimensions['weight']?.toString() ?? '';
    notesController.text = data['notes']?.toString() ?? '';
    _productState = data['productState']?.toString() ??
        data['product_state']?.toString() ??
        (dimensions['product_state']?.toString() ??
            dimensions['productState']?.toString()) ??
        'مطبوع';

    orderNumberController.text = data['orderNumber']?.toString() ??
        data['order_number']?.toString() ??
        '';
    formNumberController.text =
        data['formNumber']?.toString() ?? data['form_number']?.toString() ?? '';
    startTimeController.text =
        data['startTime']?.toString() ?? data['start_time']?.toString() ?? '';
    endTimeController.text =
        data['endTime']?.toString() ?? data['end_time']?.toString() ?? '';
    lineWasteController.text =
        data['lineWaste']?.toString() ?? data['line_waste']?.toString() ?? '';
    printWasteController.text =
        data['printWaste']?.toString() ?? data['print_waste']?.toString() ?? '';
    downtimeStartController.text = data['downtimeStart']?.toString() ??
        data['downtime_start']?.toString() ??
        '';
    downtimeEndController.text = data['downtimeEnd']?.toString() ??
        data['downtime_end']?.toString() ??
        '';
    totalDowntimeController.text = data['totalDowntime']?.toString() ?? '0';
    _selectedMachineName =
        data['machineName']?.toString() ?? data['machine_name']?.toString();
    if (_selectedMachineName != null && _selectedMachineName!.isEmpty) {
      _selectedMachineName = null;
    }
    _selectedTechnicianName = data['technicianName']?.toString() ??
        data['technician_name']?.toString();
    if (_selectedTechnicianName != null && _selectedTechnicianName!.isEmpty) {
      _selectedTechnicianName = null;
    }
    _selectedShiftName = data['shiftName']?.toString() ??
        data['shift_name']?.toString() ??
        data['shift']?.toString();
    if (_selectedShiftName != null && _selectedShiftName!.isEmpty) {
      _selectedShiftName = null;
    }

    if (data['crewMembers'] is List) {
      selectedCrewMembers = List<String>.from(data['crewMembers']);
    } else if (data['crew_members'] is List) {
      selectedCrewMembers = List<String>.from(data['crew_members']);
    }

    paperLayerControllers.clear();
    final pLayers = data['paperLayers'] ??
        data['paper_layers'] ??
        dimensions['paperLayers'] ??
        dimensions['paper_layers'];
    if (pLayers is List && pLayers.isNotEmpty) {
      for (var layer in pLayers) {
        final str = layer.toString().trim();
        paperLayerControllers.add(TextEditingController(text: str));
      }
    }

    colors.clear();
    if (data['colors'] is List) {
      for (var c in data['colors']) {
        colors.add(ColorField(
          colorController: TextEditingController(text: c['color']?.toString()),
          quantityController:
              TextEditingController(text: c['quantity']?.toString()),
        ));
      }
    }
  }

  Future<void> _saveReport() async {
    if (!_formKey.currentState!.validate()) return;

    setState(() => _isSaving = true);

    try {
      final wVal = safeDouble(weightController.text.trim());
      final layersVal = paperLayerControllers
          .map((c) => c.text.trim())
          .where((t) => t.isNotEmpty)
          .toList();

      final report = {
        'date': dateController.text,
        'clientName': clientNameController.text.trim(),
        'product': productController.text.trim(),
        'productCode': productCodeController.text.trim(),
        'dimensions': {
          'length': lengthController.text.trim(),
          'width': widthController.text.trim(),
          'height': isSheet ? "0" : heightController.text.trim(),
          'weight': wVal,
          'paperLayers': layersVal,
          'form_number': formNumberController.text.trim(),
          'product_state': _productState,
          'productState': _productState,
        },
        'isSheet': isSheet,
        if (!isCrushing)
          'colors': isProductionLine
              ? []
              : colors
                  .map((c) => {
                        'color': c.colorController.text.trim(),
                        'quantity': safeDouble(c.quantityController.text),
                      })
                  .toList(),
        'quantity': int.tryParse(quantityController.text) ?? 0,
        'weight': wVal,
        'paperLayers': layersVal,
        'paper_layers': layersVal,
        'department':
            widget.department ?? widget.initialData?['department'] ?? 'flexo',
        'shift': widget.initialData?['shift'],
        'shiftName': _selectedShiftName,
        'shift_name': _selectedShiftName,
        'notes': notesController.text.trim(),
        'productState': _productState,
        'product_state': _productState,
        'orderNumber': orderNumberController.text.trim(),
        'formNumber': formNumberController.text.trim(),
        'form_number': formNumberController.text.trim(),
        'startTime': startTimeController.text.trim(),
        'endTime': endTimeController.text.trim(),
        'lineWaste': int.tryParse(lineWasteController.text) ?? 0,
        'printWaste': (isProductionLine || isCrushing)
            ? 0
            : (int.tryParse(printWasteController.text) ?? 0),
        'downtimeStart': downtimeStartController.text.trim(),
        'downtimeEnd': downtimeEndController.text.trim(),
        'totalDowntime': int.tryParse(totalDowntimeController.text) ?? 0,
        'machineName': _selectedMachineName ?? '',
        'technicianName': _selectedTechnicianName ?? '',
        'crewMembers':
            selectedCrewMembers.isNotEmpty ? selectedCrewMembers : null,
        'crew_members':
            selectedCrewMembers.isNotEmpty ? selectedCrewMembers : null,
      };

      widget.onSave(report);
    } catch (e) {
      UIUtils.showInfoSnackBar(
        message: "حدث خطأ أثناء الحفظ",
        backgroundColor: Colors.redAccent,
        icon: Icons.error_outline,
      );
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  @override
  void dispose() {
    dateController.dispose();
    clientNameController.dispose();
    productController.dispose();
    productCodeController.dispose();
    lengthController.dispose();
    widthController.dispose();
    heightController.dispose();
    quantityController.dispose();
    weightController.dispose();
    notesController.dispose();
    orderNumberController.dispose();
    formNumberController.dispose();
    startTimeController.dispose();
    endTimeController.dispose();
    lineWasteController.dispose();
    printWasteController.dispose();
    downtimeStartController.dispose();
    downtimeEndController.dispose();
    totalDowntimeController.dispose();
    for (var c in colors) {
      c.colorController.dispose();
      c.quantityController.dispose();
    }
    for (var c in paperLayerControllers) {
      c.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    return Directionality(
      textDirection: TextDirection.rtl,
      child: Stack(
        children: [
          Scaffold(
            resizeToAvoidBottomInset: true,
            backgroundColor:
                isDark ? const Color(0xFF0F172A) : theme.colorScheme.surface,
            appBar: AppBar(
              title: Text(widget.reportKey == null
                  ? "🆕 إضافة تقرير إنتاج"
                  : "✏️ تعديل تقرير إنتاج"),
              backgroundColor:
                  isDark ? const Color(0xFF1E293B) : theme.colorScheme.primary,
              foregroundColor: Colors.white,
              centerTitle: true,
              shape: const RoundedRectangleBorder(
                  borderRadius:
                      BorderRadius.vertical(bottom: Radius.circular(16))),
            ),
            body: Center(
              child: Container(
                margin: const EdgeInsets.symmetric(
                    vertical: 16.0, horizontal: 16.0),
                decoration: BoxDecoration(
                  color: isDark
                      ? const Color(0xFF1E293B)
                      : theme.colorScheme.surfaceContainerHighest
                          .withValues(alpha: 0.3),
                  borderRadius: BorderRadius.circular(24.0),
                ),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 600),
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 16.0, vertical: 24.0),
                    child: Form(
                      key: _formKey,
                      child: Column(
                        children: [
                          Row(
                            children: [
                              Expanded(
                                flex: 1,
                                child: _buildTextField(
                                    dateController, "📅 التاريخ",
                                    readOnly: true, onTap: _selectDate),
                              ),
                              const SizedBox(width: 4),
                              Expanded(
                                flex: 1,
                                child: _buildShiftDropdown(),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          Row(
                            children: [
                              Expanded(
                                  child: _buildTextField(
                                      clientNameController, "👤 اسم العميل")),
                              const SizedBox(width: 4),
                              Expanded(
                                  child: _buildTextField(orderNumberController,
                                      "🔢 رقم أمر التشغيل",
                                      icon: Icons.numbers,
                                      isRequired: false,
                                      keyboardType: TextInputType.number)),
                            ],
                          ),
                          const SizedBox(height: 8),
                          if (isCrushing) ...[
                            _buildTextField(
                                formNumberController, "📄 رقم الفورمة",
                                icon: Icons.confirmation_number,
                                isRequired: false,
                                keyboardType: TextInputType.number),
                            const SizedBox(height: 8),
                          ],
                          Row(
                            children: [
                              Expanded(
                                child: _buildTextField(
                                    startTimeController, "🕒 وقت البداية",
                                    icon: Icons.access_time,
                                    readOnly: true,
                                    onTap: () =>
                                        _selectTime(startTimeController),
                                    isRequired: false),
                              ),
                              const SizedBox(width: 4),
                              Expanded(
                                child: _buildTextField(
                                    endTimeController, "🕒 وقت النهاية",
                                    icon: Icons.access_time,
                                    readOnly: true,
                                    onTap: () => _selectTime(endTimeController),
                                    isRequired: false),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          Row(
                            children: [
                              Expanded(
                                  flex: 1,
                                  child: _buildTextField(
                                      productController, "📦 الصنف")),
                              const SizedBox(width: 4),
                              Expanded(
                                  flex: 1,
                                  child: _buildTextField(
                                      productCodeController, "كود الصنف",
                                      icon: Icons.qr_code,
                                      keyboardType: TextInputType.number)),
                            ],
                          ),
                          const SizedBox(height: 8),
                          _buildMachineAndTechRow(),
                          if (isCrushing || isProductionLine) ...[
                            const SizedBox(height: 8),
                            _buildCrewMembersSelector(),
                          ],
                          const SizedBox(height: 8),
                          Row(
                            children: [
                              Expanded(
                                  child: _buildTextField(
                                      lengthController, "📏 طول",
                                      keyboardType:
                                          const TextInputType.numberWithOptions(
                                              decimal: true),
                                      inputFormatters: const [
                                    SingleDecimalFormatter()
                                  ])),
                              const SizedBox(width: 4),
                              Expanded(
                                  child: _buildTextField(
                                      widthController, "📏 عرض",
                                      keyboardType:
                                          const TextInputType.numberWithOptions(
                                              decimal: true),
                                      inputFormatters: const [
                                    SingleDecimalFormatter()
                                  ])),
                              if (!isSheet) ...[
                                const SizedBox(width: 4),
                                Expanded(
                                    child: _buildTextField(
                                        heightController, "📏 ارتفاع",
                                        keyboardType: const TextInputType
                                            .numberWithOptions(decimal: true),
                                        inputFormatters: const [
                                      SingleDecimalFormatter()
                                    ])),
                              ],
                            ],
                          ),
                          const SizedBox(height: 20),
                          if (isProductionLine)
                            _buildPaperLayersSection()
                          else if (!isCrushing)
                            _buildColorsSection(),
                          const SizedBox(height: 8),
                          _buildTextField(quantityController, "🔢 عدد الشيتات",
                              keyboardType: TextInputType.number),
                          const SizedBox(height: 8),
                          if (isProductionLine || isCrushing) ...[
                            if (isProductionLine) ...[
                              _buildTextField(
                                weightController,
                                "⚖️ الوزن (بالطن)",
                                keyboardType:
                                    const TextInputType.numberWithOptions(
                                        decimal: true),
                                inputFormatters: const [
                                  SingleDecimalFormatter()
                                ],
                                isRequired: false,
                              ),
                              const SizedBox(height: 8),
                            ],
                            _buildTextField(lineWasteController, "📉 الهالك",
                                keyboardType: TextInputType.number,
                                isRequired: false),
                          ] else
                            Row(
                              children: [
                                Expanded(
                                  child: _buildTextField(
                                      lineWasteController, "📉 هالك الإنتاج",
                                      keyboardType: TextInputType.number,
                                      isRequired: false),
                                ),
                                const SizedBox(width: 4),
                                Expanded(
                                  child: _buildTextField(
                                      printWasteController, "📉 هالك الطباعة",
                                      keyboardType: TextInputType.number,
                                      isRequired: false),
                                ),
                              ],
                            ),
                          const SizedBox(height: 8),
                          Row(
                            children: [
                              Expanded(
                                child: _buildTextField(
                                    downtimeStartController, "⏱️ بداية العطل",
                                    icon: Icons.access_time,
                                    readOnly: true,
                                    onTap: () =>
                                        _selectTime(downtimeStartController),
                                    isRequired: false),
                              ),
                              const SizedBox(width: 4),
                              Expanded(
                                child: _buildTextField(
                                    downtimeEndController, "⏱️ نهاية العطل",
                                    icon: Icons.access_time,
                                    readOnly: true,
                                    onTap: () =>
                                        _selectTime(downtimeEndController),
                                    isRequired: false),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          _buildTextField(
                              totalDowntimeController, "⏳ إجمالي دقائق التعطل",
                              icon: Icons.timer_off,
                              keyboardType: TextInputType.number,
                              isRequired: false),
                          const SizedBox(height: 8),
                          Row(
                            children: [
                              const Text("حالة المنتج:",
                                  style:
                                      TextStyle(fontWeight: FontWeight.bold)),
                              const SizedBox(width: 8),
                              ChoiceChip(
                                avatar: const Icon(Icons.crop_square_rounded,
                                    size: 16),
                                label: const Text("سادة"),
                                selected: _productState == "سادة",
                                onSelected: (v) =>
                                    setState(() => _productState = "سادة"),
                              ),
                              const SizedBox(width: 8),
                              ChoiceChip(
                                avatar:
                                    const Icon(Icons.print_rounded, size: 16),
                                label: const Text("مطبوع"),
                                selected: _productState == "مطبوع",
                                onSelected: (v) =>
                                    setState(() => _productState = "مطبوع"),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          _buildTextField(
                              notesController, "📝 ملاحظات (اختياري)",
                              maxLines: 3, isRequired: false),
                          const SizedBox(height: 30),
                          _buildActionButtons(),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          if (_isSaving) const Center(child: CircularProgressIndicator()),
        ],
      ),
    );
  }

  Widget _buildCrewMembersSelector() {
    return InkWell(
      onTap: () async {
        final sortedWorkers =
            WorkerUtils.getSortedWorkers(widget.department ?? 'flexo');

        await showDialog(
          context: context,
          builder: (context) {
            return StatefulBuilder(
              builder: (context, setStateDialog) {
                return AlertDialog(
                  title: const Text('اختر طاقم الماكينة',
                      style: TextStyle(fontFamily: 'Cairo')),
                  content: SizedBox(
                    width: double.maxFinite,
                    child: ListView.builder(
                      shrinkWrap: true,
                      itemCount: sortedWorkers.length,
                      itemBuilder: (context, index) {
                        final worker = sortedWorkers[index];
                        bool showDivider = false;
                        if (index > 0) {
                          final prevWorker = sortedWorkers[index - 1];
                          String normDept = (widget.department == 'crushing')
                              ? 'die_cutting'
                              : (widget.department ?? 'flexo');
                          if (prevWorker.department == normDept &&
                              worker.department != normDept) {
                            showDivider = true;
                          }
                        }

                        final isSelected =
                            selectedCrewMembers.contains(worker.name);
                        final tile = CheckboxListTile(
                          title: Text('${worker.name} (${worker.job})',
                              style: const TextStyle(fontFamily: 'Cairo')),
                          value: isSelected,
                          onChanged: (bool? value) {
                            setStateDialog(() {
                              if (value == true) {
                                selectedCrewMembers.add(worker.name);
                              } else {
                                selectedCrewMembers.remove(worker.name);
                              }
                            });
                          },
                        );

                        if (showDivider) {
                          return Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Divider(thickness: 2),
                              const Padding(
                                padding: EdgeInsets.symmetric(vertical: 8.0),
                                child: Text('باقي أقسام المصنع',
                                    style: TextStyle(
                                        fontWeight: FontWeight.bold,
                                        color: Colors.grey)),
                              ),
                              tile,
                            ],
                          );
                        }
                        return tile;
                      },
                    ),
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(context),
                      child: const Text('موافق',
                          style: TextStyle(fontFamily: 'Cairo')),
                    ),
                  ],
                );
              },
            );
          },
        );
        setState(() {}); // Update UI to reflect selected count
      },
      child: InputDecorator(
        decoration: InputDecoration(
          labelText: 'طاقم الماكينة (اختياري)',
          border: OutlineInputBorder(borderRadius: BorderRadius.circular(16)),
          prefixIcon: const Icon(Icons.group, color: Colors.blueAccent),
        ),
        child: Text(
          selectedCrewMembers.isEmpty
              ? 'اضغط لاختيار الطاقم'
              : 'تم اختيار ${selectedCrewMembers.length} عمال',
          style: const TextStyle(fontSize: 16),
        ),
      ),
    );
  }

  void _addPaperLayer() {
    setState(() {
      paperLayerControllers.add(TextEditingController());
    });
  }

  void _removePaperLayer(int index) {
    if (paperLayerControllers.length > 1) {
      setState(() {
        paperLayerControllers[index].dispose();
        paperLayerControllers.removeAt(index);
      });
    }
  }

  Widget _buildPaperLayersSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const Text("📜 طبقات وأنواع الورق",
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15)),
            TextButton.icon(
              onPressed: _addPaperLayer,
              icon: const Icon(Icons.add, size: 18),
              label: const Text("إضافة طبقة"),
            ),
          ],
        ),
        ...List.generate(paperLayerControllers.length, (index) {
          final label = index == 0
              ? 'الطبقة 1 (الوجه الخارجي)'
              : index == 1
                  ? 'الطبقة 2 (الفلوت)'
                  : 'الطبقة ${index + 1}';
          return Padding(
            padding: const EdgeInsets.only(top: 8.0),
            child: Row(
              children: [
                Expanded(
                  child: _buildTextField(
                    paperLayerControllers[index],
                    label,
                    icon: Icons.layers_outlined,
                    isRequired: false,
                  ),
                ),
                if (paperLayerControllers.length > 1)
                  IconButton(
                    icon: const Icon(Icons.delete, color: Colors.red),
                    onPressed: () => _removePaperLayer(index),
                  ),
              ],
            ),
          );
        }),
      ],
    );
  }

  Widget _buildColorsSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text("🎨 الألوان", style: TextStyle(fontWeight: FontWeight.bold)),
        ...colors.map((c) => Padding(
              padding: const EdgeInsets.only(top: 8.0),
              child: Row(
                children: [
                  Expanded(child: _buildTextField(c.colorController, "اللون")),
                  const SizedBox(width: 4),
                  Expanded(
                      child: _buildTextField(c.quantityController, "الكمية",
                          keyboardType: const TextInputType.numberWithOptions(
                              decimal: true),
                          inputFormatters: const [SingleDecimalFormatter()])),
                  IconButton(
                      icon: const Icon(Icons.delete, color: Colors.red),
                      onPressed: () => setState(() => colors.remove(c))),
                ],
              ),
            )),
        TextButton.icon(
            onPressed: () => setState(() => colors.add(ColorField(
                colorController: TextEditingController(),
                quantityController: TextEditingController()))),
            icon: const Icon(Icons.add),
            label: const Text("إضافة لون")),
      ],
    );
  }

  Widget _buildActionButtons() {
    return Row(
      children: [
        Expanded(
            child: OutlinedButton(
                onPressed: () => Navigator.pop(context),
                child: const Text("إلغاء"))),
        const SizedBox(width: 4),
        Expanded(
            child: ElevatedButton(
                onPressed: _saveReport, child: const Text("💾 حفظ التقرير"))),
      ],
    );
  }

  // ─── صف الماكينة والفني بـ Dropdowns من Hive ────────────────────────────────
  Widget _buildMachineAndTechRow() {
    final String dept = isCrushing
        ? 'crushing'
        : (isProductionLine ? 'production_line' : 'flexo');
    final machineBox = Hive.isBoxOpen('flexo_machines')
        ? Hive.box<FlexoMachine>('flexo_machines')
        : null;

    // قائمة الماكينات (مع إزالة التكرارات والتوافق مع الـ Fallback في خط الإنتاج)
    final List<String> machineNames =
        FlexoMachine.getMachinesForDepartment(dept)
            .map((m) => m.name)
            .toSet()
            .toList();

    if (dept == 'production_line' &&
        machineNames.length == 1 &&
        machineNames.first == 'خط الإنتاج' &&
        (_selectedMachineName == null || _selectedMachineName!.isEmpty)) {
      _selectedMachineName = 'خط الإنتاج';
    }

    // قائمة العمال (مع إزالة التكرارات مع الحفاظ على الترتيب)
    final seen = <String>{};
    final List<String> workerNames = WorkerUtils.getSortedWorkers(dept)
        .map((w) => w.name)
        .where((name) => seen.add(name))
        .toList();

    // إذا كانت القيمة المخزّنة غير موجودة في القائمة — أضفها مؤقتاً للتوافق
    if (_selectedMachineName != null &&
        _selectedMachineName!.isNotEmpty &&
        !machineNames.contains(_selectedMachineName)) {
      machineNames.insert(0, _selectedMachineName!);
    }
    // للفني: نضيفه في النهاية بدلاً من البداية للحفاظ على الترتيب حسب الدور
    if (_selectedTechnicianName != null &&
        _selectedTechnicianName!.isNotEmpty &&
        !workerNames.contains(_selectedTechnicianName)) {
      workerNames.add(_selectedTechnicianName!);
    }

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // ── الماكينة ─────────────────────────────────────────────────────────
        Expanded(
          child: _buildDropdownField(
            label: 'الماكينة',
            icon: Icons.precision_manufacturing,
            value: _selectedMachineName,
            items: machineNames,
            isRequired: false,
            onChanged: (v) => setState(() => _selectedMachineName = v),
            onAddManual: () async {
              final name = await _showAddManualDialog('اسم الماكينة الجديدة');
              if (name != null && name.isNotEmpty) {
                // أضف الماكينة الجديدة إلى Hive
                if (machineBox != null) {
                  final id = 'manual_${DateTime.now().millisecondsSinceEpoch}';
                  await machineBox.add(FlexoMachine(
                    id: id,
                    name: name,
                    department: dept,
                  ));
                }
                setState(() => _selectedMachineName = name);
              }
            },
          ),
        ),
        const SizedBox(width: 4),
        // ── الفني ────────────────────────────────────────────────────────────
        Expanded(
          child: _buildDropdownField(
            label: 'الفني',
            icon: Icons.engineering,
            value: _selectedTechnicianName,
            items: workerNames,
            isRequired: false,
            onChanged: (v) => setState(() => _selectedTechnicianName = v),
            onAddManual: () async {
              final name = await _showAddManualDialog('اسم الفني');
              if (name != null && name.isNotEmpty) {
                setState(() => _selectedTechnicianName = name);
              }
            },
          ),
        ),
      ],
    );
  }

  // ─── Dropdown موحّد مع زر "إدخال يدوي" ────────────────────────────────────
  Widget _buildDropdownField({
    required String label,
    required IconData icon,
    required String? value,
    required List<String> items,
    required void Function(String?) onChanged,
    required Future<void> Function() onAddManual,
    bool isRequired = false,
  }) {
    const manualKey = '__MANUAL__';

    // بناء قائمة العناصر مع الخيار اليدوي
    final dropdownItems = [
      ...items.map((name) => DropdownMenuItem<String>(
            value: name,
            child: Text(name, overflow: TextOverflow.ellipsis),
          )),
      const DropdownMenuItem<String>(
        value: manualKey,
        child: Row(
          children: [
            Icon(Icons.add, size: 16, color: Colors.blue),
            SizedBox(width: 6),
            Text('إدخال يدوي...', style: TextStyle(color: Colors.blue)),
          ],
        ),
      ),
    ];

    final isDark = Theme.of(context).brightness == Brightness.dark;

    return DropdownButtonFormField<String>(
      initialValue: (value != null && items.contains(value)) ? value : null,
      decoration: InputDecoration(
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 10, vertical: 14),
        labelText: label,
        labelStyle: TextStyle(color: Colors.blueGrey.shade400, fontSize: 13),
        prefixIcon: Icon(icon, color: Colors.blueAccent, size: 20),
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
        // إظهار القيمة المخزّنة كـ hint حتى لو خارج القائمة
        hintText: (value != null && value.isNotEmpty && !items.contains(value))
            ? value
            : null,
      ),
      isExpanded: true,
      dropdownColor: isDark ? const Color(0xFF1E293B) : Colors.white,
      items: dropdownItems,
      validator:
          isRequired ? (v) => (v == null || v.isEmpty) ? 'مطلوب' : null : null,
      onChanged: (v) async {
        if (v == manualKey) {
          await onAddManual();
        } else {
          onChanged(v);
        }
      },
    );
  }

  // ─── نافذة اختيار الوردية ─────────────────────────────────────────────────
  Widget _buildShiftDropdown() {
    if (!Hive.isBoxOpen('factory_schedule')) return const SizedBox.shrink();
    final scheduleBox = Hive.box<DaySchedule>('factory_schedule');

    DateTime? dt;
    try {
      dt = DateTime.parse(dateController.text);
    } catch (_) {
      dt = DateTime.now();
    }

    String dayName = '';
    switch (dt.weekday) {
      case DateTime.monday:
        dayName = 'Monday';
        break;
      case DateTime.tuesday:
        dayName = 'Tuesday';
        break;
      case DateTime.wednesday:
        dayName = 'Wednesday';
        break;
      case DateTime.thursday:
        dayName = 'Thursday';
        break;
      case DateTime.friday:
        dayName = 'Friday';
        break;
      case DateTime.saturday:
        dayName = 'Saturday';
        break;
      case DateTime.sunday:
        dayName = 'Sunday';
        break;
    }

    final schedule = scheduleBox.get(dayName);
    List<String> shiftNames = [];
    if (schedule != null && schedule.shiftNames != null) {
      shiftNames = List<String>.from(schedule.shiftNames!);
    }

    if (shiftNames.isEmpty) {
      shiftNames = ['الوردية الأولى']; // Fallback
    }

    if (_selectedShiftName != null &&
        !shiftNames.contains(_selectedShiftName)) {
      shiftNames.add(_selectedShiftName!);
    }

    final isDark = Theme.of(context).brightness == Brightness.dark;
    return DropdownButtonFormField<String>(
      key: ValueKey(dateController.text),
      initialValue: _selectedShiftName ??
          (shiftNames.isNotEmpty ? shiftNames.first : null),
      isExpanded: true,
      dropdownColor: isDark ? const Color(0xFF1E293B) : Colors.white,
      decoration: InputDecoration(
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 10, vertical: 14),
        labelText: 'الوردية',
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
      ),
      items: shiftNames.map((String val) {
        return DropdownMenuItem<String>(
          value: val,
          child: Text(
            val,
            style: TextStyle(color: isDark ? Colors.white : Colors.black87),
            overflow: TextOverflow.ellipsis,
          ),
        );
      }).toList(),
      onChanged: (String? newValue) {
        setState(() {
          _selectedShiftName = newValue;
        });
      },
      validator: (v) => (v == null || v.isEmpty) ? 'مطلوب' : null,
    );
  }

  // ─── نافذة الإدخال اليدوي ─────────────────────────────────────────────────
  Future<String?> _showAddManualDialog(String title) async {
    String? result;
    await showDialog(
      context: context,
      builder: (ctx) {
        final c = TextEditingController();
        return AlertDialog(
          title: Text(title),
          content: TextField(
            controller: c,
            autofocus: true,
            decoration: const InputDecoration(
              hintText: 'أدخل الاسم...',
              border: OutlineInputBorder(),
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('إلغاء')),
            ElevatedButton(
              onPressed: () {
                result = c.text.trim();
                Navigator.pop(ctx);
              },
              child: const Text('إضافة'),
            ),
          ],
        );
      },
    );
    return result;
  }

  Widget _buildTextField(
    TextEditingController controller,
    String label, {
    bool readOnly = false,
    VoidCallback? onTap,
    TextInputType? keyboardType,
    int maxLines = 1,
    bool isRequired = true,
    IconData? icon,
    List<TextInputFormatter>? inputFormatters,
  }) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    // إضافة SingleDecimalFormatter تلقائياً لحقول الأرقام العشرية
    final effectiveFormatters = inputFormatters ??
        (keyboardType == const TextInputType.numberWithOptions(decimal: true) ||
                keyboardType ==
                    const TextInputType.numberWithOptions(
                        decimal: false, signed: false)
            ? const [SingleDecimalFormatter()]
            : null);

    return Padding(
      padding: const EdgeInsets.only(bottom: 8.0),
      child: TextFormField(
        controller: controller,
        readOnly: readOnly,
        onTap: onTap,
        keyboardType: keyboardType,
        maxLines: maxLines,
        inputFormatters: effectiveFormatters,
        style: TextStyle(
            color: isDark ? Colors.white : Colors.black87, fontSize: 14),
        decoration: InputDecoration(
          contentPadding:
              const EdgeInsets.symmetric(horizontal: 10, vertical: 14),
          labelText: label,
          labelStyle: TextStyle(color: Colors.blueGrey.shade400, fontSize: 13),
          prefixIcon: icon != null
              ? Icon(icon, color: Colors.blueAccent, size: 20)
              : null,
          prefixIconConstraints:
              const BoxConstraints(minWidth: 36, minHeight: 36),
          alignLabelWithHint: maxLines > 1,
          filled: true,
          fillColor: isDark ? const Color(0xFF0F172A) : Colors.white,
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(16),
            borderSide:
                BorderSide(color: Colors.blueGrey.withValues(alpha: 0.3)),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(16),
            borderSide:
                BorderSide(color: Colors.blueGrey.withValues(alpha: 0.3)),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(16),
            borderSide: const BorderSide(color: Colors.blueAccent, width: 2),
          ),
        ),
        validator: (v) {
          if (isRequired && (v == null || v.isEmpty)) {
            return "مطلوب";
          }
          return null;
        },
      ),
    );
  }

  Future<void> _selectDate() async {
    final picked = await showDatePicker(
        context: context,
        initialDate: DateTime.now(),
        firstDate: DateTime(2000),
        lastDate: DateTime(2100));
    if (picked != null) {
      setState(() => dateController.text =
          "${picked.year}-${picked.month.toString().padLeft(2, '0')}-${picked.day.toString().padLeft(2, '0')}");
    }
  }

  Future<void> _selectTime(TextEditingController controller) async {
    final TimeOfDay? picked = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.now(),
      builder: (BuildContext context, Widget? child) {
        return MediaQuery(
          data: MediaQuery.of(context).copyWith(alwaysUse24HourFormat: true),
          child: child!,
        );
      },
    );
    if (picked != null) {
      setState(() {
        controller.text = picked.format(context);
      });
    }
  }
}
