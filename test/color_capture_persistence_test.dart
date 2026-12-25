import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:smart_sheet/color/color_mixing_engine.dart';
import 'package:smart_sheet/main.dart' as app_main;
import 'package:image/image.dart' as img;
import 'package:smart_sheet/screens/camera_color_picker_screen.dart';
import 'package:smart_sheet/screens/color_detail_screen.dart';
import 'package:smart_sheet/screens/color_palette_screen.dart';

/// In-memory Box fake: real Hive writes inside a widget test's FakeAsync zone
/// leave pending work that makes Hive.close() hang in tearDown, so the save
/// flow tests inject these instead of touching real boxes.
class _MemoryBox implements Box<dynamic> {
  final Map<dynamic, dynamic> _data = {};
  int _nextKey = 0;

  @override
  Future<int> add(dynamic value) async {
    final key = _nextKey++;
    _data[key] = value;
    return key;
  }

  @override
  Future<void> delete(dynamic key) async {
    _data.remove(key);
  }

  @override
  dynamic get(dynamic key, {dynamic defaultValue}) =>
      _data[key] ?? defaultValue;

  @override
  Iterable<dynamic> get keys => _data.keys;

  @override
  Iterable<dynamic> get values => _data.values;

  @override
  int get length => _data.length;

  @override
  bool get isEmpty => _data.isEmpty;

