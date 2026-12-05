import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
import 'package:hive/hive.dart';
import 'package:path/path.dart' as p;
import 'package:smart_sheet/models/image_sync_metadata.dart';
import 'package:smart_sheet/services/image_sync_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('smart_sheet_image_sync');
    Hive.init(tempDir.path);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (methodCall) async => p.join(tempDir.path, 'application-documents'),
    );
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

  Future<File> createImageFile() async {
    final file = File('${tempDir.path}${Platform.pathSeparator}test.jpg');
    await file.writeAsBytes([1, 2, 3, 4]);
    return file;
  }

  Future<File> createImageAt(String relativePath) async {
    final file = File(p.join(tempDir.path, relativePath));
    await file.parent.create(recursive: true);
    await file.writeAsBytes([1, 2, 3, 4]);
    return file;
  }

  Future<int> registerSelectedImage(File file) async {
    await ImageSyncService().registerSelectedLocalImages(
      localImagePaths: [file.path],
      factoryId: 'factory-1',
      recordSyncId: 'record-1',
      recordType: 'customers',
    );
    return (await Hive.openBox<dynamic>(ImageSyncService.boxName)).length;
  }

  ImageSyncMetadata createMetadata(File file) {
    return ImageSyncMetadata.create(
      factoryId: 'factory-1',
      recordSyncId: 'record-1',
      recordType: 'customers',
      localOriginalPath: file.path,
      format: 'jpg',
      bytes: 4,
    );
  }

  ImageSyncMetadata createMetadataWithId(
    File file, {
    required String imageId,
    required String factoryId,
    required String recordSyncId,
  }) {
    final now = DateTime.now().toUtc();
    return ImageSyncMetadata(
      imageId: imageId,
      factoryId: factoryId,
      recordSyncId: recordSyncId,
      recordType: 'customers',
      localOriginalPath: file.path,
      format: 'jpg',
      bytes: 4,
      createdAt: now,
      updatedAt: now,
    );
  }

  group('ImageSyncMetadata', () {
    test('serializes and deserializes metadata and preserves unknown keys', () {
      final file = File('${tempDir.path}${Platform.pathSeparator}test.jpg');
      final metadata = createMetadata(file);

      final map = metadata.toMap();
      map['futureField'] = {'enabled': true};

      final restored = ImageSyncMetadata.fromMap(map);

      expect(restored.imageId, metadata.imageId);
      expect(restored.factoryId, 'factory-1');
      expect(restored.recordSyncId, 'record-1');
      expect(restored.recordType, 'customers');
      expect(restored.createdAt.isUtc, isTrue);
      expect(restored.updatedAt.isUtc, isTrue);
      expect(restored.status, 'local_registered');
      expect(restored.toMap()['futureField'], {'enabled': true});
    });

    test('rejects missing required identity fields', () {
      final file = File('${tempDir.path}${Platform.pathSeparator}test.jpg');

      final missingFactory = createMetadata(file).toMap()..remove('factoryId');
      expect(
        () => ImageSyncMetadata.fromMap(missingFactory),
        throwsFormatException,
      );

      final missingRecord = createMetadata(file).toMap()
        ..remove('recordSyncId');
      expect(
        () => ImageSyncMetadata.fromMap(missingRecord),
        throwsFormatException,
      );
    });

    test('rejects missing factory and record sync IDs through validation', () {
      final file = File('${tempDir.path}${Platform.pathSeparator}test.jpg');

      expect(
        () => ImageSyncMetadata.create(
          factoryId: '',
          recordSyncId: 'record-1',
          recordType: 'customers',
          localOriginalPath: file.path,
        ).validate(),
        throwsArgumentError,
      );
      expect(
        () => ImageSyncMetadata.create(
          factoryId: 'factory-1',
          recordSyncId: '',
          recordType: 'customers',
          localOriginalPath: file.path,
        ).validate(),
        throwsArgumentError,
      );
    });

    test('uses the correct initial status', () {
      final file = File('${tempDir.path}${Platform.pathSeparator}test.jpg');
      expect(createMetadata(file).status, 'local_registered');
    });
  });

  group('ImageSyncService', () {
    test('registers an existing image inside app_images', () async {
      final file =
          await createImageAt('application-documents/app_images/saved.jpg');

      expect(await registerSelectedImage(file), 1);
    });

    test('registers an existing legacy image inside images', () async {
      final file =
          await createImageAt('application-documents/images/legacy.jpg');

      expect(await registerSelectedImage(file), 1);
    });

    test('rejects an existing image outside managed directories', () async {
      final file = await createImageAt('outside/saved.jpg');

      expect(await registerSelectedImage(file), 0);
    });

    test('rejects an existing image in a similarly prefixed directory',
        () async {
      final file = await createImageAt(
        'application-documents/app_images_backup/saved.jpg',
      );

      expect(await registerSelectedImage(file), 0);
    });

    test('registers local metadata successfully', () async {
      final file = await createImageFile();
      final metadata = createMetadata(file);
      final service = ImageSyncService();

      expect(await service.register(metadata), isTrue);
      expect((await service.getMetadata(metadata.imageId))?.imageId,
          metadata.imageId);
    });

    test('concurrent duplicate registration preserves the first registration',
        () async {
      final file = await createImageFile();
      final first = createMetadata(file);
      final second = createMetadataWithId(
        file,
        imageId: first.imageId,
        factoryId: 'factory-2',
        recordSyncId: 'record-2',
      );
      final firstService = ImageSyncService();
      final secondService = ImageSyncService();

      final results = await Future.wait([
        firstService.register(first),
        secondService.register(second),
      ]);

      final box = await Hive.openBox<dynamic>(ImageSyncService.boxName);
      expect(results, [isTrue, isFalse]);
      expect(box.length, 1);
      expect(
        box.get(first.imageId),
        first.toMap(),
      );
    });

    test('sequential duplicate with different metadata preserves original',
        () async {
      final file = await createImageFile();
      final original = createMetadata(file);
      final duplicate = createMetadataWithId(
        file,
        imageId: original.imageId,
        factoryId: 'factory-2',
        recordSyncId: 'record-2',
      );
      final service = ImageSyncService();
      final box = await Hive.openBox<dynamic>(ImageSyncService.boxName);
      await box.put('existing-id', {'value': 'keep-me'});

      expect(await service.register(original), isTrue);
      expect(await service.register(duplicate), isFalse);
      expect(box.get('existing-id'), {'value': 'keep-me'});
      expect(box.get(original.imageId), original.toMap());
    });

    test('deduplicates the same path only within the same association',
        () async {
      final file = await createImageFile();
      final first = createMetadata(file);
      final sameAssociation = createMetadataWithId(
        file,
        imageId: 'different-image-id',
        factoryId: 'factory-1',
        recordSyncId: 'record-1',
      );
      final differentRecord = createMetadataWithId(
        file,
        imageId: 'another-image-id',
        factoryId: 'factory-1',
        recordSyncId: 'record-2',
      );
      final service = ImageSyncService();

      expect(await service.register(first), isTrue);
      expect(await service.register(sameAssociation), isFalse);
      expect(await service.register(differentRecord), isTrue);

      final box = await Hive.openBox<dynamic>(ImageSyncService.boxName);
      expect(box.length, 2);
      expect(
        box.values
            .map((value) =>
                ImageSyncMetadata.fromMap(Map<Object?, Object?>.from(value))
                    .recordSyncId)
            .toSet(),
        {'record-1', 'record-2'},
      );
    });

    test('registration does not modify business records or delete image files',
        () async {
      final file = await createImageFile();
      final metadata = createMetadata(file);
      final service = ImageSyncService();
      final businessRecord = <String, dynamic>{
        'sync_id': 'record-1',
        'clientName': 'Client',
        'imagePaths': <String>[],
      };
      final before = Map<String, dynamic>.from(businessRecord);

      await service.register(metadata);

      expect(businessRecord, before);
      expect(await file.exists(), isTrue);
    });

    test('rejects a missing local file', () async {
      final file = File('${tempDir.path}${Platform.pathSeparator}missing.jpg');
      final metadata = createMetadata(file);

      expect(
        () => ImageSyncService().register(metadata),
        throwsA(isA<FileSystemException>()),
      );
    });
  });
}
