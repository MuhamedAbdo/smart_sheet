import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:smart_sheet/services/sync_service.dart';

/// اختبارات مزامنة خزنة الألوان:
/// تمنع تكرار الأحداث (dedupe by sync_id) وفقدان الإصدارات
/// والتأكد من صحة تحويل الحقول بين Hive والسيرفر.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late Box colorBox;
  late Box versionBox;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('color_vault_sync_test_');
    Hive.init(tempDir.path);
    colorBox = await Hive.openBox<dynamic>(kColorVaultBoxName);
    versionBox = await Hive.openBox<dynamic>(kColorVersionsBoxName);
  });

  tearDown(() async {
    await Hive.close();
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  Map<String, dynamic> sampleColor({String? syncId}) => {
        'sync_id': syncId ?? 'color-sync-1',
        'name': 'أحمر',
        'hex': '#FF0000',
        'rgb': [255, 0, 0],
        'target_rgb': [255, 0, 0],
        'target_hex': '#FF0000',
        'expected_rgb': [250, 5, 5],
        'expected_hex': '#FA0505',
        'c': 0,
        'm': 100,
        'y': 100,
        'k': 0,
        'white_ink_enabled': false,
        'white_percentage': 0.0,
        'latest_version': 1,
        'technician_name': 'فني',
        'factory_id': 'factory-1',
        'customer_name': 'عميل',
        'created_at': '2026-01-01T00:00:00Z',
        // حقول محلية لا يجب أن تُرسل للسيرفر
        'local_only_field': 'x',
      };

  group('colorRecordToServerPayload', () {
    test('يستخرج الحقول المسموحة فقط ويحوّل الأنواع', () {
      final payload = colorRecordToServerPayload(sampleColor());

      expect(payload['sync_id'], 'color-sync-1');
      expect(payload['name'], 'أحمر');
      expect(payload['rgb'], [255, 0, 0]);
      expect(payload['c'], 0);
      expect(payload['m'], 100);
      expect(payload['white_ink_enabled'], false);
      // الحقول غير المعروفة تُستبعد (منع خطأ PostgREST)
      expect(payload.containsKey('local_only_field'), isFalse);
      expect(payload.containsKey('factory_id'), isFalse);
      expect(payload.containsKey('id'), isFalse);
    });

    test('يتعامل مع القيم الفارغة/null بأمان', () {
      final payload = colorRecordToServerPayload({
        'sync_id': 's1',
        'name': null,
        'rgb': null,
        'c': '40',
        'white_percentage': '12.5',
      });
      expect(payload['c'], 40);
      expect(payload['white_percentage'], 12.5);
    });
  });

  group('colorRowToHiveRecord', () {
    test('يحوّل صف السيرفر إلى سجل Hive صالح', () {
      final hive = colorRowToHiveRecord({
        'sync_id': 'srv-1',
        'name': 'أزرق',
        'rgb': [1, 2, 3],
        'c': 10,
        'white_ink_enabled': true,
        'white_percentage': 20.0,
        'factory_id': 'factory-1',
      });
      expect(hive['sync_id'], 'srv-1');
      expect(hive['rgb'], [1, 2, 3]);
      expect(hive['c'], 10);
      expect(hive['white_ink_enabled'], true);
      expect(hive['white_percentage'], 20.0);
    });
  });

  group('upsertColorRecordInBox — منع التكرار', () {
    test('تطبيق نفس sync_id مرتين لا يكرر السجل', () async {
      final record = sampleColor(syncId: 'dup-1');

      final key1 = await upsertColorRecordInBox(colorBox, record);
      final key2 = await upsertColorRecordInBox(colorBox, {
        ...record,
        'name': 'معدّل',
      });

      expect(colorBox.length, 1);
      expect(key1, key2);
      expect((colorBox.get(key1) as Map)['name'], 'معدّل');
    });

    test('سجل محلي بمفتاح int يبقى على نفس المفتاح عند وصول sync_id', () async {
      // محاكاة سجل محلي قديم: مفتاح int بدون sync_id
      final localKey = await colorBox.add({'name': 'قديم', 'hex': '#000'});
      // الآن وصل من السيرفر بنفس sync_id الذي سيرحّله الجهاز
      final record = sampleColor(syncId: 'legacy-1');
      record['sync_id'] = 'legacy-1';

      // محاكاة: السجل المحلي حصل على sync_id مسبقاً
      final local = Map<String, dynamic>.from(colorBox.get(localKey) as Map)
        ..['sync_id'] = 'legacy-1';
      await colorBox.put(localKey, local);

      final key = await upsertColorRecordInBox(colorBox, record);
      expect(key, localKey); // حافظ على المفتاح المحلي
      expect(colorBox.length, 1);
    });
  });

  group('upsertVersionRecordInBox — ربط الإصدارات', () {
    test('يحلّ color_id تلقائياً من color_sync_id', () async {
      final colorKey = await upsertColorRecordInBox(
          colorBox, sampleColor(syncId: 'color-A'));

      final version = versionRowToHiveRecord({
        'sync_id': 'ver-1',
        'color_sync_id': 'color-A',
        'c': 1,
        'm': 2,
        'y': 3,
        'k': 4,
        'version': 1,
      });

      await upsertVersionRecordInBox(versionBox, colorBox, version);

      expect(versionBox.length, 1);
      final stored = versionBox.values.first as Map;
      expect(stored['color_id'], colorKey);
      expect(stored['color_sync_id'], 'color-A');
    });

    test('إصدار يصل قبل لونّه يُخزّن ثم يُصلَح الرابط لاحقاً', () async {
      // الإصدار يصل أولاً — اللون غير موجود محلياً بعد
      final version = versionRowToHiveRecord({
        'sync_id': 'ver-early',
        'color_sync_id': 'color-late',
        'version': 1,
      });
      await upsertVersionRecordInBox(versionBox, colorBox, version);

      var stored = versionBox.values.first as Map;
      expect(stored['color_id'], isNull);
      expect(stored['color_sync_id'], 'color-late');

      // يصل اللون لاحقاً → repairVersionColorLinks يصلح الربط
      final colorKey = await upsertColorRecordInBox(
          colorBox, sampleColor(syncId: 'color-late'));
      final fixed = await repairVersionColorLinks(
          versionBox, colorBox, 'color-late', colorKey);

      expect(fixed, 1);
      stored = versionBox.values.first as Map;
      expect(stored['color_id'], colorKey);
    });

    test('تحديث إصدار بنفس sync_id لا يضاعف السجلات', () async {
      await upsertColorRecordInBox(colorBox, sampleColor(syncId: 'c1'));
      final v1 = versionRowToHiveRecord({
        'sync_id': 'v1',
        'color_sync_id': 'c1',
        'version': 1,
      });
      final v2 = versionRowToHiveRecord({
        'sync_id': 'v1',
        'color_sync_id': 'c1',
        'version': 2,
      });
      await upsertVersionRecordInBox(versionBox, colorBox, v1);
      await upsertVersionRecordInBox(versionBox, colorBox, v2);

      expect(versionBox.length, 1);
      expect((versionBox.values.first as Map)['version'], 2);
    });
  });

  group('deleteColorFromBoxes — عدم فقدان بيانات أخرى', () {
    test('حذف لون يحذف إصداراته فقط ويُبقي بقية الألوان', () async {
      final keyA =
          await upsertColorRecordInBox(colorBox, sampleColor(syncId: 'A'));
      final keyB =
          await upsertColorRecordInBox(colorBox, sampleColor(syncId: 'B'));

      // إصداران للون A وإصدار للون B
      for (final (vid, cid) in [('vA1', 'A'), ('vA2', 'A'), ('vB1', 'B')]) {
        await upsertVersionRecordInBox(
          versionBox,
          colorBox,
          versionRowToHiveRecord({
            'sync_id': vid,
            'color_sync_id': cid,
            'version': 1,
          }),
        );
      }

      final deletedVersions =
          await deleteColorFromBoxes(colorBox, versionBox, 'A');

      expect(deletedVersions, 2);
      expect(colorBox.length, 1);
      expect(versionBox.length, 1);
      expect(findColorKeyBySyncId(colorBox, 'B'), keyB);
      final remainingVersion = versionBox.values.first as Map;
      expect(remainingVersion['sync_id'], 'vB1');
      expect(remainingVersion['color_id'], keyB);
      expect(keyA, isNotNull);
    });

    test('حذف لون غير موجود لا يفشل', () async {
      final deleted =
          await deleteColorFromBoxes(colorBox, versionBox, 'nonexistent');
      expect(deleted, 0);
      expect(colorBox.isEmpty, isTrue);
    });
  });

  group('versionRecordToServerPayload', () {
    test('يضمّن color_sync_id الممرر ويتجاهل color_id المحلي', () {
      final payload = versionRecordToServerPayload(
        {
          'sync_id': 'v1',
          'color_id': 42, // مفتاح محلي — يجب ألا يُرسل
          'color_sync_id': 'ignored',
          'c': 5,
          'version': 3,
        },
        colorSyncId: 'color-parent',
      );

      expect(payload['color_sync_id'], 'color-parent');
      expect(payload.containsKey('color_id'), isFalse);
      expect(payload['c'], 5);
      expect(payload['version'], 3);
    });
  });
}
