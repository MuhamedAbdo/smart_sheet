import 'dart:async';

import 'package:flutter/material.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:uuid/uuid.dart';
import '../color/cmyk.dart';
import '../color/color_mixing_engine.dart';
import '../services/sync_service.dart';
import '../services/supabase_manager.dart';

/// يحمّل سجل العملاء من صندوق savedSheetSizes
Future<Map<String, List<Map<String, String>>>> _loadCustomerCatalog() async {
  final catalog = <String, List<Map<String, String>>>{};
  try {
    final box = Hive.isBoxOpen('savedSheetSizes')
        ? Hive.box('savedSheetSizes')
        : await Hive.openBox('savedSheetSizes');
    final seenItemIds = <String, Set<String>>{};
    for (final value in box.values) {
      if (value is! Map) continue;
      final clientName = value['clientName']?.toString().trim() ?? '';
      if (clientName.isEmpty) continue;
      catalog.putIfAbsent(clientName, () => []);
      if (value['isClientRecord'] == true) continue;
      final code = value['productCode']?.toString().trim() ?? '';
      final name = value['productName']?.toString().trim() ?? '';
      final itemId = code.isNotEmpty
          ? code
          : (value['sync_id'] ?? value['id'] ?? value.hashCode).toString();
      final seen = seenItemIds.putIfAbsent(clientName, () => {});
      if (seen.add(itemId)) {
        catalog[clientName]!.add({
          'name': name.isNotEmpty ? name : code,
          'code': code,
        });
      }
    }
    for (final items in catalog.values) {
      items.sort((a, b) => a['name']!.compareTo(b['name']!));
    }
    final sorted = Map.fromEntries(
      catalog.entries.toList()..sort((a, b) => a.key.compareTo(b.key)),
    );
    return sorted;
  } catch (e) {
    debugPrint('⚠️ _loadCustomerCatalog: $e');
    return catalog;
  }
}

String _formatTimestamp(String? iso) {
  if (iso == null) return 'غير مسجل';
  try {
    final dt = DateTime.parse(iso);
    return '${dt.day}/${dt.month}/${dt.year} ${dt.hour}:${dt.minute.toString().padLeft(2, '0')}';
  } catch (_) {
    return iso;
  }
}

class ColorVaultScreen extends StatefulWidget {
  const ColorVaultScreen({super.key});
  @override
  State<ColorVaultScreen> createState() => _ColorVaultScreenState();
}

