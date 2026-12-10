// lib/src/screens/flexo/color_detail_screen.dart

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:uuid/uuid.dart';
import 'color_palette_screen.dart';
import '../services/auth_service.dart';
import '../services/sync_service.dart';

class ColorDetailScreen extends StatefulWidget {
  final CMYK originalCmyk;
  final List<int>? targetRgb;

  @visibleForTesting
  final Box<dynamic>? colorVaultBoxOverride;
  @visibleForTesting
  final Box<dynamic>? colorVersionsBoxOverride;
  @visibleForTesting
  final Map<String, String?> Function()? metadataResolver;
  @visibleForTesting
  final Map<String, List<Map<String, String>>>? customerCatalogOverride;

  const ColorDetailScreen({
    super.key,
    required this.originalCmyk,
    this.targetRgb,
    this.colorVaultBoxOverride,
    this.colorVersionsBoxOverride,
    this.metadataResolver,
    this.customerCatalogOverride,
  });

  /// يحمّل سجل العملاء من صندوق savedSheetSizes:
  /// المفتاح = اسم العميل، والقيمة = قائمة الأصناف (name/code).
  @visibleForTesting
  static Future<Map<String, List<Map<String, String>>>>
      loadCustomerCatalog() async {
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
      debugPrint('⚠️ ColorDetailScreen.loadCustomerCatalog: $e');
      return catalog;
    }
  }

  static List<int> calculateFinalRgb(CMYK original, double whitePercentage) {
    final List<int> rgb = original.toRGB();
    if (whitePercentage <= 0) {
      return rgb;
    }
    final double wp = whitePercentage / 100.0;
    final double lp = 1.0 - wp;
    return [
      (rgb[0] * lp + 255 * wp).round().clamp(0, 255).toInt(),
      (rgb[1] * lp + 255 * wp).round().clamp(0, 255).toInt(),
      (rgb[2] * lp + 255 * wp).round().clamp(0, 255).toInt(),
    ];
  }

  static String rgbToHex(List<int> rgb) {
    final int r = rgb[0].clamp(0, 255).toInt();
    final int g = rgb[1].clamp(0, 255).toInt();
    final int b = rgb[2].clamp(0, 255).toInt();
    return '#${r.toRadixString(16).padLeft(2, '0')}'
            '${g.toRadixString(16).padLeft(2, '0')}'
            '${b.toRadixString(16).padLeft(2, '0')}'
        .toUpperCase();
  }

  @override
  State<ColorDetailScreen> createState() => _ColorDetailScreenState();
}

class _ColorDetailScreenState extends State<ColorDetailScreen> {
  late CMYK _formula;
  bool _showWhiteInk = false;
  double _whitePercentage = 0.0;

  @override
  void initState() {
    super.initState();
    _formula = CMYK(
      widget.originalCmyk.c,
      widget.originalCmyk.m,
      widget.originalCmyk.y,
      widget.originalCmyk.k,
    );
    _whitePercentage = _suggestWhitePercentage(_formula);
  }

  double _suggestWhitePercentage(CMYK cmyk) {
    // اقتراح ذكي لنسبة الحبر الأبيض
    if (cmyk.k >= 70 && cmyk.c < 20 && cmyk.m < 20 && cmyk.y < 20) {
      return 30.0; // رمادي فاتح
    }
    if (cmyk.c >= 50 && cmyk.m >= 30) {
      return 20.0; // أرجواني فاتح → لبني
    }
    if (cmyk.c >= 60 && cmyk.m < 20 && cmyk.y < 20) {
      return 25.0; // أزرق فاتح → لبني
    }
    if (cmyk.c >= 40 && cmyk.y >= 40) {
      return 15.0; // أخضر فاتح
    }
    return 0.0;
  }

  Color _calculateFinalColor(CMYK original, double whitePercentage) {
    if (whitePercentage <= 0) {
      return Color.fromRGBO(
        original.toRGB()[0],
        original.toRGB()[1],
        original.toRGB()[2],
        1.0,
      );
    }

    List<int> rgb = original.toRGB();
    double wp = whitePercentage / 100.0;
    double lp = 1.0 - wp;

    int r = (rgb[0] * lp + 255 * wp).round().clamp(0, 255).toInt();
    int g = (rgb[1] * lp + 255 * wp).round().clamp(0, 255).toInt();
    int b = (rgb[2] * lp + 255 * wp).round().clamp(0, 255).toInt();

    return Color.fromRGBO(r, g, b, 1.0);
  }

