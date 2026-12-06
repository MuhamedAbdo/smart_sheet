import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:hive/hive.dart';
import 'package:http/http.dart' as http;
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:smart_sheet/models/image_sync_metadata.dart';
import 'package:smart_sheet/services/cloudinary_service.dart';
import 'package:smart_sheet/services/image_sync_service.dart';
import 'package:smart_sheet/utils/ui_utils.dart';

const uploadedPublicId = '11111111-1111-4111-8111-111111111111';
const uploadedCloudinaryPublicId =
    'assets/folders/home/smart_sheet/factory-1/$uploadedPublicId';
const uploadedSecureUrl =
    'https://res.cloudinary.com/f0yihpiy/image/upload/v123/'
    '$uploadedCloudinaryPublicId.webp';

bool _containsBytes(List<int> haystack, List<int> needle) {
  for (var start = 0; start <= haystack.length - needle.length; start++) {
    var matches = true;
    for (var index = 0; index < needle.length; index++) {
      if (haystack[start + index] != needle[index]) {
        matches = false;
        break;
      }
    }
    if (matches) return true;
  }
  return false;
}

class _RecordingMultipartClient extends http.BaseClient {
  late http.MultipartRequest multipartRequest;
  late List<int> bodyBytes;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (request is! http.MultipartRequest) {
      throw ArgumentError.value(
        request,
        'request',
        'Expected multipart upload',
      );
    }
    multipartRequest = request;
    bodyBytes = await request.finalize().toBytes();
    return http.StreamedResponse(
      Stream<List<int>>.value(
        utf8.encode(jsonEncode({
          'public_id': uploadedCloudinaryPublicId,
          'secure_url': uploadedSecureUrl,
        })),
      ),
      200,
      headers: {'content-type': 'application/json'},
    );
  }
}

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
    ImageSyncService.cancelScheduledRetry();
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

  testWidgets('Undo does not finalize the deletion callback', (tester) async {
    var undone = false;
    var deletionFinalized = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => UIUtils.showUndoSnackBar(
                context: context,
                message: 'deleted',
                onUndo: () => undone = true,
                onDismissed: () {
                  if (!undone) deletionFinalized = true;
                },
              ),
              child: const Text('delete'),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('delete'));
    await tester.pumpAndSettle();
    final undoAction = find.text('تراجع');
    await tester.ensureVisible(undoAction);
    await tester.tap(undoAction);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 4500));

    expect(undone, isTrue);
    expect(deletionFinalized, isFalse);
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

  Future<File> createEncodedImage(String relativePath, String format) async {
    final image = img.Image(width: 2, height: 2);
    img.fill(image, color: img.ColorRgb8(220, 30, 40));
    final bytes = format == 'png' ? img.encodePng(image) : img.encodeJpg(image);
    final file = File(p.join(tempDir.path, relativePath));
    await file.parent.create(recursive: true);
    await file.writeAsBytes(bytes);
    return file;
  }

  Future<File> createEncodedWebp(String relativePath) async {
    final image = img.Image(width: 2, height: 2);
    img.fill(image, color: img.ColorRgb8(220, 30, 40));
    final file = File(p.join(tempDir.path, relativePath));
    await file.parent.create(recursive: true);
    await file.writeAsBytes(
      img.encodeWebP(
        image,
        quality: ImageSyncService.webpQuality,
        lossless: false,
      ),
    );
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

  Future<ImageSyncMetadata> onlyRegisteredMetadata() async {
    final box = await Hive.openBox<dynamic>(ImageSyncService.boxName);
    expect(box.length, 1);
    return ImageSyncMetadata.fromMap(
      Map<Object?, Object?>.from(box.values.single as Map),
    );
  }

  Future<ImageSyncMetadata> metadataFor(File file) async {
    final box = await Hive.openBox<dynamic>(ImageSyncService.boxName);
    final normalizedFilePath = p.normalize(p.absolute(file.path)).toLowerCase();
    return box.values
        .map(
          (value) => ImageSyncMetadata.fromMap(
            Map<Object?, Object?>.from(value as Map),
          ),
        )
        .firstWhere(
          (metadata) =>
              p
                  .normalize(p.absolute(metadata.localOriginalPath))
                  .toLowerCase() ==
              normalizedFilePath,
        );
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
      expect(restored.cancellationSynced, isFalse);
      expect(restored.toMap()['futureField'], {'enabled': true});
    });

    test('reads old metadata without cancellation fields', () {
      final file = File('${tempDir.path}${Platform.pathSeparator}test.jpg');
      final legacyMap = createMetadata(file).toMap()
        ..remove('cancellationSynced')
        ..['schemaVersion'] = 1;

      final restored = ImageSyncMetadata.fromMap(legacyMap);

      expect(restored.schemaVersion, 1);
      expect(restored.status, ImageSyncMetadata.initialStatus);
      expect(restored.cancellationSynced, isFalse);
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
    Future<(File, ImageSyncMetadata)> createPreparedMetadata() async {
      final file = await createEncodedImage(
        'application-documents/app_images/pipeline-source.png',
        'png',
      );
      await registerSelectedImage(file);
      final metadata = await onlyRegisteredMetadata();
      final box = await Hive.openBox<dynamic>(ImageSyncService.boxName);
      final storedMap = metadata.toMap()
        ..['publicId'] = uploadedPublicId
        ..['cloudinaryFolder'] = 'assets/folders/home/smart_sheet/factory-1';
      await box.put(metadata.imageId, storedMap);
      return (file, ImageSyncMetadata.fromMap(storedMap));
    }

    Map<String, dynamic> signedParameters({
      String folder = 'assets/folders/home/smart_sheet/factory-1',
      String publicId = uploadedPublicId,
    }) =>
        {
          'api_key': 'public-api-key',
          'timestamp': '1234567890',
          'folder': folder,
          'public_id': publicId,
          'signature': 'signed-value',
          'overwrite': 'true',
          'expiresAt': DateTime.now()
              .toUtc()
              .add(const Duration(minutes: 5))
              .toIso8601String(),
        };

    CloudinaryUploadResult uploadResultFor(
      Map<String, dynamic> parameters,
    ) {
      final folder = parameters['folder'].toString();
      final publicId = parameters['public_id'].toString();
      return CloudinaryUploadResult(
        publicId: '$folder/$publicId',
        secureUrl: 'https://res.cloudinary.com/f0yihpiy/image/upload/v123/'
            '$folder/$publicId.webp',
      );
    }

    for (final format in ['jpg', 'png']) {
      test('converts a valid $format to a persistent decodable WebP', () async {
        final file = await createEncodedImage(
          'application-documents/app_images/source.$format',
          format,
        );
        final originalBytes = await file.readAsBytes();

        await registerSelectedImage(file);

        final metadata = await onlyRegisteredMetadata();
        final webpPath = metadata.localWebpPath;
        expect(webpPath, isNotNull);
        expect(
          p.isWithin(
            p.join(tempDir.path, 'application-documents', 'app_images', 'webp'),
            webpPath!,
          ),
          isTrue,
        );
        final webpFile = File(webpPath);
        expect(await webpFile.exists(), isTrue);
        final webpBytes = await webpFile.readAsBytes();
        expect(webpBytes.length, greaterThan(12));
        expect(webpBytes.sublist(0, 4), [0x52, 0x49, 0x46, 0x46]);
        expect(webpBytes.sublist(8, 12), [0x57, 0x45, 0x42, 0x50]);
        expect(img.decodeImage(webpBytes), isNotNull);
        expect(await file.exists(), isTrue);
        expect(await file.readAsBytes(), originalBytes);
        expect(metadata.status, ImageSyncMetadata.initialStatus);
        expect(
          p.normalize(metadata.localWebpPath!),
          p.normalize(
            p.join(
              tempDir.path,
              'application-documents',
              'app_images',
              'webp',
              '${metadata.imageId}.webp',
            ),
          ),
        );
      });
    }

    test('conversion failure preserves original and leaves WebP path unset',
        () async {
      final file = await createImageAt(
        'application-documents/app_images/not-an-image.jpg',
      );
      final originalBytes = await file.readAsBytes();
      final registeredMetadata = createMetadata(file);
      await ImageSyncService().register(registeredMetadata);

      expect(await registerSelectedImage(file), 1);

      final metadata = await onlyRegisteredMetadata();
      expect(metadata.localWebpPath, isNull);
      expect(metadata.toMap(), registeredMetadata.toMap());
      expect(await file.exists(), isTrue);
      expect(await file.readAsBytes(), originalBytes);
    });

    test('repeated registration reuses the existing valid WebP', () async {
      final file = await createEncodedImage(
        'application-documents/app_images/repeated.png',
        'png',
      );

      await registerSelectedImage(file);
      final firstMetadata = await onlyRegisteredMetadata();
      final firstWebpPath = firstMetadata.localWebpPath;

      final box = await Hive.openBox<dynamic>(ImageSyncService.boxName);
      final storedMap = Map<Object?, Object?>.from(box.values.single as Map)
        ..['localWebpPath'] = null;
      await box.put(firstMetadata.imageId, storedMap);

      expect(await registerSelectedImage(file), 1);

      final repeatedMetadata = await onlyRegisteredMetadata();
      expect(repeatedMetadata.imageId, firstMetadata.imageId);
      expect(repeatedMetadata.localWebpPath, firstWebpPath);
      expect(
        Directory(
          p.join(tempDir.path, 'application-documents', 'app_images', 'webp'),
        ).listSync(),
        hasLength(1),
      );
    });

    test('missing original does not reuse or update existing canonical WebP',
        () async {
      final file = await createEncodedImage(
        'application-documents/app_images/missing-original.png',
        'png',
      );
      await registerSelectedImage(file);
      final metadataBefore = await onlyRegisteredMetadata();
      final canonicalWebp = File(metadataBefore.localWebpPath!);
      final canonicalBytes = await canonicalWebp.readAsBytes();
      final storedMetadata = metadataBefore.toMap();
      await file.delete();

      await registerSelectedImage(file);

      final metadataAfter = await onlyRegisteredMetadata();
      expect(metadataAfter.toMap(), storedMetadata);
      expect(await canonicalWebp.readAsBytes(), canonicalBytes);
    });

    test('original outside managed directories does not reuse canonical WebP',
        () async {
      final file =
          await createEncodedImage('outside/outside-original.png', 'png');
      final metadata = createMetadata(file);
      await ImageSyncService().register(metadata);
      final canonicalWebp = File(
        p.join(
          tempDir.path,
          'application-documents',
          'app_images',
          'webp',
          '${metadata.imageId}.webp',
        ),
      );
      final validWebp = await createEncodedWebp('outside/canonical.webp');
      await canonicalWebp.parent.create(recursive: true);
      final canonicalBytes = await validWebp.readAsBytes();
      await canonicalWebp.writeAsBytes(canonicalBytes);

      await registerSelectedImage(file);

      expect((await onlyRegisteredMetadata()).toMap(), metadata.toMap());
      expect(await canonicalWebp.readAsBytes(), canonicalBytes);
    });

    test('reuses an existing valid canonical WebP for a managed original',
        () async {
      final file = await createEncodedImage(
        'application-documents/app_images/canonical-reuse.png',
        'png',
      );
      final metadata = createMetadata(file);
      await ImageSyncService().register(metadata);
      final canonicalWebp = File(
        p.join(
          tempDir.path,
          'application-documents',
          'app_images',
          'webp',
          '${metadata.imageId}.webp',
        ),
      );
      final validWebp =
          await createEncodedWebp('outside/canonical-source.webp');
      await canonicalWebp.parent.create(recursive: true);
      final canonicalBytes = await validWebp.readAsBytes();
      await canonicalWebp.writeAsBytes(canonicalBytes);

      await registerSelectedImage(file);

      final persistedMetadata = await onlyRegisteredMetadata();
      expect(persistedMetadata.localWebpPath, canonicalWebp.path);
      expect(await canonicalWebp.readAsBytes(), canonicalBytes);
    });

    test('reuses a valid localWebpPath inside the managed WebP directory',
        () async {
      final file = await createEncodedImage(
        'application-documents/app_images/local-webp-reuse.png',
        'png',
      );
      final localWebp = await createEncodedWebp(
        'application-documents/app_images/webp/existing.webp',
      );
      final metadata = ImageSyncMetadata.fromMap(
        createMetadata(file).toMap()..['localWebpPath'] = localWebp.path,
      );
      await ImageSyncService().register(metadata);

      await registerSelectedImage(file);

      final persistedMetadata = await onlyRegisteredMetadata();
      expect(persistedMetadata.localWebpPath, localWebp.path);
      expect(
        File(
          p.join(
            tempDir.path,
            'application-documents',
            'app_images',
            'webp',
            '${metadata.imageId}.webp',
          ),
        ).existsSync(),
        isFalse,
      );
    });

    test('regenerates missing or invalid WebP from the preserved original',
        () async {
      final file = await createEncodedImage(
        'application-documents/app_images/regenerate.jpg',
        'jpg',
      );

      await registerSelectedImage(file);
      var metadata = await onlyRegisteredMetadata();
      final firstWebpPath = metadata.localWebpPath!;
      await File(firstWebpPath).delete();

      await registerSelectedImage(file);
      metadata = await onlyRegisteredMetadata();
      expect(metadata.localWebpPath, firstWebpPath);
      expect(
          img.decodeImage(await File(firstWebpPath).readAsBytes()), isNotNull);

      await File(firstWebpPath).writeAsBytes([1, 2, 3]);
      await registerSelectedImage(file);
      metadata = await onlyRegisteredMetadata();
      expect(metadata.localWebpPath, firstWebpPath);
      expect(
        img.decodeImage(await File(metadata.localWebpPath!).readAsBytes()),
        isNotNull,
      );
      expect(await file.exists(), isTrue);
      expect(
        Directory(
          p.join(tempDir.path, 'application-documents', 'app_images', 'webp'),
        ).listSync(),
        hasLength(1),
      );
    });

    test('rejects a valid WebP path outside managed storage', () async {
      final file = await createEncodedImage(
        'application-documents/app_images/external-path-source.png',
        'png',
      );
      final outsideWebp = await createEncodedImage(
        'outside/external.webp',
        'png',
      );
      final externalWebpBytes = img.encodeWebP(
        img.decodeImage(await outsideWebp.readAsBytes())!,
        quality: ImageSyncService.webpQuality,
        lossless: false,
      );
      await outsideWebp.writeAsBytes(externalWebpBytes);

      final metadata = ImageSyncMetadata.fromMap(
        createMetadata(file).toMap()..['localWebpPath'] = outsideWebp.path,
      );
      await ImageSyncService().register(metadata);
      await registerSelectedImage(file);

      final persistedMetadata = await onlyRegisteredMetadata();
      expect(persistedMetadata.localWebpPath, isNot(outsideWebp.path));
      expect(
        p.isWithin(
          p.join(tempDir.path, 'application-documents', 'app_images', 'webp'),
          persistedMetadata.localWebpPath!,
        ),
        isTrue,
      );
      expect(
        await File(outsideWebp.path).readAsBytes(),
        externalWebpBytes,
      );
    });

    test('ignores remote URLs without registering metadata', () async {
      await ImageSyncService().registerSelectedLocalImages(
        localImagePaths: ['https://example.test/image.jpg'],
        factoryId: 'factory-1',
        recordSyncId: 'record-1',
        recordType: 'customers',
      );

      final box = await Hive.openBox<dynamic>(ImageSyncService.boxName);
      expect(box.length, 0);
    });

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

    test('uploads the prepared WebP once and persists the customer URL',
        () async {
      final (original, metadata) = await createPreparedMetadata();
      final originalBytes = await original.readAsBytes();
      var uploadCount = 0;
      String? appendedSyncId;
      String? appendedUrl;
      final service = ImageSyncService(
        signatureRequester: (recordType, syncId, folder, publicId) async {
          expect(recordType, 'customers');
          expect(syncId, metadata.recordSyncId);
          expect(metadata.publicId, publicId);
          expect(metadata.cloudinaryFolder, folder);
          return signedParameters(folder: folder, publicId: publicId);
        },
        signedWebpUploader: (webpFile, parameters) async {
          uploadCount++;
          expect(webpFile.path, metadata.localWebpPath);
          expect(webpFile.path.toLowerCase(), endsWith('.webp'));
          expect(img.decodeImage(await webpFile.readAsBytes()), isNotNull);
          expect(parameters['signature'], 'signed-value');
          expect(parameters['public_id'], metadata.publicId);
          expect(parameters['folder'], metadata.cloudinaryFolder);
          return const CloudinaryUploadResult(
            publicId: uploadedCloudinaryPublicId,
            secureUrl: uploadedSecureUrl,
          );
        },
        customerImageUrlAppender: (syncId, secureUrl) async {
          appendedSyncId = syncId;
          appendedUrl = secureUrl;
        },
      );

      final result = await service.syncImage(metadata.imageId);
      await service.syncImage(metadata.imageId);

      expect(result.status, 'complete');
      expect(result.publicId, uploadedPublicId);
      expect(
          result.cloudinaryFolder, 'assets/folders/home/smart_sheet/factory-1');
      expect(result.secureUrl, uploadedSecureUrl);
      expect(result.retryCount, 0);
      expect(uploadCount, 1);
      expect(appendedSyncId, metadata.recordSyncId);
      expect(appendedUrl, uploadedSecureUrl);
      expect(await original.exists(), isTrue);
      expect(await original.readAsBytes(), originalBytes);
    });

    test('cancels a completed image without retrying its upload', () async {
      final (_, metadata) = await createPreparedMetadata();
      final box = await Hive.openBox<dynamic>(ImageSyncService.boxName);
      await box.put(
        metadata.imageId,
        metadata.toMap()
          ..['secureUrl'] = uploadedSecureUrl
          ..['status'] = 'complete',
      );
      var uploadCount = 0;
      var appendCount = 0;
      final cancelledIds = <String>[];
      final service = ImageSyncService(
        signedWebpUploader: (_, __) async {
          uploadCount++;
          return const CloudinaryUploadResult(
            publicId: uploadedCloudinaryPublicId,
            secureUrl: uploadedSecureUrl,
          );
        },
        customerImageUrlAppender: (_, __) async {
          appendCount++;
        },
        customerImageUrlCanceller: (_, publicId) async {
          cancelledIds.add(publicId);
        },
      );

      await service.cancelImage(
        factoryId: metadata.factoryId,
        recordSyncId: metadata.recordSyncId,
        imageReference: uploadedSecureUrl,
      );
      final cancelledMetadata = await service.getMetadata(metadata.imageId);

      expect(cancelledMetadata?.status, ImageSyncMetadata.cancelledStatus);
      expect(cancelledMetadata?.cancellationSynced, isTrue);
      expect(cancelledIds, [
        'assets/folders/home/smart_sheet/factory-1/$uploadedPublicId',
      ]);
      expect(uploadCount, 0);
      expect(appendCount, 0);
    });

    test('cancels an image while its upload is in progress', () async {
      final (original, metadata) = await createPreparedMetadata();
      var uploadCount = 0;
      var appendCount = 0;
      var cancelCount = 0;
      late ImageSyncService service;
      service = ImageSyncService(
        signatureRequester: (_, __, folder, publicId) async =>
            signedParameters(folder: folder, publicId: publicId),
        signedWebpUploader: (_, parameters) async {
          uploadCount++;
          await service.cancelImage(
            factoryId: metadata.factoryId,
            recordSyncId: metadata.recordSyncId,
            imageReference: original.path,
          );
          return uploadResultFor(parameters);
        },
        customerImageUrlAppender: (_, __) async {
          appendCount++;
        },
        customerImageUrlCanceller: (_, publicId) async {
          expect(
            publicId,
            'assets/folders/home/smart_sheet/factory-1/$uploadedPublicId',
          );
          cancelCount++;
        },
      );

      final result = await service.syncImage(metadata.imageId);

      expect(result.status, ImageSyncMetadata.cancelledStatus);
      expect(result.secureUrl, uploadedSecureUrl);
      expect(result.cancellationSynced, isTrue);
      expect(uploadCount, 1);
      expect(cancelCount, 1);
      expect(appendCount, 0);
    });

    test('does not append when deletion follows upload success', () async {
      final (_, metadata) = await createPreparedMetadata();
      var uploadCompleted = false;
      var appendCount = 0;
      late final ImageSyncService service;
      service = ImageSyncService(
        signatureRequester: (_, __, folder, publicId) async =>
            signedParameters(folder: folder, publicId: publicId),
        signedWebpUploader: (_, parameters) async {
          final upload = uploadResultFor(parameters);
          uploadCompleted = true;
          await service.cancelImage(
            factoryId: metadata.factoryId,
            recordSyncId: metadata.recordSyncId,
            imageReference: metadata.localOriginalPath,
          );
          return upload;
        },
        customerImageUrlAppender: (_, __) async {
          appendCount++;
        },
        customerImageUrlCanceller: (_, __) async {
          expect(uploadCompleted, isTrue);
        },
      );

      final result = await service.syncImage(metadata.imageId);

      expect(result.status, ImageSyncMetadata.cancelledStatus);
      expect(result.secureUrl, uploadedSecureUrl);
      expect(appendCount, 0);
    });

    test('a cancellation waits for an in-flight append and removes its URL',
        () async {
      final (_, metadata) = await createPreparedMetadata();
      final transactionTail = Completer<void>();
      Future<void> tail = transactionTail.future;
      final appendStarted = Completer<void>();
      final allowAppend = Completer<void>();
      final customerImages = <String>[];
      final cancelledPublicIds = <String>{};

      Future<T> transaction<T>(Future<T> Function() action) async {
        final previous = tail;
        final release = Completer<void>();
        tail = release.future;
        await previous;
        try {
          return await action();
        } finally {
          release.complete();
        }
      }

      final service = ImageSyncService(
        signatureRequester: (_, __, folder, publicId) async =>
            signedParameters(folder: folder, publicId: publicId),
        signedWebpUploader: (_, parameters) async =>
            uploadResultFor(parameters),
        customerImageUrlAppender: (_, url) => transaction(() async {
          if (!appendStarted.isCompleted) appendStarted.complete();
          await allowAppend.future;
          final publicId = url.split('/').last.replaceFirst('.webp', '');
          if (cancelledPublicIds.contains(publicId)) {
            throw StateError('image was cancelled');
          }
          customerImages.add(url);
        }),
        customerImageUrlCanceller: (_, publicId) => transaction(() async {
          final basePublicId = publicId.split('/').last;
          cancelledPublicIds.add(basePublicId);
          customerImages.removeWhere(
            (url) => url.endsWith('$basePublicId.webp'),
          );
        }),
      );
      transactionTail.complete();

      final sync = service.syncImage(metadata.imageId);
      await appendStarted.future.timeout(const Duration(seconds: 5));
      final cancellation = service.cancelImage(
        factoryId: metadata.factoryId,
        recordSyncId: metadata.recordSyncId,
        imageReference: uploadedSecureUrl,
      );
      allowAppend.complete();
      await Future.wait([sync, cancellation]);

      expect(customerImages, isEmpty);
      expect(
        (await service.getMetadata(metadata.imageId))?.status,
        ImageSyncMetadata.cancelledStatus,
      );
    });

    test('cancelled images are not retried as uploads', () async {
      final (_, metadata) = await createPreparedMetadata();
      var uploadCount = 0;
      var cancelCount = 0;
      final service = ImageSyncService(
        signedWebpUploader: (_, __) async {
          uploadCount++;
          return const CloudinaryUploadResult(
            publicId: uploadedCloudinaryPublicId,
            secureUrl: uploadedSecureUrl,
          );
        },
        customerImageUrlCanceller: (_, __) async {
          cancelCount++;
          if (cancelCount == 1) {
            throw StateError('temporary cancellation error');
          }
        },
      );

      await expectLater(
        service.cancelImage(
          factoryId: metadata.factoryId,
          recordSyncId: metadata.recordSyncId,
          imageReference: metadata.localOriginalPath,
        ),
        throwsA(isA<StateError>()),
      );
      final retried = await service.syncImage(metadata.imageId);

      expect(retried.status, ImageSyncMetadata.cancelledStatus);
      expect(retried.cancellationSynced, isTrue);
      expect(uploadCount, 0);
      expect(cancelCount, 2);
    });

    test('reselecting a cancelled local image reserves a new public_id',
        () async {
      final original = await createEncodedImage(
        'application-documents/app_images/reselected.png',
        'png',
      );
      await registerSelectedImage(original);
      final firstMetadata = await onlyRegisteredMetadata();
      final box = await Hive.openBox<dynamic>(ImageSyncService.boxName);
      await box.put(
        firstMetadata.imageId,
        firstMetadata.toMap()
          ..['publicId'] = uploadedPublicId
          ..['cloudinaryFolder'] = 'assets/folders/home/smart_sheet/factory-1',
      );
      final cancellationService = ImageSyncService(
        customerImageUrlCanceller: (_, __) async {},
      );
      await cancellationService.cancelImage(
        factoryId: firstMetadata.factoryId,
        recordSyncId: firstMetadata.recordSyncId,
        imageReference: original.path,
      );

      await ImageSyncService().registerSelectedLocalImages(
        localImagePaths: [original.path],
        factoryId: firstMetadata.factoryId,
        recordSyncId: firstMetadata.recordSyncId,
        recordType: 'customers',
      );
      final metadataRecords = box.values
          .map(
            (value) => ImageSyncMetadata.fromMap(
              Map<Object?, Object?>.from(value as Map),
            ),
          )
          .toList();
      final reselected = metadataRecords.singleWhere(
        (entry) => entry.status != ImageSyncMetadata.cancelledStatus,
      );

      final uploaded = await ImageSyncService(
        signatureRequester: (_, __, folder, publicId) async =>
            signedParameters(folder: folder, publicId: publicId),
        signedWebpUploader: (_, parameters) async =>
            uploadResultFor(parameters),
        customerImageUrlAppender: (_, __) async {},
      ).syncImage(reselected.imageId);

      expect(metadataRecords, hasLength(2));
      expect(reselected.imageId, isNot(firstMetadata.imageId));
      expect(uploaded.publicId, isNot(uploadedPublicId));
      expect(uploaded.status, 'complete');
    });

    test('Cloudinary signed upload sends the actual WebP with signed fields',
        () async {
      final (_, metadata) = await createPreparedMetadata();
      final webpFile = File(metadata.localWebpPath!);
      final webpBytes = await webpFile.readAsBytes();
      final client = _RecordingMultipartClient();
      final parameters = signedParameters();

      final result = await CloudinaryService.uploadSignedWebp(
        webpFile,
        signedParameters: parameters,
        httpClient: client,
      );

      expect(result.publicId, uploadedCloudinaryPublicId);
      expect(result.secureUrl, uploadedSecureUrl);
      expect(client.multipartRequest.url.toString(),
          'https://api.cloudinary.com/v1_1/f0yihpiy/image/upload');
      expect(client.multipartRequest.fields['api_key'], parameters['api_key']);
      expect(
          client.multipartRequest.fields['timestamp'], parameters['timestamp']);
      expect(client.multipartRequest.fields['folder'], parameters['folder']);
      expect(
        client.multipartRequest.fields['public_id'],
        parameters['public_id'],
      );
      expect(
        client.multipartRequest.fields['signature'],
        parameters['signature'],
      );
      expect(
        client.multipartRequest.fields['overwrite'],
        parameters['overwrite'],
      );
      expect(
        client.multipartRequest.fields.containsKey('upload_preset'),
        isFalse,
      );
      expect(client.multipartRequest.files.single.field, 'file');
      expect(client.multipartRequest.files.single.filename, endsWith('.webp'));
      expect(_containsBytes(client.bodyBytes, webpBytes), isTrue);
    });

    test('records upload failure and retries the prepared WebP', () async {
      final (_, metadata) = await createPreparedMetadata();
      var uploadCount = 0;
      var appendCount = 0;
      final service = ImageSyncService(
        signatureRequester: (_, __, folder, publicId) async =>
            signedParameters(folder: folder, publicId: publicId),
        signedWebpUploader: (_, __) async {
          uploadCount++;
          if (uploadCount == 1) throw StateError('temporary upload failure');
          return const CloudinaryUploadResult(
            publicId: uploadedCloudinaryPublicId,
            secureUrl: uploadedSecureUrl,
          );
        },
        customerImageUrlAppender: (_, __) async {
          appendCount++;
        },
      );

      await expectLater(
        service.syncImage(metadata.imageId),
        throwsA(isA<StateError>()),
      );
      final failedMetadata = await service.getMetadata(metadata.imageId);
      expect(failedMetadata?.status, 'retryable_error');
      expect(failedMetadata?.retryCount, 1);
      expect(failedMetadata?.nextRetryAt, isNotNull);
      expect(failedMetadata?.lastError, contains('temporary upload failure'));
      expect(failedMetadata?.publicId, uploadedPublicId);
      expect(failedMetadata?.cloudinaryFolder,
          'assets/folders/home/smart_sheet/factory-1');

      final completed = await service.syncImage(metadata.imageId);
      expect(completed.status, 'complete');
      expect(uploadCount, 2);
      expect(appendCount, 1);
    });

    test('persists and reuses upload identity before every upload attempt',
        () async {
      final file = await createEncodedImage(
        'application-documents/app_images/retry-identity.png',
        'png',
      );
      await registerSelectedImage(file);
      final metadata = await onlyRegisteredMetadata();
      late ImageSyncService service;
      final requestedIdentities = <(String, String)>[];
      var uploadCount = 0;
      service = ImageSyncService(
        signatureRequester: (_, __, folder, publicId) async {
          final stored = await service.getMetadata(metadata.imageId);
          expect(stored?.cloudinaryFolder, folder);
          expect(stored?.publicId, publicId);
          requestedIdentities.add((folder, publicId));
          return signedParameters(folder: folder, publicId: publicId);
        },
        signedWebpUploader: (_, parameters) async {
          uploadCount++;
          if (uploadCount == 1) throw StateError('lost upload response');
          return CloudinaryUploadResult(
            publicId: '${parameters['folder']}/${parameters['public_id']}',
            secureUrl: 'https://res.cloudinary.com/f0yihpiy/image/upload/'
                'v123/${parameters['folder']}/${parameters['public_id']}.webp',
          );
        },
        customerImageUrlAppender: (_, __) async {},
      );

      await expectLater(
        service.syncImage(metadata.imageId),
        throwsA(isA<StateError>()),
      );
      final firstAttempt = await service.getMetadata(metadata.imageId);
      expect(firstAttempt?.publicId, isNotNull);
      expect(firstAttempt?.cloudinaryFolder,
          'assets/folders/home/smart_sheet/factory-1');

      await service.syncImage(metadata.imageId);

      expect(requestedIdentities, hasLength(2));
      expect(requestedIdentities[0], requestedIdentities[1]);
      expect(requestedIdentities.first.$2, firstAttempt?.publicId);
      expect(uploadCount, 2);
    });

    test('retries a failed RPC without uploading the WebP again', () async {
      final (_, metadata) = await createPreparedMetadata();
      var uploadCount = 0;
      var appendCount = 0;
      final service = ImageSyncService(
        signatureRequester: (_, __, folder, publicId) async =>
            signedParameters(folder: folder, publicId: publicId),
        signedWebpUploader: (_, __) async {
          uploadCount++;
          return const CloudinaryUploadResult(
            publicId: uploadedCloudinaryPublicId,
            secureUrl: uploadedSecureUrl,
          );
        },
        customerImageUrlAppender: (_, __) async {
          appendCount++;
          if (appendCount == 1) throw StateError('temporary RPC failure');
        },
      );

      await expectLater(
        service.syncImage(metadata.imageId),
        throwsA(isA<StateError>()),
      );
      final pendingMetadata = await service.getMetadata(metadata.imageId);
      expect(pendingMetadata?.status, 'uploaded_pending_append');
      expect(pendingMetadata?.secureUrl, uploadedSecureUrl);
      expect(pendingMetadata?.retryCount, 1);

      final completed = await service.syncImage(metadata.imageId);
      expect(completed.status, 'complete');
      expect(uploadCount, 1);
      expect(appendCount, 2);
    });

    test('duplicate RPC retry leaves only one copy of the URL', () async {
      final (_, metadata) = await createPreparedMetadata();
      final appendedUrls = <String>{};
      var uploadCount = 0;
      var appendCount = 0;
      final service = ImageSyncService(
        signatureRequester: (_, __, folder, publicId) async =>
            signedParameters(folder: folder, publicId: publicId),
        signedWebpUploader: (_, __) async {
          uploadCount++;
          return const CloudinaryUploadResult(
            publicId: uploadedCloudinaryPublicId,
            secureUrl: uploadedSecureUrl,
          );
        },
        customerImageUrlAppender: (_, url) async {
          appendCount++;
          appendedUrls.add(url);
          if (appendCount == 1) throw StateError('response lost after append');
        },
      );

      await expectLater(
        service.syncImage(metadata.imageId),
        throwsA(isA<StateError>()),
      );
      await service.syncImage(metadata.imageId);

      expect(appendedUrls, {uploadedSecureUrl});
      expect(uploadCount, 1);
      expect(appendCount, 2);
    });

    test('appending a new URL preserves existing customer image references',
        () async {
      final (_, metadata) = await createPreparedMetadata();
      final existingUrls = <String>['https://example.test/older-image.png'];
      final service = ImageSyncService(
        signatureRequester: (_, __, folder, publicId) async =>
            signedParameters(folder: folder, publicId: publicId),
        signedWebpUploader: (_, __) async => const CloudinaryUploadResult(
          publicId: uploadedCloudinaryPublicId,
          secureUrl: uploadedSecureUrl,
        ),
        customerImageUrlAppender: (_, url) async {
          if (!existingUrls.contains(url)) existingUrls.add(url);
        },
      );

      await service.syncImage(metadata.imageId);

      expect(existingUrls, [
        'https://example.test/older-image.png',
        uploadedSecureUrl,
      ]);
    });

    test('rejects a Cloudinary URL associated with another factory', () async {
      final (_, metadata) = await createPreparedMetadata();
      var appendCount = 0;
      final service = ImageSyncService(
        signatureRequester: (_, __, folder, publicId) async =>
            signedParameters(folder: folder, publicId: publicId),
        signedWebpUploader: (_, __) async => const CloudinaryUploadResult(
          publicId: 'assets/folders/home/smart_sheet/factory-2/'
              '11111111-1111-4111-8111-111111111111',
          secureUrl: 'https://res.cloudinary.com/f0yihpiy/image/upload/v123/'
              'assets/folders/home/smart_sheet/factory-2/'
              '11111111-1111-4111-8111-111111111111.webp',
        ),
        customerImageUrlAppender: (_, __) async {
          appendCount++;
        },
      );

      await expectLater(
        service.syncImage(metadata.imageId),
        throwsA(isA<FormatException>()),
      );
      expect(appendCount, 0);
      expect((await service.getMetadata(metadata.imageId))?.secureUrl, isNull);
    });

    test('worker uploads a registered local image and preserves its source',
        () async {
      final original = await createEncodedImage(
        'application-documents/app_images/worker-source.png',
        'png',
      );
      final originalBytes = await original.readAsBytes();
      await registerSelectedImage(original);
      final metadata = await onlyRegisteredMetadata();
      var uploadCount = 0;
      var appendCount = 0;
      final service = ImageSyncService(
        signatureRequester: (_, __, folder, publicId) async =>
            signedParameters(folder: folder, publicId: publicId),
        signedWebpUploader: (_, parameters) async {
          uploadCount++;
          return uploadResultFor(parameters);
        },
        customerImageUrlAppender: (_, __) async {
          appendCount++;
        },
      );

      await service.syncDueImages();

      final completed = await service.getMetadata(metadata.imageId);
      expect(completed?.status, 'complete');
      expect(uploadCount, 1);
      expect(appendCount, 1);
      expect(await original.exists(), isTrue);
      expect(await original.readAsBytes(), originalBytes);
    });

    test('worker retries a valid uploaded URL using RPC only', () async {
      final (_, metadata) = await createPreparedMetadata();
      final box = await Hive.openBox<dynamic>(ImageSyncService.boxName);
      final stored = metadata.toMap()
        ..['secureUrl'] = uploadedSecureUrl
        ..['status'] = 'uploaded_pending_append';
      await box.put(metadata.imageId, stored);
      var signatureCount = 0;
      var uploadCount = 0;
      var appendCount = 0;
      final service = ImageSyncService(
        signatureRequester: (_, __, folder, publicId) async {
          signatureCount++;
          return signedParameters(folder: folder, publicId: publicId);
        },
        signedWebpUploader: (_, __) async {
          uploadCount++;
          return const CloudinaryUploadResult(
            publicId: uploadedCloudinaryPublicId,
            secureUrl: uploadedSecureUrl,
          );
        },
        customerImageUrlAppender: (_, secureUrl) async {
          expect(secureUrl, uploadedSecureUrl);
          appendCount++;
        },
      );

      await service.syncDueImages();

      expect((await service.getMetadata(metadata.imageId))?.status, 'complete');
      expect(signatureCount, 0);
      expect(uploadCount, 0);
      expect(appendCount, 1);
    });

    test('worker waits for nextRetryAt and runs when it becomes due', () async {
      final original = await createEncodedImage(
        'application-documents/app_images/worker-retry.png',
        'png',
      );
      await registerSelectedImage(original);
      final metadata = await onlyRegisteredMetadata();
      final box = await Hive.openBox<dynamic>(ImageSyncService.boxName);
      final stored = metadata.toMap()
        ..['nextRetryAt'] = DateTime.now()
            .toUtc()
            .add(const Duration(seconds: 1))
            .toIso8601String();
      await box.put(metadata.imageId, stored);
      var uploadCount = 0;
      final appendStarted = Completer<void>();
      final service = ImageSyncService(
        signatureRequester: (_, __, folder, publicId) async =>
            signedParameters(folder: folder, publicId: publicId),
        signedWebpUploader: (_, parameters) async {
          uploadCount++;
          return uploadResultFor(parameters);
        },
        customerImageUrlAppender: (_, __) async {
          if (!appendStarted.isCompleted) appendStarted.complete();
        },
      );

      await service.syncDueImages();
      expect(uploadCount, 0);

      await appendStarted.future.timeout(const Duration(seconds: 5));
      ImageSyncMetadata? completed;
      for (var attempt = 0; attempt < 50; attempt++) {
        completed = await service.getMetadata(metadata.imageId);
        if (completed?.status == 'complete') break;
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }

      expect(completed?.status, 'complete');
      expect(uploadCount, 1);
    });

    test('overlapping worker request processes an image added mid-run',
        () async {
      final firstImage = await createEncodedImage(
        'application-documents/app_images/worker-first.png',
        'png',
      );
      await registerSelectedImage(firstImage);
      final firstMetadata = await onlyRegisteredMetadata();
      final firstUploadStarted = Completer<void>();
      final allowFirstUpload = Completer<void>();
      final requestedSyncIds = <String>[];
      final service = ImageSyncService(
        signatureRequester: (_, syncId, folder, publicId) async {
          requestedSyncIds.add(syncId);
          return signedParameters(folder: folder, publicId: publicId);
        },
        signedWebpUploader: (_, parameters) async {
          if (requestedSyncIds.length == 1) {
            firstUploadStarted.complete();
            await allowFirstUpload.future;
          }
          return uploadResultFor(parameters);
        },
        customerImageUrlAppender: (_, __) async {},
      );

      final firstRun = service.syncDueImages();
      await firstUploadStarted.future.timeout(const Duration(seconds: 5));

      final secondImage = await createEncodedImage(
        'application-documents/app_images/worker-second.png',
        'png',
      );
      final secondMetadata = createMetadataWithId(
        secondImage,
        imageId: '22222222-2222-4222-8222-222222222222',
        factoryId: 'factory-1',
        recordSyncId: 'record-2',
      );
      final box = await Hive.openBox<dynamic>(ImageSyncService.boxName);
      await box.put(secondMetadata.imageId, secondMetadata.toMap());
      final overlappingRun = service.syncDueImages();

      allowFirstUpload.complete();
      await Future.wait([firstRun, overlappingRun]);

      expect((await service.getMetadata(firstMetadata.imageId))?.status,
          'complete');
      expect((await service.getMetadata(secondMetadata.imageId))?.status,
          'complete');
      expect(requestedSyncIds, containsAll(['record-1', 'record-2']));
      expect(requestedSyncIds, hasLength(2));
    });

    test('concurrent worker calls share a run and do not duplicate an image',
        () async {
      final original = await createEncodedImage(
        'application-documents/app_images/worker-concurrent.png',
        'png',
      );
      await registerSelectedImage(original);
      final metadata = await onlyRegisteredMetadata();
      final uploadStarted = Completer<void>();
      final allowUpload = Completer<void>();
      var uploadCount = 0;
      var appendCount = 0;
      final service = ImageSyncService(
        signatureRequester: (_, __, folder, publicId) async =>
            signedParameters(folder: folder, publicId: publicId),
        signedWebpUploader: (_, parameters) async {
          uploadCount++;
          if (!uploadStarted.isCompleted) uploadStarted.complete();
          await allowUpload.future;
          return uploadResultFor(parameters);
        },
        customerImageUrlAppender: (_, __) async {
          appendCount++;
        },
      );

      final firstRun = service.syncDueImages();
      await uploadStarted.future.timeout(const Duration(seconds: 5));
      final overlappingRun = service.syncDueImages();
      allowUpload.complete();
      await Future.wait([firstRun, overlappingRun]);

      expect((await service.getMetadata(metadata.imageId))?.status, 'complete');
      expect(uploadCount, 1);
      expect(appendCount, 1);
    });

    test('worker does not change or release another active lease', () async {
      final original = await createEncodedImage(
        'application-documents/app_images/worker-lease-owner.png',
        'png',
      );
      await registerSelectedImage(original);
      final metadata = await onlyRegisteredMetadata();
      final box = await Hive.openBox<dynamic>(ImageSyncService.boxName);
      final otherLeaseUntil = DateTime.now()
          .toUtc()
          .add(const Duration(minutes: 2))
          .toIso8601String();
      var stored = metadata.toMap()
        ..['leaseToken'] = 'other-owner'
        ..['leaseUntil'] = otherLeaseUntil;
      await box.put(metadata.imageId, stored);
      var uploadCount = 0;
      final service = ImageSyncService(
        signatureRequester: (_, __, folder, publicId) async =>
            signedParameters(folder: folder, publicId: publicId),
        signedWebpUploader: (_, __) async {
          uploadCount++;
          return const CloudinaryUploadResult(
            publicId: uploadedCloudinaryPublicId,
            secureUrl: uploadedSecureUrl,
          );
        },
        customerImageUrlAppender: (_, __) async {},
      );

      await service.syncDueImages();

      stored = Map<String, dynamic>.from(
        Map<Object?, Object?>.from(box.get(metadata.imageId) as Map),
      );
      expect(stored['leaseToken'], 'other-owner');
      expect(stored['leaseUntil'], otherLeaseUntil);
      expect(stored['status'], ImageSyncMetadata.initialStatus);
      expect(uploadCount, 0);
    });

    test('worker cannot update or release a lease replaced during sync',
        () async {
      final original = await createEncodedImage(
        'application-documents/app_images/worker-replaced-lease.png',
        'png',
      );
      await registerSelectedImage(original);
      final metadata = await onlyRegisteredMetadata();
      final box = await Hive.openBox<dynamic>(ImageSyncService.boxName);
      final replacementLeaseUntil = DateTime.now()
          .toUtc()
          .add(const Duration(minutes: 2))
          .toIso8601String();
      var uploadCount = 0;
      final service = ImageSyncService(
        signatureRequester: (_, __, folder, publicId) async =>
            signedParameters(folder: folder, publicId: publicId),
        signedWebpUploader: (_, parameters) async {
          uploadCount++;
          final stored = Map<String, dynamic>.from(
            Map<Object?, Object?>.from(box.get(metadata.imageId) as Map),
          )
            ..['leaseToken'] = 'replacement-owner'
            ..['leaseUntil'] = replacementLeaseUntil;
          await box.put(metadata.imageId, stored);
          return uploadResultFor(parameters);
        },
        customerImageUrlAppender: (_, __) async {
          fail('RPC must not run after lease ownership changes');
        },
      );

      await service.syncDueImages();

      final stored = Map<Object?, Object?>.from(
        box.get(metadata.imageId) as Map,
      );
      expect(stored['leaseToken'], 'replacement-owner');
      expect(stored['leaseUntil'], replacementLeaseUntil);
      expect(stored['status'], ImageSyncMetadata.initialStatus);
      expect(uploadCount, 1);
    });

    test('worker reclaims and processes a record after its lease expires',
        () async {
      final original = await createEncodedImage(
        'application-documents/app_images/worker-expired-lease.png',
        'png',
      );
      await registerSelectedImage(original);
      final metadata = await onlyRegisteredMetadata();
      final box = await Hive.openBox<dynamic>(ImageSyncService.boxName);
      final stored = metadata.toMap()
        ..['leaseToken'] = 'expired-owner'
        ..['leaseUntil'] = DateTime.now()
            .toUtc()
            .subtract(const Duration(seconds: 1))
            .toIso8601String();
      await box.put(metadata.imageId, stored);
      var uploadCount = 0;
      final service = ImageSyncService(
        signatureRequester: (_, __, folder, publicId) async =>
            signedParameters(folder: folder, publicId: publicId),
        signedWebpUploader: (_, parameters) async {
          uploadCount++;
          return uploadResultFor(parameters);
        },
        customerImageUrlAppender: (_, __) async {},
      );

      await service.syncDueImages();

      expect((await service.getMetadata(metadata.imageId))?.status, 'complete');
      expect((await service.getMetadata(metadata.imageId))?.leaseToken, isNull);
      expect(uploadCount, 1);
    });

    test('one failed image does not prevent processing another image',
        () async {
      final invalidImage = await createImageAt(
        'application-documents/app_images/worker-invalid.jpg',
      );
      final validImage = await createEncodedImage(
        'application-documents/app_images/worker-valid.png',
        'png',
      );
      await registerSelectedImage(invalidImage);
      await registerSelectedImage(validImage);
      final invalidMetadata = await metadataFor(invalidImage);
      final validMetadata = await metadataFor(validImage);
      var uploadCount = 0;
      var appendCount = 0;
      final service = ImageSyncService(
        signatureRequester: (_, __, folder, publicId) async =>
            signedParameters(folder: folder, publicId: publicId),
        signedWebpUploader: (_, parameters) async {
          uploadCount++;
          return uploadResultFor(parameters);
        },
        customerImageUrlAppender: (_, __) async {
          appendCount++;
        },
      );

      await service.syncDueImages();

      expect(
        (await service.getMetadata(invalidMetadata.imageId))?.status,
        'retryable_error',
      );
      expect(
        (await service.getMetadata(validMetadata.imageId))?.status,
        'complete',
      );
      expect(uploadCount, 1);
      expect(appendCount, 1);
      expect(await invalidImage.exists(), isTrue);
      expect(await validImage.exists(), isTrue);
    });

    test('worker skips unknown statuses and invalid metadata', () async {
      final original = await createEncodedImage(
        'application-documents/app_images/worker-unknown-status.png',
        'png',
      );
      await registerSelectedImage(original);
      final metadata = await onlyRegisteredMetadata();
      final box = await Hive.openBox<dynamic>(ImageSyncService.boxName);
      final unknownStatus = metadata.toMap()..['status'] = 'future_status';
      await box.put(metadata.imageId, unknownStatus);
      await box.put('broken-record', {'status': 'local_registered'});
      var uploadCount = 0;
      final service = ImageSyncService(
        signatureRequester: (_, __, folder, publicId) async =>
            signedParameters(folder: folder, publicId: publicId),
        signedWebpUploader: (_, __) async {
          uploadCount++;
          return const CloudinaryUploadResult(
            publicId: uploadedCloudinaryPublicId,
            secureUrl: uploadedSecureUrl,
          );
        },
        customerImageUrlAppender: (_, __) async {},
      );

      await service.syncDueImages();

      expect((await service.getMetadata(metadata.imageId))?.status,
          'future_status');
      expect(uploadCount, 0);
    });

    Future<ImageSyncMetadata> prepareCancelledComplete() async {
      final (_, metadata) = await createPreparedMetadata();
      final box = await Hive.openBox<dynamic>(ImageSyncService.boxName);
      await box.put(
        metadata.imageId,
        metadata.toMap()
          ..['secureUrl'] = uploadedSecureUrl
          ..['status'] = 'complete',
      );
      return metadata;
    }

    test('cancellation success records Supabase sync then deletes Cloudinary',
        () async {
      final metadata = await prepareCancelledComplete();
      final cancelledIds = <String>[];
      final deletedIds = <String>[];
      final service = ImageSyncService(
        customerImageUrlCanceller: (_, publicId) async {
          cancelledIds.add(publicId);
        },
        cloudinaryImageDeleter: (_, publicId) async {
          deletedIds.add(publicId);
        },
      );

      await service.cancelImage(
        factoryId: metadata.factoryId,
        recordSyncId: metadata.recordSyncId,
        imageReference: uploadedSecureUrl,
      );
      final result = await service.getMetadata(metadata.imageId);

      expect(result?.status, ImageSyncMetadata.cancelledStatus);
      expect(result?.cancellationSynced, isTrue);
      expect(result?.cloudinaryDeletionSynced, isTrue);
      expect(cancelledIds, [
        'assets/folders/home/smart_sheet/factory-1/$uploadedPublicId',
      ]);
      expect(deletedIds, [
        'assets/folders/home/smart_sheet/factory-1/$uploadedPublicId',
      ]);
    });

    test('Cloudinary deletion runs only after Supabase cancellation succeeds',
        () async {
      final metadata = await prepareCancelledComplete();
      final order = <String>[];
      var failCancellation = true;
      final service = ImageSyncService(
        customerImageUrlCanceller: (_, __) async {
          order.add('cancel');
          if (failCancellation) {
            throw StateError('temporary cancellation error');
          }
        },
        cloudinaryImageDeleter: (_, __) async {
          order.add('delete');
        },
      );

      await expectLater(
        service.cancelImage(
          factoryId: metadata.factoryId,
          recordSyncId: metadata.recordSyncId,
          imageReference: uploadedSecureUrl,
        ),
        throwsA(isA<StateError>()),
      );
      expect(order, ['cancel']);
      final pending = await service.getMetadata(metadata.imageId);
      expect(pending?.cancellationSynced, isFalse);
      expect(pending?.cloudinaryDeletionSynced, isFalse);

      failCancellation = false;
      await service.syncImage(metadata.imageId);

      expect(order, ['cancel', 'cancel', 'delete']);
      final done = await service.getMetadata(metadata.imageId);
      expect(done?.cancellationSynced, isTrue);
      expect(done?.cloudinaryDeletionSynced, isTrue);
    });

    test('Cloudinary deletion success is recorded independently', () async {
      final metadata = await prepareCancelledComplete();
      final service = ImageSyncService(
        customerImageUrlCanceller: (_, __) async {},
        cloudinaryImageDeleter: (_, __) async {},
      );

      await service.cancelImage(
        factoryId: metadata.factoryId,
        recordSyncId: metadata.recordSyncId,
        imageReference: uploadedSecureUrl,
      );
      final result = await service.getMetadata(metadata.imageId);

      expect(result?.cancellationSynced, isTrue);
      expect(result?.cloudinaryDeletionSynced, isTrue);
      expect(result?.cloudinaryDeletionRetryCount, 0);
      expect(result?.cloudinaryDeletionNextRetryAt, isNull);
      expect(result?.cloudinaryDeletionLastError, isNull);
    });

    test('Cloudinary deletion failure schedules an independent retry',
        () async {
      final metadata = await prepareCancelledComplete();
      final service = ImageSyncService(
        customerImageUrlCanceller: (_, __) async {},
        cloudinaryImageDeleter: (_, __) async =>
            throw StateError('cloudinary unavailable'),
      );

      // The Cloudinary failure must not surface to the cancellation caller.
      await service.cancelImage(
        factoryId: metadata.factoryId,
        recordSyncId: metadata.recordSyncId,
        imageReference: uploadedSecureUrl,
      );
      final result = await service.getMetadata(metadata.imageId);

      expect(result?.status, ImageSyncMetadata.cancelledStatus);
      expect(result?.cancellationSynced, isTrue);
      expect(result?.cloudinaryDeletionSynced, isFalse);
      expect(result?.cloudinaryDeletionRetryCount, 1);
      expect(result?.cloudinaryDeletionNextRetryAt, isNotNull);
      expect(result?.cloudinaryDeletionLastError, contains('cloudinary'));
      // The Supabase cancellation retry state stays untouched.
      expect(result?.retryCount, 0);
      expect(result?.nextRetryAt, isNull);
    });

    test(
        'retrying Cloudinary deletion does not repeat a successful cancellation',
        () async {
      final metadata = await prepareCancelledComplete();
      var cancelCount = 0;
      var deleteCount = 0;
      final service = ImageSyncService(
        customerImageUrlCanceller: (_, __) async {
          cancelCount++;
        },
        cloudinaryImageDeleter: (_, __) async {
          deleteCount++;
          if (deleteCount == 1) throw StateError('first delete fails');
        },
      );

      await service.cancelImage(
        factoryId: metadata.factoryId,
        recordSyncId: metadata.recordSyncId,
        imageReference: uploadedSecureUrl,
      );
      expect(cancelCount, 1);
      expect(deleteCount, 1);

      final retried = await service.syncImage(metadata.imageId);

      expect(retried.status, ImageSyncMetadata.cancelledStatus);
      expect(cancelCount, 1);
      expect(deleteCount, 2);
      expect(retried.cancellationSynced, isTrue);
      expect(retried.cloudinaryDeletionSynced, isTrue);
    });

    test('treats a no-op Cloudinary response (not found) as success', () async {
      // The Edge Function maps Cloudinary "not found" to a 2xx response, so the
      // client observes a normal completion and records the deletion as synced.
      final metadata = await prepareCancelledComplete();
      final service = ImageSyncService(
        customerImageUrlCanceller: (_, __) async {},
        cloudinaryImageDeleter: (_, __) async {},
      );

      await service.cancelImage(
        factoryId: metadata.factoryId,
        recordSyncId: metadata.recordSyncId,
        imageReference: uploadedSecureUrl,
      );
      final result = await service.getMetadata(metadata.imageId);

      expect(result?.cloudinaryDeletionSynced, isTrue);
      expect(result?.cloudinaryDeletionRetryCount, 0);
    });

    test('a cancelled image is never uploaded again during Cloudinary deletion',
        () async {
      final metadata = await prepareCancelledComplete();
      var uploadCount = 0;
      var appendCount = 0;
      final service = ImageSyncService(
        signedWebpUploader: (_, __) async {
          uploadCount++;
          return const CloudinaryUploadResult(
            publicId: uploadedCloudinaryPublicId,
            secureUrl: uploadedSecureUrl,
          );
        },
        customerImageUrlAppender: (_, __) async {
          appendCount++;
        },
        customerImageUrlCanceller: (_, __) async {},
        cloudinaryImageDeleter: (_, __) async {},
      );

      await service.cancelImage(
        factoryId: metadata.factoryId,
        recordSyncId: metadata.recordSyncId,
        imageReference: uploadedSecureUrl,
      );
      final result = await service.syncImage(metadata.imageId);

      expect(result.status, ImageSyncMetadata.cancelledStatus);
      expect(uploadCount, 0);
      expect(appendCount, 0);
    });

    test('reads metadata records that predate the Cloudinary deletion fields',
        () async {
      final file = await createImageFile();
      final legacyMap = createMetadata(file).toMap()
        ..remove('cloudinaryDeletionSynced')
        ..remove('cloudinaryDeletionRetryCount')
        ..remove('cloudinaryDeletionNextRetryAt')
        ..remove('cloudinaryDeletionLastError');

      final restored = ImageSyncMetadata.fromMap(legacyMap);

      expect(restored.cloudinaryDeletionSynced, isFalse);
      expect(restored.cloudinaryDeletionRetryCount, 0);
      expect(restored.cloudinaryDeletionNextRetryAt, isNull);
      expect(restored.cloudinaryDeletionLastError, isNull);
    });
  });
}