class _ColorVaultScreenState extends State<ColorVaultScreen> {
  String _q = '';
  @override
  Widget build(BuildContext context) {
    final box = Hive.box('color_vault');
    final verBox = Hive.box('color_versions');
    return Scaffold(
      appBar: AppBar(title: const Text('خزنة الألوان')),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(8),
            child: TextField(
                onChanged: (v) => setState(() => _q = v),
                decoration: const InputDecoration(labelText: 'بحث')),
          ),
          Expanded(
            child: ValueListenableBuilder(
              valueListenable: box.listenable(),
              builder: (context, Box b, _) {
                final keys = b.keys.where((k) {
                  final v = b.get(k) as Map;
                  return (v['name'] ?? '')
                      .toString()
                      .toLowerCase()
                      .contains(_q.toLowerCase());
                }).toList();
                if (keys.isEmpty) {
                  return const Center(child: Text('لا توجد ألوان محفوظة'));
                }
                return ListView.builder(
                  itemCount: keys.length,
                  itemBuilder: (context, i) {
                    final v = b.get(keys[i]) as Map;
                    final hex = v['hex'] ?? 'FFFFFF';
                    final tintingTech =
                        v['tinting_technician_name']?.toString().trim();
                    final customerName = v['customer_name']?.toString().trim();
                    final displayTech = tintingTech?.isNotEmpty == true
                        ? tintingTech
                        : (v['technician_name']?.toString().trim() ??
                            'غير مسجل');
                    return Card(
                      margin: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 4),
                      child: ListTile(
                        title: Text(v['name'] ?? ''),
                        subtitle: Text(
                            '$hex • $displayTech${customerName?.isNotEmpty == true ? ' • $customerName' : ''}'),
                        leading: Container(
                            width: 48,
                            height: 48,
                            decoration: BoxDecoration(
                              color: Color(
                                  int.parse('0xFF${hex.replaceAll('#', '')}')),
                              borderRadius: BorderRadius.circular(6),
                            )),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              icon: const Icon(Icons.edit, size: 20),
                              onPressed: () => _editColor(context, keys[i],
                                  Map<String, dynamic>.from(v)),
                            ),
                            IconButton(
                              icon: const Icon(Icons.delete, size: 20),
                              onPressed: () => _deleteColor(context, keys[i]),
                            ),
                          ],
                        ),
                        onTap: () => _showColorDetail(
                          context,
                          keys[i],
                          Map<String, dynamic>.from(v),
                          verBox,
                        ),
                      ),
                    );
                  },
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  void _deleteColor(BuildContext context, dynamic key) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('حذف اللون'),
        content: const Text('هل أنت متأكد من حذف هذا اللون؟'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(_, false),
            child: const Text('إلغاء'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(_, true),
            child: const Text('حذف'),
          ),
        ],
      ),
    );
    if (confirmed == true && context.mounted) {
      final box = Hive.box('color_vault');
      final verBox = Hive.box('color_versions');

      // جمع معرفات المزامنة قبل الحذف لإرسال عمليات الحذف للسيرفر
      final colorRecord = box.get(key);
      final colorSyncId =
          colorRecord is Map ? colorRecord['sync_id']?.toString() : null;
      final versionsToDelete = verBox.keys.where((k) {
        final v = verBox.get(k);
        return v is Map &&
            (v['color_id'] == key ||
                (colorSyncId != null &&
                    v['color_sync_id']?.toString() == colorSyncId));
      }).toList();
      final versionSyncIds = versionsToDelete
          .map((k) => (verBox.get(k) as Map)['sync_id']?.toString())
          .whereType<String>()
          .where((s) => s.isNotEmpty)
          .toList();

      await box.delete(key);
      // حذف الإصدارات المرتبطة
      if (versionsToDelete.isNotEmpty) {
        await verBox.deleteAll(versionsToDelete);
      }

      // حذف السحابي عبر طابور المزامنة (يُتجاهل محلياً إذا لم يسبق رفعه)
      // try/catch: Supabase قد لا يكون مهيأً في بيئات الاختبار
      try {
        if (colorSyncId != null && colorSyncId.isNotEmpty) {
          unawaited(SyncService.instance.deleteColorVaultColor(colorSyncId,
              versionSyncIds: versionSyncIds));
        } else {
          for (final vid in versionSyncIds) {
            unawaited(SyncService.instance.pushToQueue(
              kColorVaultVersionsTable,
              {'sync_id': vid},
              operation: 'delete',
            ));
          }
        }
      } catch (_) {}

      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('تم حذف اللون')),
        );
      }
    }
  }

  void _editColor(BuildContext context, dynamic key, Map<String, dynamic> v) {
    final c = v['c'] as int?;
    final m = v['m'] as int?;
    final y = v['y'] as int?;
    final k = v['k'] as int?;
    if (c == null || m == null || y == null || k == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('بيانات CMYK غير صالحة')),
      );
      return;
    }
    final formula = CMYK(c, m, y, k);
    final targetRgb = v['target_rgb'] as List<int>?;
    if (!context.mounted) return;
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => ColorEditScreen(
          colorKey: key,
          originalCmyk: formula,
          targetRgb: targetRgb,
          originalName: v['name']?.toString(),
          originalCustomer: v['customer_name']?.toString(),
          originalItemName: v['customer_item_name']?.toString(),
          originalItemCode: v['customer_item_code']?.toString(),
          originalTechnician: v['tinting_technician_name']?.toString(),
        ),
      ),
    );
  }

  void _showColorDetail(
    BuildContext context,
    dynamic key,
    Map<String, dynamic> v,
    Box verBox,
  ) {
    final ver =
        verBox.values.where((x) => (x as Map)['color_id'] == key).toList();
    final vv = ver.isNotEmpty ? ver.last as Map : null;
    final hex = v['hex'] ?? 'FFFFFF';
    final tintingTech = v['tinting_technician_name']?.toString().trim();
    final customerName = v['customer_name']?.toString().trim();
    final itemName = v['customer_item_name']?.toString().trim();
    final itemCode = v['customer_item_code']?.toString().trim();
    final displayTech = tintingTech?.isNotEmpty == true
        ? tintingTech
        : (v['technician_name']?.toString().trim() ?? 'غير مسجل');
    final displayItem = itemName?.isNotEmpty == true
        ? (itemCode?.isNotEmpty == true
            ? '$itemName ($itemCode)'
            : itemName ?? '')
        : '';
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => Scaffold(
          appBar: AppBar(title: Text(v['name'] ?? '')),
          body: Column(
            children: [
              // نصف الشاشة العلوي - حاوية اللون
              Expanded(
                flex: 1,
                child: Container(
                  width: double.infinity,
                  color: Color(int.parse('0xFF${hex.replaceAll('#', '')}')),
                ),
              ),
              // النصف السفلي - البيانات
              Expanded(
                flex: 1,
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('HEX: $hex',
                          style: const TextStyle(
                              fontSize: 18, fontWeight: FontWeight.bold)),
                      if (vv != null)
                        Text(
                            'CMYK: C:${vv['c']} M:${vv['m']} Y:${vv['y']} K:${vv['k']}',
                            style: const TextStyle(fontSize: 16)),
                      const SizedBox(height: 16),
                      const Text('بيانات التضريبة',
                          style: TextStyle(
                              fontSize: 18, fontWeight: FontWeight.bold)),
                      const SizedBox(height: 8),
                      Text('فني: $displayTech',
                          style: const TextStyle(fontSize: 16)),
                      if (customerName?.isNotEmpty == true) ...[
                        Text('العميل: $customerName',
                            style: const TextStyle(fontSize: 16)),
                        if (displayItem.isNotEmpty)
                          Text('الصنف: $displayItem',
                              style: const TextStyle(fontSize: 16)),
                      ],
                      Text('بريد: ${v['technician_email'] ?? 'غير مسجل'}',
                          style: const TextStyle(fontSize: 16)),
                      Text(
                          'وقت: ${_formatTimestamp(v['created_at'] as String?)}',
                          style: const TextStyle(fontSize: 16)),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// شاشة تعديل اللون - مطابقة لشاشة تضريب الكاميرا مع خيارات الحفظ
class ColorEditScreen extends StatefulWidget {
  final dynamic colorKey;
  final CMYK originalCmyk;
  final List<int>? targetRgb;
  final String? originalName;
  final String? originalCustomer;
  final String? originalItemName;
  final String? originalItemCode;
  final String? originalTechnician;

  const ColorEditScreen({
    super.key,
    required this.colorKey,
    required this.originalCmyk,
    this.targetRgb,
    this.originalName,
    this.originalCustomer,
    this.originalItemName,
    this.originalItemCode,
    this.originalTechnician,
  });

  @override
  State<ColorEditScreen> createState() => _ColorEditScreenState();
}

class _ColorEditScreenState extends State<ColorEditScreen> {
  late CMYK _formula;

  @override
  void initState() {
    super.initState();
    _formula = CMYK(
      widget.originalCmyk.c,
      widget.originalCmyk.m,
      widget.originalCmyk.y,
      widget.originalCmyk.k,
    );
  }

  void _updateComponent(int index, int value) {
    final c = index == 0 ? value : _formula.c;
    final m = index == 1 ? value : _formula.m;
    final y = index == 2 ? value : _formula.y;
    final k = index == 3 ? value : _formula.k;
    setState(() => _formula = CMYK(c, m, y, k));
  }

  void _confirmSave(bool replace) async {
    final nameController = TextEditingController(
        text: widget.originalName ?? 'لون ${_formula.toHex()}');
    final technicianController =
        TextEditingController(text: widget.originalTechnician ?? '');
    final catalog = await _loadCustomerCatalog();
    if (!mounted) return;
    String? selectedCustomer = widget.originalCustomer?.isNotEmpty == true
        ? widget.originalCustomer
        : null;
    int? selectedItemIndex;
    if (selectedCustomer != null) {
      final items = catalog[selectedCustomer] ?? [];
      final idx = items.indexWhere(
        (item) =>
            item['name'] == widget.originalItemName &&
            item['code'] == widget.originalItemCode,
      );
      if (idx >= 0) selectedItemIndex = idx;
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) {
          final items = selectedCustomer == null
              ? const <Map<String, String>>[]
              : catalog[selectedCustomer] ?? const <Map<String, String>>[];
          if (selectedItemIndex != null && selectedItemIndex! >= items.length) {
            selectedItemIndex = null;
          }
          return AlertDialog(
            title: Text(replace ? 'استبدال اللون' : 'حفظ نسخة جديدة'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                      key: const ValueKey('color_name_field'),
                      controller: nameController,
                      decoration:
                          const InputDecoration(labelText: 'اسم اللون')),
                  const SizedBox(height: 8),
                  DropdownButtonFormField<String>(
                    initialValue: selectedCustomer,
                    decoration:
                        const InputDecoration(labelText: 'العميل (اختياري)'),
                    items: catalog.keys
                        .map((name) => DropdownMenuItem(
                              value: name,
                              child: Text(name),
                            ))
                        .toList(),
                    onChanged: (value) => setDlgState(() {
                      selectedCustomer = value;
                      selectedItemIndex = null;
                    }),
                  ),
                  const SizedBox(height: 8),
                  DropdownButtonFormField<int>(
                    key: ValueKey(selectedCustomer),
                    initialValue: selectedItemIndex,
                    decoration:
                        const InputDecoration(labelText: 'الصنف (اختياري)'),
                    items: [
                      for (var i = 0; i < items.length; i++)
                        DropdownMenuItem(
                          value: i,
                          child: Text(
                            items[i]['code']?.isNotEmpty == true
                                ? '${items[i]['name']} (${items[i]['code']})'
                                : items[i]['name']!,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                    ],
                    onChanged: selectedCustomer == null
                        ? null
                        : (value) =>
                            setDlgState(() => selectedItemIndex = value),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                      key: const ValueKey('tinting_technician_field'),
                      controller: technicianController,
                      decoration: const InputDecoration(
                          labelText: 'اسم الفني (اختياري)')),
                ],
              ),
            ),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: const Text('إلغاء')),
              ElevatedButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('حفظ'),
              ),
            ],
          );
        },
      ),
    );
    if (confirmed != true) return;

    try {
      final box = Hive.box('color_vault');
      final verBox = Hive.box('color_versions');
      final manualTechnician = technicianController.text.trim();
      final selectedItem = (selectedCustomer != null &&
              selectedItemIndex != null &&
              selectedItemIndex! < (catalog[selectedCustomer]?.length ?? 0))
          ? catalog[selectedCustomer]![selectedItemIndex!]
          : null;
      final expectedRgb = _formula.toRGB();
      final expectedHex = _formula.toHex();
      final nowIso = DateTime.now().toIso8601String();

      // معرفات المزامنة المشتركة بين الأجهزة
      final factoryId = await SupabaseManager.getFactoryId();
      final dynamic existingColorRecord =
          replace ? box.get(widget.colorKey) : null;
      final existingSyncId = existingColorRecord is Map
          ? existingColorRecord['sync_id']?.toString()
          : null;
      final colorSyncId =
          (existingSyncId != null && existingSyncId.trim().isNotEmpty)
              ? existingSyncId
              : const Uuid().v4();
      final versionSyncId = const Uuid().v4();

      final newVersion = {
        'sync_id': versionSyncId,
        'color_id': replace ? widget.colorKey : null,
        'c': _formula.c,
        'm': _formula.m,
        'y': _formula.y,
        'k': _formula.k,
        'expected_rgb': expectedRgb,
        'expected_hex': expectedHex,
        'white_ink_enabled': false,
        'white_percentage': 0.0,
        'customer_name': selectedCustomer,
        'customer_item_name': selectedItem?['name'],
        'customer_item_code': selectedItem?['code'],
        'tinting_technician_name':
            manualTechnician.isEmpty ? null : manualTechnician,
        'version': 1,
        'created_at': nowIso,
      };

      if (replace) {
        final updatedColorRecord = <String, dynamic>{
          'sync_id': colorSyncId,
          'name': nameController.text,
          'hex': expectedHex,
          'rgb': widget.targetRgb ?? _formula.toRGB(),
          'target_rgb': widget.targetRgb ?? _formula.toRGB(),
          'target_hex': _formula.toHex(),
          'expected_rgb': expectedRgb,
          'expected_hex': expectedHex,
          'c': _formula.c,
          'm': _formula.m,
          'y': _formula.y,
          'k': _formula.k,
          'white_ink_enabled': false,
          'white_percentage': 0.0,
          'latest_version': 1,
          'technician_user_id': null,
          'technician_name': null,
          'technician_email': null,
          'department_name': null,
          'factory_id': factoryId,
          'customer_name': selectedCustomer,
          'customer_item_name': selectedItem?['name'],
          'customer_item_code': selectedItem?['code'],
          'tinting_technician_name':
              manualTechnician.isEmpty ? null : manualTechnician,
          'created_at': nowIso,
        };
        await box.put(widget.colorKey, updatedColorRecord);
        // حذف الإصدارات القديمة (محلياً وعلى السيرفر للإصدارات المرفوعة سابقاً)
        final oldVersions = verBox.keys.where((k) {
          final v = verBox.get(k);
          return v is Map &&
              (v['color_id'] == widget.colorKey ||
                  v['color_sync_id']?.toString() == colorSyncId);
        }).toList();
        final oldVersionSyncIds = oldVersions
            .map((k) => (verBox.get(k) as Map)['sync_id']?.toString())
            .whereType<String>()
            .where((s) => s.isNotEmpty)
            .toList();
        if (oldVersions.isNotEmpty) {
          await verBox.deleteAll(oldVersions);
        }
        try {
          for (final vid in oldVersionSyncIds) {
            unawaited(SyncService.instance.pushToQueue(
              kColorVaultVersionsTable,
              {'sync_id': vid},
              operation: 'delete',
            ));
          }
        } catch (_) {}
        newVersion['color_id'] = widget.colorKey;
        newVersion['color_sync_id'] = colorSyncId;
        await verBox.add(newVersion);
        // رفع التعديل والسيرفر عبر طابور المزامنة
        try {
          unawaited(
              SyncService.instance.queueColorVaultColor(updatedColorRecord));
          unawaited(SyncService.instance
              .queueColorVaultVersion(Map<String, dynamic>.from(newVersion)));
        } catch (_) {}
      } else {
        final newColorSyncId = const Uuid().v4();
        final newColorRecord = <String, dynamic>{
          'sync_id': newColorSyncId,
          'name': nameController.text,
          'hex': expectedHex,
          'rgb': widget.targetRgb ?? _formula.toRGB(),
          'target_rgb': widget.targetRgb ?? _formula.toRGB(),
          'target_hex': _formula.toHex(),
          'expected_rgb': expectedRgb,
          'expected_hex': expectedHex,
          'c': _formula.c,
          'm': _formula.m,
          'y': _formula.y,
          'k': _formula.k,
          'white_ink_enabled': false,
          'white_percentage': 0.0,
          'latest_version': 1,
          'technician_user_id': null,
          'technician_name': null,
          'technician_email': null,
          'department_name': null,
          'factory_id': factoryId,
          'customer_name': selectedCustomer,
          'customer_item_name': selectedItem?['name'],
          'customer_item_code': selectedItem?['code'],
          'tinting_technician_name':
              manualTechnician.isEmpty ? null : manualTechnician,
          'created_at': nowIso,
        };
        final newKey = await box.add(newColorRecord);
        newVersion['color_id'] = newKey;
        newVersion['color_sync_id'] = newColorSyncId;
        await verBox.add(newVersion);
        // رفع النسخة الجديدة والسيرفر عبر طابور المزامنة
        try {
          unawaited(SyncService.instance.queueColorVaultColor(newColorRecord));
          unawaited(SyncService.instance
              .queueColorVaultVersion(Map<String, dynamic>.from(newVersion)));
        } catch (_) {}
      }

      if (mounted) {
        Navigator.pop(context);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(replace ? 'تم استبدال اللون' : 'تم حفظ نسخة جديدة'),
          ),
        );
      }
    } catch (e, st) {
      debugPrint('❌ Failed to save edited color: $e\n$st');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('تعذر الحفظ: $e')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final predicted = ColorMixingEngine.forwardMix(_formula);
    final labels = ['C — سماوي', 'M — ماجنتا', 'Y — أصفر', 'K — أسود'];
    final colors = [Colors.cyan, Colors.pink, Colors.yellow, Colors.black];
    final values = [_formula.c, _formula.m, _formula.y, _formula.k];
    return Scaffold(
      appBar: AppBar(
        title: const Text('تعديل اللون'),
        actions: [
          IconButton(
            icon: const Icon(Icons.save),
            onPressed: () => _confirmSave(true),
            tooltip: 'استبدال',
          ),
          IconButton(
            icon: const Icon(Icons.copy),
            onPressed: () => _confirmSave(false),
            tooltip: 'حفظ نسخة',
          ),
        ],
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          children: [
            Container(
                width: 80,
                height: 80,
                color: Color.fromRGBO(
                    predicted[0], predicted[1], predicted[2], 1)),
            Text('RGB: ${predicted[0]}, ${predicted[1]}, ${predicted[2]}'),
            const SizedBox(height: 12),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                Column(children: [
                  const Text('مستهدف'),
                  Container(
                      width: 60,
                      height: 60,
                      color: Color.fromRGBO(
                          widget.targetRgb?[0] ?? 0,
                          widget.targetRgb?[1] ?? 0,
                          widget.targetRgb?[2] ?? 0,
                          1))
                ]),
                Column(children: [
                  const Text('متوقع'),
                  Container(
                      width: 60,
                      height: 60,
                      color: Color.fromRGBO(
                          predicted[0], predicted[1], predicted[2], 1))
                ]),
              ],
            ),
            const SizedBox(height: 8),
            Text(
                'C:${_formula.c} M:${_formula.m} Y:${_formula.y} K:${_formula.k}'),
            for (int i = 0; i < 4; i++) ...[
              Row(
                children: [
                  Text(labels[i],
                      style: TextStyle(
                          color: colors[i], fontWeight: FontWeight.bold)),
                  const SizedBox(width: 8),
                  Text('${values[i]}',
                      style: const TextStyle(fontWeight: FontWeight.bold)),
                ],
              ),
              Slider(
                activeColor: colors[i],
                value: values[i].toDouble(),
                min: 0,
                max: 100,
                onChanged: (v) => _updateComponent(i, v.round()),
              ),
            ],
            ElevatedButton(
              onPressed: () {
                final normalized = normalizeTo100(_formula);
                setState(() => _formula = normalized);
              },
              child: const Text('ضبط النسب 100%'),
            ),
            const SizedBox(height: 16),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('إلغاء')),
                ElevatedButton(
                  onPressed: () => _confirmSave(true),
                  child: const Text('استبدال'),
                ),
                ElevatedButton(
                  onPressed: () => _confirmSave(false),
                  child: const Text('حفظ نسخة'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