  @override
  Widget build(BuildContext context) {
    List<int> rgb = _formula.toRGB();
    Color originalColor = Color.fromRGBO(rgb[0], rgb[1], rgb[2], 1.0);
    Color finalColor = _showWhiteInk
        ? _calculateFinalColor(_formula, _whitePercentage)
        : originalColor;

    CMYK normalized = normalizeTo100(_formula);
    int actualTotal = _formula.c + _formula.m + _formula.y + _formula.k;

    return Scaffold(
      backgroundColor: finalColor,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        leading: IconButton(
          icon: const Icon(Icons.close, color: Colors.white),
          onPressed: () => Navigator.of(context).pop(),
        ),
      ),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(20.0),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              Card(
                color: finalColor.computeLuminance() > 0.5
                    ? Colors.black54
                    : Colors.white30,
                child: Padding(
                  padding: const EdgeInsets.all(16.0),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'القراءة الرقمية',
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          color: Colors.white,
                          fontSize: 16,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        'CMYK: C:${_formula.c}% M:${_formula.m}% Y:${_formula.y}% K:${_formula.k}%',
                        style:
                            const TextStyle(color: Colors.white, fontSize: 15),
                      ),
                      Text(
                        'المجموع: $actualTotal%',
                        style: const TextStyle(
                            color: Colors.white70, fontSize: 14),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        'نسبة خلط الحبر المائي: C:${normalized.c}% M:${normalized.m}% Y:${normalized.y}% K:${normalized.k}%',
                        style: const TextStyle(
                          color: Colors.yellow,
                          fontSize: 14,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 10),
                      Text(
                        'HEX: ${_formula.toHex()}',
                        style:
                            const TextStyle(color: Colors.white, fontSize: 14),
                      ),
                      Text(
                        'RGB: R:${rgb[0]} G:${rgb[1]} B:${rgb[2]}',
                        style:
                            const TextStyle(color: Colors.white, fontSize: 14),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 20),
              ElevatedButton.icon(
                onPressed: () {
                  setState(() {
                    _showWhiteInk = !_showWhiteInk;
                    if (!_showWhiteInk) _whitePercentage = 0;
                  });
                },
                icon: const Icon(Icons.opacity, color: Colors.white),
                label: Text(
                  _showWhiteInk ? 'إخفاء الحبر الأبيض' : 'أضف حبر أبيض',
                  style: const TextStyle(color: Colors.white),
                ),
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.blueGrey,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8),
                  ),
                ),
              ),
              if (_showWhiteInk) ...[
                const SizedBox(height: 16),
                Text(
                  'نسبة الحبر الأبيض: ${_whitePercentage.toInt()}%',
                  style: const TextStyle(color: Colors.white, fontSize: 16),
                ),
                Slider(
                  value: _whitePercentage,
                  min: 0,
                  max: 100,
                  activeColor: Colors.white,
                  inactiveColor: Colors.white.withValues(alpha: 0.3),
                  onChanged: (value) {
                    setState(() {
                      _whitePercentage = value;
                    });
                  },
                ),
                const SizedBox(height: 12),
                Card(
                  color: Colors.blueGrey.shade900,
                  child: Padding(
                    padding: const EdgeInsets.all(12.0),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'الخلطة النهائية المقترحة:',
                          style: TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          'أبيض: ${_whitePercentage.toInt()}%',
                          style: const TextStyle(
                              color: Colors.white, fontSize: 15),
                        ),
                        Text(
                          'سيان: ${(normalized.c * (100 - _whitePercentage) / 100).toInt()}%',
                          style: const TextStyle(
                              color: Colors.white, fontSize: 15),
                        ),
                        Text(
                          'ماچنتا: ${(normalized.m * (100 - _whitePercentage) / 100).toInt()}%',
                          style: const TextStyle(
                              color: Colors.white, fontSize: 15),
                        ),
                        Text(
                          'أصفر: ${(normalized.y * (100 - _whitePercentage) / 100).toInt()}%',
                          style: const TextStyle(
                              color: Colors.white, fontSize: 15),
                        ),
                        Text(
                          'أسود: ${(normalized.k * (100 - _whitePercentage) / 100).toInt()}%',
                          style: const TextStyle(
                              color: Colors.white, fontSize: 15),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
              ElevatedButton(
                onPressed: () async {
                  final previewHex = ColorDetailScreen.rgbToHex(
                    ColorDetailScreen.calculateFinalRgb(
                      _formula,
                      _showWhiteInk ? _whitePercentage : 0.0,
                    ),
                  );
                  final nameController =
                      TextEditingController(text: 'لون $previewHex');
                  final technicianController = TextEditingController();
                  final catalog = widget.customerCatalogOverride ??
                      await ColorDetailScreen.loadCustomerCatalog();
                  if (!context.mounted) return;
                  String? selectedCustomer;
                  int? selectedItemIndex;
                  await showDialog(
                    context: context,
                    builder: (ctx) =>
                        StatefulBuilder(builder: (ctx, setDlgState) {
                      final items = selectedCustomer == null
                          ? const <Map<String, String>>[]
                          : catalog[selectedCustomer] ??
                              const <Map<String, String>>[];
                      if (selectedItemIndex != null &&
                          selectedItemIndex! >= items.length) {
                        selectedItemIndex = null;
                      }
                      return AlertDialog(
                        title: const Text('حفظ اللون'),
                        content: SingleChildScrollView(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              TextField(
                                  key: const ValueKey('color_name_field'),
                                  controller: nameController,
                                  decoration: const InputDecoration(
                                      labelText: 'اسم اللون')),
                              const SizedBox(height: 8),
                              DropdownButtonFormField<String>(
                                initialValue: selectedCustomer,
                                decoration: const InputDecoration(
                                    labelText: 'العميل (اختياري)'),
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
                                decoration: const InputDecoration(
                                    labelText: 'الصنف (اختياري)'),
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
                                    : (value) => setDlgState(
                                          () => selectedItemIndex = value,
                                        ),
                              ),
                              const SizedBox(height: 8),
                              TextField(
                                  key: const ValueKey(
                                      'tinting_technician_field'),
                                  controller: technicianController,
                                  decoration: const InputDecoration(
                                      labelText: 'اسم الفني (اختياري)')),
                            ],
                          ),
                        ),
                        actions: [
                          TextButton(
                              onPressed: () => Navigator.pop(ctx),
                              child: const Text('إلغاء')),
                          ElevatedButton(
                            onPressed: () async {
                              try {
                                final box = widget.colorVaultBoxOverride ??
                                    Hive.box('color_vault');
                                final verBox =
                                    widget.colorVersionsBoxOverride ??
                                        Hive.box('color_versions');
                                final resolvedMeta =
                                    widget.metadataResolver?.call();
                                final email = resolvedMeta != null
                                    ? null
                                    : AuthService()
                                        .currentUserEmail
                                        ?.trim()
                                        .toLowerCase();
                                Map<String, dynamic>? worker;
                                for (final boxName in [
                                  'workers',
                                  'workers_flexo',
                                  'workers_production',
                                  'workers_staple'
                                ]) {
                                  try {
                                    final b = Hive.box(boxName);
                                    for (final k in b.keys) {
                                      final w = b.get(k);
                                      if (w is Map &&
                                          (w['email']
                                                  ?.toString()
                                                  .trim()
                                                  .toLowerCase() ==
                                              email)) {
                                        worker = Map<String, dynamic>.from(w);
                                        break;
                                      }
                                    }
                                  } catch (_) {}
                                  if (worker != null) break;
                                }
                                final techName = resolvedMeta != null
                                    ? resolvedMeta['technician_name']
                                    : worker?['name']?.toString();
                                final dept = resolvedMeta != null
                                    ? resolvedMeta['department_name']
                                    : worker?['department']?.toString();
                                final resolvedTargetRgb = List<int>.from(
                                  widget.targetRgb ?? _formula.toRGB(),
                                );
                                final resolvedTargetHex =
                                    ColorDetailScreen.rgbToHex(
                                        resolvedTargetRgb);
                                final effectiveWhitePct =
                                    _showWhiteInk ? _whitePercentage : 0.0;
                                final expectedRgb =
                                    ColorDetailScreen.calculateFinalRgb(
                                  _formula,
                                  effectiveWhitePct,
                                );
                                final expectedHex =
                                    ColorDetailScreen.rgbToHex(expectedRgb);
                                final selectedItem =
                                    (selectedCustomer != null &&
                                            selectedItemIndex != null &&
                                            selectedItemIndex! <
                                                (catalog[selectedCustomer]
                                                        ?.length ??
                                                    0))
                                        ? catalog[selectedCustomer]![
                                            selectedItemIndex!]
                                        : null;
                                final manualTechnician =
                                    technicianController.text.trim();
                                final nowIso = DateTime.now().toIso8601String();
                                // sync_id مشترك بين الأجهزة (مفاتيح Hive محلية تختلف)
                                final colorSyncId = const Uuid().v4();
                                final versionSyncId = const Uuid().v4();
                                final colorRecord = <String, dynamic>{
                                  'sync_id': colorSyncId,
                                  'name': nameController.text,
                                  'hex': expectedHex,
                                  'rgb': resolvedTargetRgb,
                                  'target_rgb': resolvedTargetRgb,
                                  'target_hex': resolvedTargetHex,
                                  'expected_rgb': expectedRgb,
                                  'expected_hex': expectedHex,
                                  'c': _formula.c,
                                  'm': _formula.m,
                                  'y': _formula.y,
                                  'k': _formula.k,
                                  'white_ink_enabled': _showWhiteInk,
                                  'white_percentage': effectiveWhitePct,
                                  'latest_version': 1,
                                  'technician_user_id': resolvedMeta != null
                                      ? resolvedMeta['technician_user_id']
                                      : AuthService().currentUserId,
                                  'technician_name': techName,
                                  'technician_email': resolvedMeta != null
                                      ? resolvedMeta['technician_email']
                                      : AuthService().currentUserEmail,
                                  'department_name': dept,
                                  'factory_id': resolvedMeta != null
                                      ? resolvedMeta['factory_id']
                                      : AuthService().factoryId,
                                  'customer_name': selectedCustomer,
                                  'customer_item_name': selectedItem?['name'],
                                  'customer_item_code': selectedItem?['code'],
                                  'tinting_technician_name':
                                      manualTechnician.isEmpty
                                          ? null
                                          : manualTechnician,
                                  'created_at': nowIso,
                                };
                                final colorId = await box.add(colorRecord);
                                final versionRecord = <String, dynamic>{
                                  'sync_id': versionSyncId,
                                  'color_sync_id': colorSyncId,
                                  'color_id': colorId,
                                  'c': _formula.c,
                                  'm': _formula.m,
                                  'y': _formula.y,
                                  'k': _formula.k,
                                  'expected_rgb': expectedRgb,
                                  'expected_hex': expectedHex,
                                  'white_ink_enabled': _showWhiteInk,
                                  'white_percentage': effectiveWhitePct,
                                  'customer_name': selectedCustomer,
                                  'customer_item_name': selectedItem?['name'],
                                  'customer_item_code': selectedItem?['code'],
                                  'tinting_technician_name':
                                      manualTechnician.isEmpty
                                          ? null
                                          : manualTechnician,
                                  'version': 1,
                                  'created_at': nowIso,
                                };
                                try {
                                  await verBox.add(versionRecord);
                                } catch (versionError) {
                                  try {
                                    await box.delete(colorId);
                                  } catch (rollbackError) {
                                    debugPrint(
                                      '⚠️ Failed to roll back color_vault record $colorId: $rollbackError',
                                    );
                                  }
                                  rethrow;
                                }
                                // رفع فوري للسحابة عبر طابور المزامنة (Offline-First)
                                // try/catch: Supabase قد لا يكون مهيأً في بيئات الاختبار
                                try {
                                  unawaited(SyncService.instance
                                      .queueColorVaultColor(colorRecord));
                                  unawaited(SyncService.instance
                                      .queueColorVaultVersion(versionRecord));
                                } catch (_) {}
                                if (!ctx.mounted) return;
                                Navigator.pop(ctx);
                                if (mounted) {
                                  Navigator.of(context)
                                      .pushReplacementNamed('/color_vault');
                                }
                              } catch (e, st) {
                                debugPrint(
                                  '❌ Failed to save color to vault: $e\n$st',
                                );
                                if (mounted) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(
                                      content: Text(
                                        'تعذر حفظ اللون في الخزنة: $e',
                                      ),
                                    ),
                                  );
                                }
                              }
                            },
                            child: const Text('حفظ'),
                          ),
                        ],
                      );
                    }),
                  );
                },
                child: const Text('حفظ في الخزنة'),
              ),
              const SizedBox(height: 30),
            ],
          ),
        ),
      ),
    );
  }
}
