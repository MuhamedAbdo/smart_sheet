import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:smart_sheet/screens/backup_restore_screen.dart';
import 'package:smart_sheet/services/backup_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late Directory appDocs;
  late Directory temporaryDir;
  late Directory hiveHome;
  var zipCounter = 0;

  Future<void> initHiveForTest() async {
    if (Platform.isWindows) {
      await Hive.initFlutter('SmartSheet_Data');
      hiveHome = Directory(p.join(appDocs.path, 'SmartSheet_Data'));
    } else {
      await Hive.initFlutter();
      hiveHome = appDocs;
    }
  }

  Future<void> seedHiveBackupData() async {
    await initHiveForTest();

    final settings = await Hive.openBox('settings');
    await settings.put('factory_id', 'factory-A');

    final vault = await Hive.openBox('pairing_vault');
    await vault.put('sentinel', 'keep');
    await vault.put('factory_id', 'factory-A');

    final imagesDir = Directory(p.join(appDocs.path, 'images'));
    await imagesDir.create(recursive: true);
    final missingImage = p.join(imagesDir.path, 'missing.jpg');

    final sheets = await Hive.openBox('savedSheetSizes');
    await sheets.put('item-1', {
      'sync_id': 'item-1',
      'clientName': 'عميل تجريبي',
      'image_paths': [
        'https://res.cloudinary.com/demo/image/upload/x.jpg',
        missingImage,
      ],
    });

    final now = DateTime.now().toUtc().toIso8601String();
    final queue = await Hive.openBox('sync_queue');
    await queue.add({
      'table': 'customers',
      'data': {'sync_id': 'cust-1', 'client_name': 'عميل'},
      'operation': 'upsert',
      'timestamp': now,
      'retries': 0,
    });
    await queue.add({
      'table': 'workers',
      'payload': {'sync_id': 'worker-1'},
      'operation': 'upsert',
      'timestamp': now,
      'retries': 0,
    });
    await queue.add({'note': 'malformed'});
    await queue.add({
      'table': 'customers',
      'data': {'sync_id': 'bad', 'factory_id': 'factory-B'},
      'operation': 'upsert',
      'timestamp': now,
      'retries': 0,
    });

    await Hive.close();
  }

  Future<File> createZip({
    bool includeAppFiles = true,
    Map<String, dynamic>? meta,
    Map<String, dynamic>? prefsPayload,
  }) async {
    final zipFile = File(p.join(tempDir.path,
        'backup_${zipCounter++}_${DateTime.now().microsecondsSinceEpoch}.zip'));
    final encoder = ZipFileEncoder()..create(zipFile.path);

    if (includeAppFiles) {
      for (final entity in appDocs.listSync(recursive: true)) {
        if (entity is! File) continue;
        final fileName = p.basename(entity.path);
        if (fileName.endsWith('.lock') ||
            fileName.startsWith('pairing_vault') ||
            fileName == BackupService.backupMetaFileName ||
            fileName == BackupService.backupPrefsFileName) {
          continue;
        }
        final relativePath =
            p.relative(entity.path, from: appDocs.path).replaceAll('\\', '/');
        encoder.addFileSync(entity, relativePath);
      }
    }

    void addJson(String archiveName, Map<String, dynamic> data) {
      final payloadFile = File(p.join(tempDir.path, 'payload_$archiveName'));
      payloadFile.writeAsStringSync(jsonEncode(data));
      encoder.addFileSync(payloadFile, archiveName);
    }

    if (meta != null) {
      addJson(BackupService.backupMetaFileName, meta);
    }
    if (prefsPayload != null) {
      addJson(BackupService.backupPrefsFileName, prefsPayload);
    }

    encoder.closeSync();
    return zipFile;
  }

  Map<String, dynamic> prefsPayloadForRestore() => {
        'version': 1,
        'preferences': {
          'custom_departments': {
            'type': 'stringList',
            'value': ['RESTORED_DEPT'],
          },
          'custom_jobs_hr': {
            'type': 'stringList',
            'value': ['restored-job'],
          },
          'is_device_unlocked': {'type': 'bool', 'value': false},
          'factory_id': {'type': 'string', 'value': 'factory-B'},
        },
      };

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('smart_sheet_backup_test');
    appDocs = Directory(p.join(tempDir.path, 'application-documents'));
    temporaryDir = Directory(p.join(tempDir.path, 'temporary'));
    await appDocs.create(recursive: true);
    await temporaryDir.create(recursive: true);

    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (methodCall) async {
        if (methodCall.method == 'getTemporaryDirectory') {
          return temporaryDir.path;
        }
        return appDocs.path;
      },
    );

    SharedPreferences.setMockInitialValues({
      'factory_id': 'factory-A',
      'is_device_unlocked': true,
      'is_device_linked': true,
      'custom_departments': ['OLD_DEPT'],
      'custom_jobs_hr': ['old-job'],
    });

    await seedHiveBackupData();
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      null,
    );
    await Hive.close();
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('exportSafeSharedPreferences يصدّر المفاتيح الآمنة فقط', () async {
    final exported = await BackupService.exportSafeSharedPreferences();
    final preferences = exported['preferences'] as Map;

    expect(preferences.keys,
        containsAll(['custom_departments', 'custom_jobs_hr']));
    expect(preferences.containsKey('is_device_unlocked'), isFalse);
    expect(preferences.containsKey('is_device_linked'), isFalse);
    expect(preferences.containsKey('factory_id'), isFalse);
  });

  test('الاستعادة ترفض ملف ZIP تالف دون المساس بالبيانات الحالية', () async {
    final corrupt = File(p.join(tempDir.path, 'corrupt.zip'));
    await corrupt.writeAsBytes(utf8.encode('this is not a zip'));

    final result = await BackupService.restoreFromZipPathForTest(corrupt.path);

    expect(result, isNot('SUCCESS_RESTORE'));
    expect(result, contains('فشل'));
    expect(File(p.join(hiveHome.path, 'savedSheetSizes.hive')).existsSync(),
        isTrue);
    expect(File(p.join(hiveHome.path, 'sync_queue.hive')).existsSync(), isTrue);
  });

  test('الاستعادة ترفض ZIP بدون ملفات Hive مطلوبة', () async {
    final zip = await createZip(includeAppFiles: false);

    final result = await BackupService.restoreFromZipPathForTest(zip.path);

    expect(result, isNot('SUCCESS_RESTORE'));
    expect(result, contains('فشل'));
    expect(File(p.join(hiveHome.path, 'savedSheetSizes.hive')).existsSync(),
        isTrue);
  });

  test('الاستعادة ترفض نسخة تخص مصنعاً آخر قبل الحذف', () async {
    final zip = await createZip(
      meta: {'factory_id': 'factory-B', 'format_version': 1},
      prefsPayload: prefsPayloadForRestore(),
    );

    final result = await BackupService.restoreFromZipPathForTest(zip.path);

    expect(result, isNot('SUCCESS_RESTORE'));
    expect(result, contains('مصنعاً آخر'));
    expect(File(p.join(hiveHome.path, 'savedSheetSizes.hive')).existsSync(),
        isTrue);

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getStringList('custom_departments'), ['OLD_DEPT']);
  });

  test('الاستعادة الناجحة تحفظ البيانات والعلاقات وتطبّع sync_queue والـ prefs',
      () async {
    final zip = await createZip(
      meta: {'factory_id': 'factory-A', 'format_version': 1},
      prefsPayload: prefsPayloadForRestore(),
    );

    await File(p.join(appDocs.path, 'current_only.txt'))
        .writeAsString('current');
    await File(p.join(hiveHome.path, 'current_only.hive'))
        .writeAsString('current');

    final result = await BackupService.restoreFromZipPathForTest(zip.path);
    expect(result, 'SUCCESS_RESTORE');

    final sheets = await Hive.openBox('savedSheetSizes');
    final item = sheets.get('item-1') as Map;
    expect(item['clientName'], 'عميل تجريبي');
    expect(item['image_paths'],
        ['https://res.cloudinary.com/demo/image/upload/x.jpg']);

    final queue = await Hive.openBox('sync_queue');
    final entries = queue.values.whereType<Map>().toList();
    expect(entries.length, 2);
    expect(
      entries.any((entry) =>
          entry['table'] == 'customers' &&
          (entry['data'] as Map)['sync_id'] == 'cust-1'),
      isTrue,
    );
    final workerEntry =
        entries.firstWhere((entry) => entry['table'] == 'workers');
    expect(workerEntry.containsKey('payload'), isFalse);
    expect(workerEntry['data'], isA<Map>());

    final vault = await Hive.openBox('pairing_vault');
    expect(vault.get('sentinel'), 'keep');
    expect(vault.get('factory_id'), 'factory-A');

    expect(
        File(p.join(appDocs.path, 'current_only.txt')).existsSync(), isFalse);
    expect(
        File(p.join(hiveHome.path, 'current_only.hive')).existsSync(), isFalse);

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getStringList('custom_departments'), ['RESTORED_DEPT']);
    expect(prefs.getStringList('custom_jobs_hr'), ['restored-job']);
    expect(prefs.getBool('is_device_unlocked'), isTrue);
    expect(prefs.getString('factory_id'), 'factory-A');
  });

  group('cloudRestoreEnabled — زر الاستعادة بلا ZIP', () {
    test('بلا ZIP: جلسة + عضوية معتمدة ⇒ مفعّل (تنزيل سحابي)', () {
      expect(
        cloudRestoreEnabled(
          hasBackup: false,
          hasSession: true,
          hasFactoryMembership: true,
          isLinkedToFactory: true,
        ),
        isTrue,
      );
    });

    test('بلا ZIP: جلسة بلا عضوية وغير مرتبط ⇒ معطّل', () {
      expect(
        cloudRestoreEnabled(
          hasBackup: false,
          hasSession: true,
          hasFactoryMembership: false,
          isLinkedToFactory: false,
        ),
        isFalse,
      );
    });

    test('بلا ZIP: بلا جلسة وبلا ربط محلي ⇒ معطّل (لا مصنع محلي فقط)', () {
      expect(
        cloudRestoreEnabled(
          hasBackup: false,
          hasSession: false,
          hasFactoryMembership: false,
          isLinkedToFactory: false,
        ),
        isFalse,
      );
    });

    test('بلا ZIP: جهاز قديم مرتبط محليًا بلا جلسة ⇒ مفعّل للإصلاح الخادمي',
        () {
      // الضغط يحاول إنشاء الهوية خادميًا أولًا؛ لا تنزيل قبل التحقق.
      expect(
        cloudRestoreEnabled(
          hasBackup: false,
          hasSession: false,
          hasFactoryMembership: false,
          isLinkedToFactory: true,
        ),
        isTrue,
      );
    });

    test('مع ZIP: المسار القديم — جلسة أو ربط محلي يكفيان', () {
      expect(
        cloudRestoreEnabled(
          hasBackup: true,
          hasSession: true,
          hasFactoryMembership: false,
          isLinkedToFactory: false,
        ),
        isTrue,
      );
      expect(
        cloudRestoreEnabled(
          hasBackup: true,
          hasSession: false,
          hasFactoryMembership: false,
          isLinkedToFactory: true,
        ),
        isTrue,
      );
      expect(
        cloudRestoreEnabled(
          hasBackup: true,
          hasSession: false,
          hasFactoryMembership: false,
          isLinkedToFactory: false,
        ),
        isFalse,
      );
    });
  });
}
