// lib/screens/production_line/start_production_session_screen.dart

import 'package:flutter/material.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:uuid/uuid.dart';
import 'package:smart_sheet/models/live_session.dart';
import 'package:smart_sheet/models/flexo_machine.dart';
import 'package:smart_sheet/models/worker_model.dart';
import 'package:smart_sheet/services/sync_service.dart';
import 'package:smart_sheet/services/supabase_manager.dart';
import 'package:smart_sheet/services/server_time_service.dart';
import 'package:smart_sheet/utils/ui_utils.dart';
import 'package:smart_sheet/utils/arabic_search_helper.dart';
import 'package:smart_sheet/utils/device_manager.dart';
import 'package:smart_sheet/utils/permission_helper.dart';
import 'package:smart_sheet/utils/shift_utils.dart';
import 'package:smart_sheet/utils/worker_utils.dart';
import 'package:smart_sheet/widgets/shift_picker_field.dart';

class StartProductionSessionScreen extends StatefulWidget {
  final Map<String, dynamic>? initialData;

  const StartProductionSessionScreen({super.key, this.initialData});

  @override
  State<StartProductionSessionScreen> createState() =>
      _StartProductionSessionScreenState();
}

class _StartProductionSessionScreenState
    extends State<StartProductionSessionScreen> {
  final _formKey = GlobalKey<FormState>();
  final _clientController = TextEditingController();
  final _productController = TextEditingController();
  final _productCodeController = TextEditingController();
  final _orderNumberController = TextEditingController();
  final _formNumberController = TextEditingController();
  final _notesController = TextEditingController();
  final _techController = TextEditingController();
  final List<TextEditingController> _paperLayerControllers = [
    TextEditingController(),
    TextEditingController(),
    TextEditingController(),
  ];

  String? _selectedMachine;
  String? _selectedShiftName;
  String _productState = 'مطبوع';
  List<String> _selectedCrewMembers = [];
  bool _isLoading = false;

  @override
  void initState() {
    super.initState();
    _selectedShiftName = ShiftUtils.currentShiftName();
    _initDefaultMachine();
    if (widget.initialData != null) {
      _clientController.text =
          widget.initialData!['clientName']?.toString() ?? '';
      _productController.text =
          widget.initialData!['productName']?.toString() ??
              widget.initialData!['product']?.toString() ??
              '';
      _productCodeController.text =
          widget.initialData!['productCode']?.toString() ?? '';
      _orderNumberController.text =
          widget.initialData!['orderNumber']?.toString() ?? '';
      _formNumberController.text =
          widget.initialData!['formNumber']?.toString() ?? '';
      final initialDims = widget.initialData!['dimensions'];
      final dimsMap =
          initialDims is Map ? Map<String, dynamic>.from(initialDims) : null;
      _notesController.text = widget.initialData!['notes']?.toString() ??
          dimsMap?['notes']?.toString() ??
          '';
      _productState = widget.initialData!['productState']?.toString() ??
          widget.initialData!['product_state']?.toString() ??
          dimsMap?['product_state']?.toString() ??
          dimsMap?['productState']?.toString() ??
          'مطبوع';
      final initialShift = widget.initialData!['shift']?.toString() ??
          widget.initialData!['shiftName']?.toString() ??
          widget.initialData!['shift_name']?.toString();
      if (initialShift != null &&
          initialShift.isNotEmpty &&
          initialShift.toLowerCase() != 'null') {
        _selectedShiftName = initialShift;
      }
      if (widget.initialData!['crewMembers'] is List) {
        _selectedCrewMembers =
            List<String>.from(widget.initialData!['crewMembers']);
      } else if (widget.initialData!['crew_members'] is List) {
        _selectedCrewMembers =
            List<String>.from(widget.initialData!['crew_members']);
      }
      if (widget.initialData!['paperLayers'] is List) {
        final layers = (widget.initialData!['paperLayers'] as List)
            .map((e) => e.toString())
            .toList();
        if (layers.isNotEmpty) {
          _paperLayerControllers.clear();
          for (var layer in layers) {
            _paperLayerControllers.add(TextEditingController(text: layer));
          }
        }
      }
    }
  }

  void _initDefaultMachine() {
    final machines = FlexoMachine.getMachinesForDepartment('production_line');
    if (machines.isNotEmpty) {
      _selectedMachine = machines.first.name;
    }
  }

  void _addPaperLayer() {
    setState(() {
      _paperLayerControllers.add(TextEditingController());
    });
  }

  void _removePaperLayer(int index) {
    if (_paperLayerControllers.length > 1) {
      setState(() {
        _paperLayerControllers[index].dispose();
        _paperLayerControllers.removeAt(index);
      });
    }
  }

  @override
  void dispose() {
    _clientController.dispose();
    _productController.dispose();
    _productCodeController.dispose();
    _orderNumberController.dispose();
    _formNumberController.dispose();
    _notesController.dispose();
    _techController.dispose();
    for (var controller in _paperLayerControllers) {
      controller.dispose();
    }
    super.dispose();
  }

  Future<void> _saveSession({required bool isScheduled}) async {
    if (_selectedMachine == null || _clientController.text.trim().isEmpty) {
      UIUtils.showInfoSnackBar(
        message: 'يرجى اختيار الماكينة وإدخال اسم العميل على الأقل',
        backgroundColor: Colors.orange,
      );
      return;
    }

    setState(() => _isLoading = true);

    try {
      // ✅ التحقق من عدم وجود جلسة قيد التشغيل لنفس الماكينة (فقط للبدء الفوري)
      if (!isScheduled) {
        final liveBoxCheck = Hive.isBoxOpen('flexo_live_sessions')
            ? Hive.box<LiveSession>('flexo_live_sessions')
            : await Hive.openBox<LiveSession>('flexo_live_sessions');

        final isAlreadyRunning = liveBoxCheck.values.any((s) =>
            s.machineName == _selectedMachine &&
            s.isRunning &&
            (s.department == 'production_line' || s.department == null));

        if (isAlreadyRunning) {
          UIUtils.showInfoSnackBar(
            message: 'لا يمكن البدء: الماكينة قيد التشغيل حالياً في جلسة أخرى',
            backgroundColor: Colors.red,
          );
          return;
        }
      }

      final sessionId = const Uuid().v4();
      final fId = await SupabaseManager.getFactoryId();
      final deviceId = await DeviceManager.getDeviceId();

      String? techId = PermissionHelper.currentWorker?.id;
      if (techId == null && Hive.isBoxOpen('workers_production')) {
        try {
          techId = Hive.box<Worker>('workers_production')
              .values
              .firstWhere(
                (w) =>
                    !w.isTerminated &&
                    w.status != 'terminated' &&
                    w.name.trim().toLowerCase() ==
                        _techController.text.trim().toLowerCase(),
              )
              .id;
        } catch (_) {}
      }

      final layersList = _paperLayerControllers
          .map((c) => c.text.trim())
          .where((text) => text.isNotEmpty)
          .toList();

      final session = LiveSession(
        id: sessionId,
        machineName: _selectedMachine!,
        clientName: _clientController.text.trim(),
        productName: _productController.text.trim(),
        productCode: _productCodeController.text.trim(),
        orderNumber: _orderNumberController.text.trim(),
        technicianName: _techController.text.trim(),
        startTime: ServerTimeService.nowUtc,
        downtimeIntervals: [],
        lastStateChange: ServerTimeService.nowUtc,
        isRunning: isScheduled ? false : true,
        dimensions: () {
          final d = Map<String, dynamic>.from(
              widget.initialData?['dimensions'] ?? {});
          d['notes'] = _notesController.text.trim();
          d['product_state'] = _productState;
          d['productState'] = _productState;
          return d;
        }(),
        isSheet: widget.initialData?['isSheet'] ?? false,
        imagePaths: List<String>.from(widget.initialData?['imagePaths'] ?? []),
        factoryId: fId,
        createdByDeviceId: deviceId,
        technicianId: techId,
        department: 'production_line',
        shift: _selectedShiftName,
        paperLayers: layersList.isNotEmpty ? layersList : null,
        formNumber: _formNumberController.text.trim().isNotEmpty
            ? _formNumberController.text.trim()
            : null,
        crewMembers:
            _selectedCrewMembers.isNotEmpty ? _selectedCrewMembers : null,
        status: isScheduled ? 'scheduled' : 'pending',
      );

      // حفظ في صندوق جلسات التشغيل
      final liveBox = Hive.isBoxOpen('flexo_live_sessions')
          ? Hive.box<LiveSession>('flexo_live_sessions')
          : await Hive.openBox<LiveSession>('flexo_live_sessions');
      await liveBox.put(sessionId, session);

      if (Hive.isBoxOpen('live_sessions')) {
        await Hive.box<LiveSession>('live_sessions').put(sessionId, session);
      }

      // للجلسات الفورية: الإرسال لقائمة المزامنة
      // للجلسات المجدولة: لا نرسل للمزامنة السحابية بعد
      if (!isScheduled) {
        await SyncService.instance.pushToQueue(
          'live_sessions',
          session.toJson(),
          operation: 'upsert',
        );
      }

      if (mounted) {
        UIUtils.showInfoSnackBar(
          message: isScheduled
              ? '✅ تم جدولة الأوردر محلياً'
              : '⚡ تم بدء تشغيل خط الإنتاج بنجاح (${_selectedShiftName ?? ''})',
          backgroundColor: isScheduled ? Colors.blue : Colors.green,
        );
        Navigator.pop(context, true);
      }
    } catch (e) {
      if (mounted) {
        UIUtils.showInfoSnackBar(
          message: 'حدث خطأ أثناء بدء الجلسة: $e',
          backgroundColor: Colors.red,
        );
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        appBar: AppBar(
          title: const Text(
            '🚀 بدء تشغيل أوردر جديد',
            style: TextStyle(fontWeight: FontWeight.bold),
          ),
          centerTitle: true,
          elevation: 1,
        ),
        body: SafeArea(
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
                child: Form(
                  key: _formKey,
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.all(24.0),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const SizedBox(height: 16),
                        _buildMachineDropdown(),
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            Expanded(
                                child: _buildSimpleField(_clientController,
                                    'اسم العميل', Icons.person)),
                            const SizedBox(width: 4),
                            Expanded(
                                child: _buildSimpleField(_orderNumberController,
                                    'أمر التشغيل', Icons.numbers,
                                    keyboardType: TextInputType.number)),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            Expanded(
                                flex: 2,
                                child: _buildSimpleField(_productController,
                                    'الصنف', Icons.inventory)),
                            const SizedBox(width: 4),
                            Expanded(
                                flex: 1,
                                child: _buildSimpleField(_productCodeController,
                                    'كود الصنف', Icons.qr_code,
                                    keyboardType: TextInputType.number)),
                          ],
                        ),
                        const SizedBox(height: 8),
                        _buildSimpleField(_formNumberController,
                            'رقم الفورمة (اختياري)', Icons.grid_3x3,
                            keyboardType: TextInputType.number),
                        const SizedBox(height: 8),
                        // اختيار حالة المنتج: سادة أو مطبوع
                        Row(
                          children: [
                            const Text("حالة المنتج:",
                                style: TextStyle(fontWeight: FontWeight.bold)),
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
                              avatar: const Icon(Icons.print_rounded, size: 16),
                              label: const Text("مطبوع"),
                              selected: _productState == "مطبوع",
                              onSelected: (v) =>
                                  setState(() => _productState = "مطبوع"),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        _buildSimpleField(
                            _notesController, 'الملاحظات', Icons.notes_rounded,
                            maxLines: 2),
                        const SizedBox(height: 8),
                        _buildWorkerSuggestField(_techController),
                        const SizedBox(height: 8),
                        _buildCrewMembersSelector(),
                        const SizedBox(height: 8),
                        _buildPaperLayersSection(),
                        const SizedBox(height: 8),
                        ShiftPickerField(
                          value: _selectedShiftName,
                          onChanged: (val) =>
                              setState(() => _selectedShiftName = val),
                        ),
                        const SizedBox(height: 24),
                        _buildSubmitButtons(),
                        const SizedBox(height: 8),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  // ─── اختيار الماكينة / خط الإنتاج (بنفس أسلوب التكسير مع إمكانية الإضافة اليدوية) ───
  Widget _buildMachineDropdown() {
    final machines = FlexoMachine.getMachinesForDepartment('production_line');
    return DropdownButtonFormField<String>(
      initialValue: _selectedMachine,
      decoration: _fieldDecoration('الماكينة / خط الإنتاج',
          icon: Icons.precision_manufacturing),
      isExpanded: true,
      items: [
        ...machines.map((m) => DropdownMenuItem(
            value: m.name,
            child: Text(m.name,
                style: const TextStyle(color: Colors.black87, fontSize: 14)))),
        const DropdownMenuItem(
            value: 'MANUAL',
            child: Text('➕ إضافة يدوي',
                style: TextStyle(
                    color: Colors.blueAccent, fontWeight: FontWeight.bold))),
      ],
      onChanged: (val) async {
        if (val == 'MANUAL') {
          final name = await _showSimplePrompt('اسم الماكينة الجديدة');
          if (name != null && name.trim().isNotEmpty) {
            if (Hive.isBoxOpen('flexo_machines')) {
              await Hive.box<FlexoMachine>('flexo_machines').add(FlexoMachine(
                  id: const Uuid().v4(),
                  name: name.trim(),
                  department: 'production_line'));
            }
            setState(() => _selectedMachine = name.trim());
          }
        } else {
          setState(() => _selectedMachine = val);
        }
      },
    );
  }

  // ─── حقل الفني المسؤول (Autocomplete من عمال خط الإنتاج) ───
  Widget _buildWorkerSuggestField(TextEditingController controller) {
    List<String> workerNames = [];
    if (Hive.isBoxOpen('workers_production')) {
      final sortedWorkers = WorkerUtils.sortWorkers(
        Hive.box<Worker>('workers_production')
            .values
            .where((w) => !w.isTerminated && w.status != 'terminated')
            .toList(),
        'production_line',
      );
      final seen = <String>{};
      for (final w in sortedWorkers) {
        if (seen.add(w.name)) workerNames.add(w.name);
      }
    }
    return Autocomplete<String>(
      optionsBuilder: (TextEditingValue textEditingValue) {
        if (textEditingValue.text == '') {
          return workerNames;
        }
        return workerNames.where((String option) {
          return smartSearchMatch(textEditingValue.text, option);
        });
      },
      onSelected: (String selection) {
        controller.text = selection;
        FocusScope.of(context).unfocus();
      },
      fieldViewBuilder: (context, textController, focusNode, onFieldSubmitted) {
        if (textController.text.isEmpty && controller.text.isNotEmpty) {
          textController.text = controller.text;
        }
        textController.addListener(() => controller.text = textController.text);
        return TextFormField(
          controller: textController,
          focusNode: focusNode,
          style: TextStyle(
              color: Theme.of(context).brightness == Brightness.dark
                  ? Colors.white
                  : Colors.black87,
              fontSize: 14),
          decoration:
              _fieldDecoration('الفني المسؤول', icon: Icons.engineering),
        );
      },
    );
  }

  // ─── طاقم الماكينة ───
  Widget _buildCrewMembersSelector() {
    return InkWell(
      onTap: () async {
        List<Worker> sortedWorkers = [];
        if (Hive.isBoxOpen('workers_production')) {
          sortedWorkers = WorkerUtils.sortWorkers(
            Hive.box<Worker>('workers_production')
                .values
                .where((w) => !w.isTerminated && w.status != 'terminated')
                .toList(),
            'production_line',
          );
        }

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
                        final isSelected =
                            _selectedCrewMembers.contains(worker.name);
                        final tile = CheckboxListTile(
                          title: Text('${worker.name} (${worker.job})',
                              style: const TextStyle(fontFamily: 'Cairo')),
                          value: isSelected,
                          onChanged: (bool? value) {
                            setStateDialog(() {
                              if (value == true) {
                                _selectedCrewMembers.add(worker.name);
                              } else {
                                _selectedCrewMembers.remove(worker.name);
                              }
                            });
                          },
                        );

                        if (index > 0) {
                          final prevWorker = sortedWorkers[index - 1];
                          if (prevWorker.department == 'production_line' &&
                              worker.department != 'production_line') {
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
        setState(() {});
      },
      child: InputDecorator(
        decoration:
            _fieldDecoration('طاقم الماكينة (اختياري)', icon: Icons.group),
        child: Text(
          _selectedCrewMembers.isEmpty
              ? 'اضغط لاختيار الطاقم'
              : 'تم اختيار ${_selectedCrewMembers.length} عمال',
          style: const TextStyle(fontSize: 16),
        ),
      ),
    );
  }

  // ─── طبقات الورق (خاص بخط الإنتاج) ───
  Widget _buildPaperLayersSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const Text(
              'أنواع وطبقات الورق',
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
            ),
            TextButton.icon(
              onPressed: _addPaperLayer,
              icon: const Icon(Icons.add_circle_outline, size: 18),
              label: const Text('إضافة طبقة', style: TextStyle(fontSize: 12)),
              style: TextButton.styleFrom(visualDensity: VisualDensity.compact),
            ),
          ],
        ),
        Text(
          'أدخل أنواع الورق لكل طبقة (طبقة 1، طبقة 2...) المكونة للكرتون:',
          style: TextStyle(
            fontSize: 12,
            color:
                Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.6),
          ),
        ),
        const SizedBox(height: 8),
        ...List.generate(_paperLayerControllers.length, (index) {
          final label = index == 0
              ? 'الطبقة 1 (الوجه الخارجي)'
              : index == 1
                  ? 'الطبقة 2 (الفلوت)'
                  : 'الطبقة ${index + 1}';
          return Padding(
            padding: const EdgeInsets.only(bottom: 8.0),
            child: Row(
              children: [
                Expanded(
                  child: _buildSimpleField(
                    _paperLayerControllers[index],
                    label,
                    Icons.article_outlined,
                  ),
                ),
                if (_paperLayerControllers.length > 1) ...[
                  const SizedBox(width: 4),
                  IconButton(
                    onPressed: () => _removePaperLayer(index),
                    icon: const Icon(Icons.remove_circle_outline,
                        color: Colors.redAccent),
                    tooltip: 'حذف الطبقة',
                  ),
                ],
              ],
            ),
          );
        }),
      ],
    );
  }

  // ─── أزرار البدء الفوري والجدولة ───
  Widget _buildSubmitButtons() {
    return Row(
      children: [
        Expanded(
          child: ElevatedButton(
            style: ElevatedButton.styleFrom(
              padding: const EdgeInsets.symmetric(vertical: 16),
              backgroundColor: Colors.blue,
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16)),
            ),
            onPressed: _isLoading
                ? null
                : () async {
                    await _saveSession(isScheduled: true);
                  },
            child: _isLoading
                ? const SizedBox(
                    width: 22,
                    height: 22,
                    child: CircularProgressIndicator(
                        strokeWidth: 2.5, color: Colors.white))
                : const Text('جدولة ⏰',
                    style:
                        TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: ElevatedButton(
            style: ElevatedButton.styleFrom(
              padding: const EdgeInsets.symmetric(vertical: 16),
              backgroundColor: Colors.green,
              foregroundColor: Colors.white,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16)),
            ),
            onPressed: _isLoading
                ? null
                : () async {
                    await _saveSession(isScheduled: false);
                  },
            child: _isLoading
                ? const SizedBox(
                    width: 22,
                    height: 22,
                    child: CircularProgressIndicator(
                        strokeWidth: 2.5, color: Colors.white))
                : const Text('ابدأ التشغيل الآن ⚡',
                    style:
                        TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
          ),
        ),
      ],
    );
  }

  // ─── أدوات مساعدة للتنسيق (نفس أسلوب نموذج التكسير) ───
  InputDecoration _fieldDecoration(String label, {required IconData icon}) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return InputDecoration(
      contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 14),
      labelText: label,
      labelStyle: TextStyle(color: Colors.blueGrey.shade400, fontSize: 13),
      prefixIcon: Icon(icon, color: Colors.blueAccent, size: 20),
      prefixIconConstraints: const BoxConstraints(minWidth: 36, minHeight: 36),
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
    );
  }

  Widget _buildSimpleField(
      TextEditingController controller, String label, IconData icon,
      {TextInputType? keyboardType, FocusNode? focusNode, int maxLines = 1}) {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8.0),
      child: TextField(
        controller: controller,
        focusNode: focusNode,
        keyboardType: maxLines > 1 ? TextInputType.multiline : keyboardType,
        maxLines: maxLines,
        style: TextStyle(
            color: isDark ? Colors.white : Colors.black87, fontSize: 14),
        decoration: _fieldDecoration(label, icon: icon),
      ),
    );
  }

  Future<String?> _showSimplePrompt(String title) async {
    String? result;
    await showDialog(
      context: context,
      builder: (context) {
        final c = TextEditingController();
        return AlertDialog(
          title: Text(title),
          content: SingleChildScrollView(
            child: Padding(
              padding: EdgeInsets.only(
                  bottom: MediaQuery.of(context).viewInsets.bottom),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(controller: c, autofocus: true),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('إلغاء')),
            TextButton(
              onPressed: () {
                result = c.text;
                Navigator.pop(context);
              },
              child: const Text('إضافة'),
            ),
          ],
        );
      },
    );
    return result;
  }
}