  @override
  bool get isOpen => true;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FailingVersionBox implements Box<dynamic> {
  @override
  Future<int> add(dynamic value) async {
    await Future<void>.delayed(Duration.zero);
    throw StateError('simulated version write failure');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Lets real Hive file I/O complete (FakeAsync starves it) while pumping
/// frames so dialogs/snackbars rebuild. Bounded to avoid pumpAndSettle hangs
/// when a focused TextField cursor keeps scheduling frames.
Future<void> _settleAfterSave(WidgetTester tester) async {
  for (var i = 0; i < 40; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pump(const Duration(milliseconds: 50));
    if (find.byType(AlertDialog).evaluate().isEmpty) break;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('smart_sheet_color_vault_');
    Hive.init(tempDir.path);
    await Hive.openBox<dynamic>('color_vault');
    await Hive.openBox<dynamic>('color_versions');
  });

  tearDown(() async {
    await Hive.close();
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  testWidgets(
    'CameraColorPickerScreen returns both original targetRgb and user-adjusted formula',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(800, 1200));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      CameraColorPickerResult? capturedResult;
      const targetRgb = [120, 60, 200];
      final initialFormula = CMYK(40, 60, 10, 20);
      final expectedNormalized = normalizeTo100(initialFormula);

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () async {
                  capturedResult =
                      await Navigator.push<CameraColorPickerResult>(
                    context,
                    MaterialPageRoute(
                      builder: (_) => CameraColorPickerScreen(
                        initialRgb: targetRgb,
                        initialFormula: initialFormula,
                      ),
                    ),
                  );
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      await tester.ensureVisible(find.text('ضبط النسب 100%'));
      await tester.tap(find.text('ضبط النسب 100%'));
      await tester.pump();

      await tester.ensureVisible(find.text('تأكيد'));
      await tester.tap(find.text('تأكيد'));
      await tester.pumpAndSettle();

      expect(capturedResult, isNotNull);
      expect(capturedResult!.targetRgb, equals(targetRgb));
      expect(capturedResult!.formula.c, equals(expectedNormalized.c));
      expect(capturedResult!.formula.m, equals(expectedNormalized.m));
      expect(capturedResult!.formula.y, equals(expectedNormalized.y));
      expect(capturedResult!.formula.k, equals(expectedNormalized.k));
    },
  );

  testWidgets(
    'CameraColorPickerScreen samples the image where the user moves the target',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(800, 1200));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final image = img.Image(width: 200, height: 100);
      for (var y = 0; y < image.height; y++) {
        for (var x = 0; x < image.width; x++) {
          image.setPixelRgb(x, y, x < 100 ? 255 : 0, 0, x < 100 ? 0 : 255);
        }
      }

      await tester.pumpWidget(
        MaterialApp(
          home: CameraColorPickerScreen(
            initialImageBytes: Uint8List.fromList(img.encodePng(image)),
          ),
        ),
      );

      expect(find.byIcon(Icons.close), findsOneWidget);
      await tester.dragFrom(
        tester.getCenter(find.byType(Image)),
        const Offset(200, 0),
      );
      await tester.pump();
      await tester.tap(find.text('تحديد اللون'));
      await tester.pumpAndSettle();

      expect(find.text('RGB: 0, 0, 255'), findsOneWidget);
    },
  );

  testWidgets(
    'black K slider stays black and remains visible in dark mode',
    (tester) async {
      final darkTheme = ThemeData.dark();

      await tester.pumpWidget(
        MaterialApp(
          theme: darkTheme,
          home: CameraColorPickerScreen(
            initialRgb: const [36, 33, 32],
            initialFormula: CMYK(5, 5, 5, 96),
          ),
        ),
      );

      final label = tester.widget<Text>(find.text('K — أسود'));
      final sliders = find.byType(Slider);
      expect(label.style?.color, darkTheme.colorScheme.onSurface);
      expect(tester.widget<Slider>(sliders.last).activeColor, Colors.black);
      expect(find.byKey(const ValueKey('black-slider-contrast-track')),
          findsOneWidget);
    },
  );

  testWidgets(
    'ColorPaletteScreen forwards camera targetRgb and formula unchanged without inverseMix',
    (tester) async {
      const targetRgb = [120, 60, 200];
      final customFormula = CMYK(11, 22, 33, 44);
      final recomputed = ColorMixingEngine.inverseMix(targetRgb).formula;
      expect(
        [recomputed.c, recomputed.m, recomputed.y, recomputed.k],
        isNot(equals([11, 22, 33, 44])),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () =>
                    ColorPaletteScreen.openCameraAndNavigateToDetail(
                  context,
                  pickColor: () async => CameraColorPickerResult(
                    targetRgb: targetRgb,
                    formula: customFormula,
                  ),
                ),
                child: const Text('launch'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('launch'));
      await tester.pumpAndSettle();

      expect(
        find.text('CMYK: C:11% M:22% Y:33% K:44%'),
        findsOneWidget,
      );
      final detailWidget =
          tester.widget<ColorDetailScreen>(find.byType(ColorDetailScreen));
      expect(detailWidget.targetRgb, equals(targetRgb));
      expect(detailWidget.originalCmyk.c, equals(11));
      expect(detailWidget.originalCmyk.m, equals(22));
      expect(detailWidget.originalCmyk.y, equals(33));
      expect(detailWidget.originalCmyk.k, equals(44));
    },
  );

  testWidgets(
    'ColorDetailScreen saves independent targetRgb/targetHex and final CMYK + expectedRgb/expectedHex with awaited version link',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(800, 1200));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      const targetRgb = [120, 60, 200];
      final adjustedFormula = CMYK(11, 22, 33, 44);
      final expectedRgb = adjustedFormula.toRGB();
      final expectedHex = adjustedFormula.toHex();
      final vaultBox = _MemoryBox();
      final versionsBox = _MemoryBox();

      await tester.pumpWidget(
        MaterialApp(
          home: ColorDetailScreen(
            originalCmyk: adjustedFormula,
            targetRgb: targetRgb,
            colorVaultBoxOverride: vaultBox,
            colorVersionsBoxOverride: versionsBox,
            metadataResolver: () => const {
              'technician_user_id': null,
              'technician_name': null,
              'technician_email': null,
              'department_name': null,
              'factory_id': null,
            },
          ),
        ),
      );

      await tester.tap(find.text('حفظ في الخزنة'));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('color_name_field')),
        'Custom Vault Blue',
      );
      await tester.tap(find.text('حفظ'));
      await _settleAfterSave(tester);
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('تم حفظ اللون في الخزنة'), findsOneWidget);

      expect(vaultBox.length, equals(1));
      expect(versionsBox.length, equals(1));

      final int colorKey = vaultBox.keys.single as int;
      final savedColor =
          Map<String, dynamic>.from(vaultBox.get(colorKey) as Map);
      final savedVersion =
          Map<String, dynamic>.from(versionsBox.values.single as Map);

      expect(savedColor['name'], equals('Custom Vault Blue'));
      expect(savedColor['target_rgb'], equals(targetRgb));
      expect(savedColor['target_hex'], equals('#783CC8'));
      expect(savedColor['rgb'], equals(targetRgb));
      expect(savedColor['expected_rgb'], equals(expectedRgb));
      expect(savedColor['expected_hex'], equals(expectedHex));
      expect(savedColor['hex'], equals(expectedHex));
      expect(savedColor['c'], equals(11));
      expect(savedColor['m'], equals(22));
      expect(savedColor['y'], equals(33));
      expect(savedColor['k'], equals(44));
      expect(savedColor['white_ink_enabled'], isFalse);
      expect(savedColor['white_percentage'], equals(0.0));
      expect(savedColor['latest_version'], equals(1));

      expect(savedVersion['color_id'], equals(colorKey));
      expect(savedVersion['c'], equals(11));
      expect(savedVersion['m'], equals(22));
      expect(savedVersion['y'], equals(33));
      expect(savedVersion['k'], equals(44));
      expect(savedVersion['expected_rgb'], equals(expectedRgb));
      expect(savedVersion['expected_hex'], equals(expectedHex));
      expect(savedVersion['version'], equals(1));
      expect(
        DateTime.tryParse(savedVersion['created_at'] as String),
        isNotNull,
      );
    },
  );

  testWidgets(
    'ColorDetailScreen white-ink preview adjustment persists matching expected_rgb/expected_hex while keeping target_rgb unchanged',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(800, 1200));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      const targetRgb = [10, 20, 30];
      final formula = CMYK(60, 10, 10, 20); // suggests 25% white ink
      final vaultBox = _MemoryBox();
      final versionsBox = _MemoryBox();

      await tester.pumpWidget(
        MaterialApp(
          home: ColorDetailScreen(
            originalCmyk: formula,
            targetRgb: targetRgb,
            colorVaultBoxOverride: vaultBox,
            colorVersionsBoxOverride: versionsBox,
            metadataResolver: () => const {
              'technician_user_id': null,
              'technician_name': null,
              'technician_email': null,
              'department_name': null,
              'factory_id': null,
            },
          ),
        ),
      );

      await tester.tap(find.text('أضف حبر أبيض'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('حفظ في الخزنة'));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('color_name_field')),
        'Light Cyan Mix',
      );
      await tester.tap(find.text('حفظ'));
      await _settleAfterSave(tester);
      await tester.pump(const Duration(milliseconds: 300));

      final expectedWhiteRgb =
          ColorDetailScreen.calculateFinalRgb(formula, 25.0);
      final expectedWhiteHex = ColorDetailScreen.rgbToHex(expectedWhiteRgb);

      final savedColor = Map<String, dynamic>.from(
        vaultBox.values.single as Map,
      );
      final savedVersion = Map<String, dynamic>.from(
        versionsBox.values.single as Map,
      );

      expect(savedColor['target_rgb'], equals(targetRgb));
      expect(savedColor['target_hex'], equals('#0A141E'));
      expect(savedColor['white_ink_enabled'], isTrue);
      expect(savedColor['white_percentage'], equals(25.0));
      expect(savedColor['expected_rgb'], equals(expectedWhiteRgb));
      expect(savedColor['expected_hex'], equals(expectedWhiteHex));
      expect(savedVersion['expected_rgb'], equals(expectedWhiteRgb));
      expect(savedVersion['expected_hex'], equals(expectedWhiteHex));
      expect(savedVersion['white_ink_enabled'], isTrue);
      expect(savedVersion['white_percentage'], equals(25.0));
    },
  );

  testWidgets(
    'ColorDetailScreen saves optional customer, item and technician fields',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(900, 1400));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final vaultBox = _MemoryBox();
      final versionsBox = _MemoryBox();

      await tester.pumpWidget(
        MaterialApp(
          home: ColorDetailScreen(
            originalCmyk: CMYK(11, 22, 33, 44),
            targetRgb: const [120, 60, 200],
            colorVaultBoxOverride: vaultBox,
            colorVersionsBoxOverride: versionsBox,
            customerCatalogOverride: const {
              'عميل تجريبي': [
                {'name': 'صنف أ', 'code': 'P001'},
                {'name': 'صنف ب', 'code': 'P002'},
              ],
            },
            metadataResolver: () => const {
              'technician_user_id': null,
              'technician_name': null,
              'technician_email': null,
              'department_name': null,
              'factory_id': null,
            },
          ),
        ),
      );

      await tester.tap(find.text('حفظ في الخزنة'));
      await tester.pumpAndSettle();

      await tester.ensureVisible(
        find.byType(DropdownButtonFormField<String>),
      );
      await tester.tap(find.byType(DropdownButtonFormField<String>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('عميل تجريبي').last);
      await tester.pumpAndSettle();

      await tester.ensureVisible(
        find.byType(DropdownButtonFormField<int>),
      );
      await tester.tap(find.byType(DropdownButtonFormField<int>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('صنف أ (P001)').last);
      await tester.pumpAndSettle();

      await tester.enterText(
        find.byKey(const ValueKey('tinting_technician_field')),
        'أحمد الفني',
      );
      await tester.tap(find.text('حفظ'));
      await _settleAfterSave(tester);
      await tester.pump(const Duration(milliseconds: 300));

      final savedColor =
          Map<String, dynamic>.from(vaultBox.values.single as Map);
      final savedVersion =
          Map<String, dynamic>.from(versionsBox.values.single as Map);

      expect(savedColor['customer_name'], equals('عميل تجريبي'));
      expect(savedColor['customer_item_name'], equals('صنف أ'));
      expect(savedColor['customer_item_code'], equals('P001'));
      expect(savedColor['tinting_technician_name'], equals('أحمد الفني'));
      expect(savedVersion['customer_name'], equals('عميل تجريبي'));
      expect(savedVersion['customer_item_name'], equals('صنف أ'));
      expect(savedVersion['customer_item_code'], equals('P001'));
      expect(savedVersion['tinting_technician_name'], equals('أحمد الفني'));
    },
  );

  testWidgets(
    'Version write failure surfaces error, preserves pre-existing records, and avoids partial save',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(800, 1200));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final colorBox = _MemoryBox();
      final existingKey = await colorBox.add({'name': 'Pre-existing Color'});

      await tester.pumpWidget(
        MaterialApp(
          home: ColorDetailScreen(
            originalCmyk: CMYK(20, 30, 40, 10),
            targetRgb: const [50, 60, 70],
            colorVaultBoxOverride: colorBox,
            colorVersionsBoxOverride: _FailingVersionBox(),
            metadataResolver: () => const {
              'technician_user_id': null,
              'technician_name': null,
              'technician_email': null,
              'department_name': null,
              'factory_id': null,
            },
          ),
        ),
      );

      await tester.tap(find.text('حفظ في الخزنة'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('حفظ'));
      await _settleAfterSave(tester);
      await tester.pump(const Duration(milliseconds: 300));

      expect(
        find.textContaining('تعذر حفظ اللون في الخزنة'),
        findsOneWidget,
      );
      expect(find.text('تم حفظ اللون في الخزنة'), findsNothing);
      expect(colorBox.length, equals(1));
      expect(colorBox.keys.single, equals(existingKey));
      expect(
        (colorBox.get(existingKey) as Map)['name'],
        equals('Pre-existing Color'),
      );
    },
  );

  testWidgets(
    'Predefined palette swatch tap opens ColorDetailScreen with swatch CMYK',
    (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: ColorPaletteScreen(),
        ),
      );

      await tester.tap(find.byType(GestureDetector).first);
      await tester.pumpAndSettle();

      expect(find.byType(ColorDetailScreen), findsOneWidget);
      expect(find.text('القراءة الرقمية'), findsOneWidget);
      expect(find.text('CMYK: C:100% M:0% Y:0% K:0%'), findsOneWidget);
    },
  );

  test(
    'initializeColorVaultBoxes opens color_vault and color_versions independently',
    () async {
      final opened = <String>[];

      await app_main.initializeColorVaultBoxes(
        openBox: (name) async {
          opened.add(name);
          if (name == 'color_vault') {
            throw StateError('lock failure');
          }
          return Hive.box<dynamic>(name);
        },
      );

      expect(opened, equals(['color_vault', 'color_versions']));
    },
  );

  test(
    'main.dart restores _openBoxWithLockRecovery(image_sync) separately from color boxes',
    () async {
      final mainSource = await File('lib/main.dart').readAsString();
      expect(
        mainSource.contains("await _openBoxWithLockRecovery('image_sync');"),
        isTrue,
      );
      expect(
        mainSource.contains('await initializeColorVaultBoxes();'),
        isTrue,
      );
    },
  );
}
