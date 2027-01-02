// lib/widgets/start_session_dialog.dart

import 'package:flutter/material.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:smart_sheet/models/live_session.dart';
import 'package:smart_sheet/models/flexo_machine.dart';
import 'package:smart_sheet/models/worker_model.dart';
import 'package:smart_sheet/services/sync_service.dart'; // استيراد خدمة المزامنة
import 'package:smart_sheet/services/supabase_manager.dart'; // استيراد مدير سوبابيز
import 'package:smart_sheet/services/server_time_service.dart'; // خدمة الوقت الخادمي
import 'package:smart_sheet/utils/ui_utils.dart';
import 'package:smart_sheet/utils/device_manager.dart'; // استيراد DeviceManager
import 'package:smart_sheet/utils/worker_utils.dart';
import 'package:smart_sheet/utils/permission_helper.dart';
import 'package:smart_sheet/utils/shift_utils.dart';
import 'package:smart_sheet/widgets/shift_picker_field.dart';
import 'package:uuid/uuid.dart'; // استيراد مكتبة الـ UUID

class StartSessionDialog extends StatefulWidget {
  final Map<String, dynamic>? initialData;
  final String department;

  const StartSessionDialog(
      {super.key, this.initialData, this.department = 'flexo'});

  @override
  State<StartSessionDialog> createState() => _StartSessionDialogState();
}

class _StartSessionDialogState extends State<StartSessionDialog> {
  final clientController = TextEditingController();
  final productController = TextEditingController();
  final productCodeController = TextEditingController();
  final orderNumberController = TextEditingController();
  final techController = TextEditingController();
  final formNumberController = TextEditingController();
  final notesController = TextEditingController();
  String _productState = 'مطبوع';
  String? selectedMachine;
  String? _selectedShiftName;
  List<String> selectedCrewMembers = [];

  @override
  void initState() {
    super.initState();
    _selectedShiftName = ShiftUtils.currentShiftName();
    if (widget.initialData != null) {
      clientController.text =
          widget.initialData!['clientName']?.toString() ?? '';
      productController.text = widget.initialData!['productName']?.toString() ??
          widget.initialData!['product']?.toString() ??
          '';
      productCodeController.text =
          widget.initialData!['productCode']?.toString() ?? '';
      orderNumberController.text =
          widget.initialData!['orderNumber']?.toString() ?? '';
      formNumberController.text =
          widget.initialData!['formNumber']?.toString() ?? '';
      notesController.text = widget.initialData!['notes']?.toString() ?? '';
      _productState = widget.initialData!['productState']?.toString() ??
          widget.initialData!['product_state']?.toString() ??
          'مطبوع';
      final initialShift = widget.initialData!['shift']?.toString() ??
          widget.initialData!['shiftName']?.toString() ??
          widget.initialData!['shift_name']?.toString();
      if (initialShift != null &&
          initialShift.isNotEmpty &&
          initialShift.toLowerCase() != 'null') {
        _selectedShiftName = initialShift;
      }
    }
  }

  @override
  void dispose() {
    clientController.dispose();
    productController.dispose();
    productCodeController.dispose();
    orderNumberController.dispose();
    techController.dispose();
    formNumberController.dispose();
    notesController.dispose();
    super.dispose();
  }

  Future<void> _saveSession({required bool isScheduled}) async {
    if (selectedMachine == null || clientController.text.isEmpty) {
      UIUtils.showInfoSnackBar(
          message: 'يرجى ملء البيانات الأساسية',
          backgroundColor: Colors.orange);
      return;
    }

    // ✅ التحقق من عدم وجود جلسة قيد التشغيل لنفس الماكينة (فقط للبدء الفوري)
    if (!isScheduled) {
      final liveBoxCheck = Hive.isBoxOpen('flexo_live_sessions')
          ? Hive.box<LiveSession>('flexo_live_sessions')
          : await Hive.openBox<LiveSession>('flexo_live_sessions');

      final isAlreadyRunning = liveBoxCheck.values
          .any((s) => s.machineName == selectedMachine && s.isRunning);

      if (isAlreadyRunning) {
        UIUtils.showInfoSnackBar(
            message: 'لا يمكن البدء: الماكينة قيد التشغيل حالياً في جلسة أخرى',
            backgroundColor: Colors.red);
        return;
      }
    }

    // 1. توليد ID فريد للمزامنة
    final sessionId = const Uuid().v4();
    final fId = await SupabaseManager.getFactoryId();
    final deviceId = await DeviceManager.getDeviceId();

    String? techId = PermissionHelper.currentWorker?.id;
    if (techId == null && Hive.isBoxOpen('workers')) {
      try {
        techId = Hive.box<Worker>('workers')
            .values
            .firstWhere(
              (w) =>
                  !w.isTerminated &&
                  w.status != 'terminated' &&
                  w.name.trim().toLowerCase() ==
                      techController.text.trim().toLowerCase(),
            )
            .id;
      } catch (_) {}
    }
    if (techId == null && Hive.isBoxOpen('workers_flexo')) {
      try {
        techId = Hive.box<Worker>('workers_flexo')
            .values
            .firstWhere(
              (w) =>
                  !w.isTerminated &&
                  w.status != 'terminated' &&
                  w.name.trim().toLowerCase() ==
                      techController.text.trim().toLowerCase(),
            )
            .id;
      } catch (_) {}
    }

    // 2. إنشاء كائن الجلسة الحية
    final session = LiveSession(
      id: sessionId,
      machineName: selectedMachine!,
      clientName: clientController.text.trim(),
      productName: productController.text.trim(),
      productCode: productCodeController.text.trim(),
      orderNumber: orderNumberController.text.trim(),
      technicianName: techController.text.trim(),
      startTime: ServerTimeService.nowUtc,
      downtimeIntervals: [],
      lastStateChange: ServerTimeService.nowUtc,
      dimensions: () {
        final d =
            Map<String, dynamic>.from(widget.initialData?['dimensions'] ?? {});
        d['notes'] = notesController.text.trim();
        d['product_state'] = _productState;
        d['productState'] = _productState;
        return d;
      }(),
      isSheet: widget.initialData?['isSheet'] ?? false,
      imagePaths: List<String>.from(widget.initialData?['imagePaths'] ?? []),
      factoryId: fId,
      createdByDeviceId: deviceId,
      technicianId: techId,
      department: widget.department,
      shift: _selectedShiftName,
      formNumber: formNumberController.text.trim().isNotEmpty
          ? formNumberController.text.trim()
          : null,
      crewMembers: selectedCrewMembers.isNotEmpty ? selectedCrewMembers : null,
      status: isScheduled ? 'scheduled' : 'pending',
      isRunning: isScheduled ? false : true,
    );

    // 3. الحفظ المحلي في Hive
    final liveBox = Hive.isBoxOpen('flexo_live_sessions')
        ? Hive.box<LiveSession>('flexo_live_sessions')
        : await Hive.openBox<LiveSession>('flexo_live_sessions');
    await liveBox.put(sessionId, session);

    // 4. للجلسات الفورية: الإرسال لقائمة المزامنة
    // للجلسات المجدولة: لا نرسل للمزامنة السحابية بعد (سيتم عند البدء الفعلي)
    if (!isScheduled) {
      await SyncService.instance.pushToQueue(
        'live_sessions',
        session.toJson(),
        operation: 'upsert',
      );
    }

    if (mounted) {
      Navigator.pop(context, true);
      UIUtils.showInfoSnackBar(
        message: isScheduled
            ? '✅ تم جدولة الأوردر محلياً'
            : '✅ تم بدء التشغيل بنجاح',
        backgroundColor: isScheduled ? Colors.blue : Colors.green,
        icon: isScheduled ? Icons.schedule : Icons.play_arrow,
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    return Directionality(
      textDirection: TextDirection.rtl,
      child: Center(
        child: Container(
          margin: EdgeInsets.only(
            bottom: MediaQuery.of(context).viewInsets.bottom + 16,
            left: 16,
            right: 16,
            top: 16,
          ),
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
              child: Padding(
                padding: const EdgeInsets.symmetric(
                    horizontal: 16.0, vertical: 24.0),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Text(
                      '🚀 بدء تشغيل أوردر جديد',
                      style:
                          TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 8),
                    ValueListenableBuilder(
                      valueListenable:
                          Hive.box<FlexoMachine>('flexo_machines').listenable(),
                      builder: (context, Box<FlexoMachine> box, _) {
                        final machines = box.values
                            .where((m) =>
                                m.department == widget.department ||
                                (widget.department == 'flexo' &&
                                    m.department.isEmpty))
                            .toList();
                        return DropdownButtonFormField<String>(
                          initialValue: selectedMachine,
                          decoration: InputDecoration(
                            contentPadding: const EdgeInsets.symmetric(
                                horizontal: 10, vertical: 14),
                            labelText: 'اختر الماكينة',
                            labelStyle: TextStyle(
                                color: Colors.blueGrey.shade400, fontSize: 13),
                            prefixIcon: const Icon(
                                Icons.precision_manufacturing,
                                color: Colors.blueAccent,
                                size: 20),
                            prefixIconConstraints: const BoxConstraints(
                                minWidth: 36, minHeight: 36),
                            filled: true,
                            fillColor:
                                isDark ? const Color(0xFF0F172A) : Colors.white,
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(16),
                              borderSide: BorderSide(
                                  color:
                                      Colors.blueGrey.withValues(alpha: 0.3)),
                            ),
                            enabledBorder: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(16),
                              borderSide: BorderSide(
                                  color:
                                      Colors.blueGrey.withValues(alpha: 0.3)),
                            ),
                          ),
                          isExpanded: true,
                          dropdownColor:
                              isDark ? const Color(0xFF1E293B) : Colors.white,
                          items: [
                            ...machines.map((m) => DropdownMenuItem(
                                value: m.name,
                                child: Text(m.name,
                                    style: TextStyle(
                                        color: isDark
                                            ? Colors.white
                                            : Colors.black87)))),
                            const DropdownMenuItem(
                                value: 'MANUAL',
                                child: Text('➕ إضافة يدوي',
                                    style: TextStyle(
                                        color: Colors.blueAccent,
                                        fontWeight: FontWeight.bold))),
                          ],
                          onChanged: (val) async {
                            if (val == 'MANUAL') {
                              final name = await _showSimplePrompt(
                                  'اسم الماكينة الجديدة');
                              if (name != null && name.isNotEmpty) {
                                box.add(FlexoMachine(
                                    id: const Uuid().v4(),
                                    name: name,
                                    department: widget.department));
                                setState(() => selectedMachine = name);
                              }
                            } else {
                              setState(() => selectedMachine = val);
                            }
                          },
                        );
                      },
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                            child: _buildSimpleField(
                                clientController, 'اسم العميل', Icons.person)),
                        const SizedBox(width: 4),
                        Expanded(
                            child: _buildSimpleField(orderNumberController,
                                'أمر التشغيل', Icons.numbers,
                                keyboardType: TextInputType.number)),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                            flex: 2,
                            child: _buildSimpleField(
                                productController, 'الصنف', Icons.inventory)),
                        const SizedBox(width: 4),
                        Expanded(
                            flex: 1,
                            child: _buildSimpleField(productCodeController,
                                'كود الصنف', Icons.qr_code,
                                keyboardType: TextInputType.number)),
                      ],
                    ),
                    const SizedBox(height: 8),
                    if (widget.department == 'crushing') ...[
                      _buildSimpleField(formNumberController,
                          'رقم الفورمة (اختياري)', Icons.grid_3x3,
                          keyboardType: TextInputType.number),
                      const SizedBox(height: 8),
                    ],
                    // اختيار حالة المنتج: سادة أو مطبوع
                    Row(
                      children: [
                        const Text("حالة المنتج:",
                            style: TextStyle(fontWeight: FontWeight.bold)),
                        const SizedBox(width: 8),
                        ChoiceChip(
                          avatar:
                              const Icon(Icons.crop_square_rounded, size: 16),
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
                        notesController, 'الملاحظات', Icons.notes_rounded,
                        maxLines: 2),
                    const SizedBox(height: 8),
                    _buildWorkerSuggestField(techController),
                    if (widget.department == 'die_cutting' ||
                        widget.department == 'crushing' ||
                        widget.department == 'production_line') ...[
                      const SizedBox(height: 8),
                      _buildCrewMembersSelector(),
                    ],
                    const SizedBox(height: 8),
                    ShiftPickerField(
                      value: _selectedShiftName,
                      onChanged: (val) =>
                          setState(() => _selectedShiftName = val),
                    ),
                    const SizedBox(height: 24),
                    Row(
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
                            onPressed: () async {
                              await _saveSession(isScheduled: true);
                            },
                            child: const Text('جدولة ⏰',
                                style: TextStyle(
                                    fontSize: 16, fontWeight: FontWeight.bold)),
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
                            onPressed: () async {
                              await _saveSession(isScheduled: false);
                            },
                            child: const Text('ابدأ التشغيل الآن ⚡',
                                style: TextStyle(
                                    fontSize: 16, fontWeight: FontWeight.bold)),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildWorkerSuggestField(TextEditingController controller) {
    return ValueListenableBuilder(
      valueListenable: Hive.box<Worker>('workers').listenable(),
      builder: (context, Box<Worker> box, _) {
        final sortedWorkers = WorkerUtils.getSortedWorkers(widget.department);
        final workerNames = sortedWorkers.map((w) => w.name).toList();
        return Autocomplete<String>(
          optionsBuilder: (TextEditingValue textEditingValue) {
            if (textEditingValue.text == '') {
              return workerNames;
            }
            return workerNames.where((String option) {
              return option.contains(textEditingValue.text);
            });
          },
          onSelected: (String selection) {
            controller.text = selection;
            FocusScope.of(context).unfocus();
          },
          fieldViewBuilder:
              (context, textController, focusNode, onFieldSubmitted) {
            if (textController.text.isEmpty && controller.text.isNotEmpty) {
              textController.text = controller.text;
            }
            textController
                .addListener(() => controller.text = textController.text);
            return _buildSimpleField(
                textController,
                widget.department == 'production_line'
                    ? 'الفني المسؤول'
                    : 'الفني (رئيسي)',
                Icons.engineering,
                focusNode: focusNode);
          },
        );
      },
    );
  }

  Widget _buildCrewMembersSelector() {
    return InkWell(
      onTap: () async {
        final sortedWorkers = WorkerUtils.getSortedWorkers(widget.department);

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
                        // وضع خط فاصل إذا تغير القسم من القسم الحالي للقسم الآخر
                        bool showDivider = false;
                        if (index > 0) {
                          final prevWorker = sortedWorkers[index - 1];
                          String normDept = widget.department == 'crushing'
                              ? 'die_cutting'
                              : widget.department;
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
        setState(() {}); // Update the UI with selected count
      },
      child: InputDecorator(
        decoration: const InputDecoration(
          labelText: 'طاقم الماكينة (اختياري)',
          border: OutlineInputBorder(),
          prefixIcon: Icon(Icons.group),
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

  Widget _buildSimpleField(
      TextEditingController controller, String label, IconData icon,
      {TextInputType? keyboardType, FocusNode? focusNode, int maxLines = 1}) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    return TextField(
      controller: controller,
      focusNode: focusNode,
      keyboardType: maxLines > 1 ? TextInputType.multiline : keyboardType,
      maxLines: maxLines,
      style: TextStyle(
          color: isDark ? Colors.white : Colors.black87, fontSize: 14),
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
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(16),
          borderSide: const BorderSide(color: Colors.blueAccent, width: 2),
        ),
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
