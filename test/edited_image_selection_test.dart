import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:path/path.dart' as p;
import 'package:smart_sheet/models/image_sync_metadata.dart';
import 'package:smart_sheet/services/image_sync_service.dart';
import 'package:smart_sheet/utils/edited_image_selection.dart';

void main() {
  late Directory tempDir;
  var copiedFileIndex = 0;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('edited_image_selection');
    Hive.init(tempDir.path);
    copiedFileIndex = 0;
  });

  tearDown(() async {
    await Hive.close();
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  Future<File> createImage(String name) async {
    final file = File(p.join(tempDir.path, name));
    await file.parent.create(recursive: true);
    await file.writeAsBytes([1, 2, 3, 4]);
    return file;
  }

  Future<String> copyNewImage(File source) async {
    copiedFileIndex++;
    final destination = File(
      p.join(tempDir.path, 'app_images', 'copy_$copiedFileIndex.jpg'),
    );
    await destination.parent.create(recursive: true);
    await source.copy(destination.path);
    return destination.path;
  }

  Map<String, String> existingReferences(Iterable<File> files) => {
        for (final file in files) localImagePathKey(file.path): file.path,
      };

  Future<EditedImageSelection> select(
    List<dynamic> selectedImages, {
    Map<String, String> existing = const {},
    String? legacyImagesDirectory,
  }) {
    return buildEditedImageSelection(
      selectedImages: selectedImages,
      existingReferencesByLocalPath: existing,
      legacyImagesDirectory:
          legacyImagesDirectory ?? p.join(tempDir.path, 'images'),
      isWeb: false,
      copyNewImage: copyNewImage,
      onImageError: (error, stackTrace) {
        fail('Unexpected image selection error: $error\n$stackTrace');
      },
    );
  }

  test('returns only selected B when A and B were initially loaded', () async {
    final imageA = await createImage('a.jpg');
    final imageB = await createImage('b.jpg');

    final result = await select(
      [imageB],
      existing: existingReferences([imageA, imageB]),
    );

    expect(result.imagePaths, [imageB.path]);
    expect(result.newlyCopiedImagePaths, isEmpty);
    expect(result.selectedLocalImagePaths, [imageB.path]);
  });

  test('preserves a legacy reference when its physical file is missing',
      () async {
    final legacyDirectory = p.join(tempDir.path, 'images');
    final missingImagePath = p.join(legacyDirectory, 'missing.jpg');

    final result = await select(
      ['missing.jpg'],
      existing: {localImagePathKey(missingImagePath): 'missing.jpg'},
      legacyImagesDirectory: legacyDirectory,
    );

    expect(result.imagePaths, ['missing.jpg']);
    expect(result.newlyCopiedImagePaths, isEmpty);
    expect(result.selectedLocalImagePaths, [missingImagePath]);
    expect(await File(missingImagePath).exists(), isFalse);
  });

  test('uses platform-appropriate path-key case sensitivity', () {
    final path = p.join(tempDir.path, 'Image.JPG');

    if (Platform.isWindows) {
      expect(localImagePathKey(path), localImagePathKey(path.toUpperCase()));
    } else {
      expect(localImagePathKey(path),
          isNot(localImagePathKey(path.toUpperCase())));
    }
  });

  test('removing existing local image B saves A only', () async {
    final imageA = await createImage('a.jpg');
    final imageB = await createImage('b.jpg');

    final result = await select(
      [imageA],
      existing: existingReferences([imageA, imageB]),
    );

    expect(result.imagePaths, [imageA.path]);
    expect(result.newlyCopiedImagePaths, isEmpty);
  });

  test('removing an HTTP URL does not restore it beside a local image',
      () async {
    const url = 'https://example.test/old.jpg';
    final localImage = await createImage('local.jpg');

    final result = await select(
      [localImage],
      existing: existingReferences([localImage]),
    );

    expect(result.imagePaths, [localImage.path]);
    expect(result.imagePaths, isNot(contains(url)));
  });

  test('retains existing image and copies a newly selected image', () async {
    final existingImage = await createImage('existing.jpg');
    final newImage = await createImage('new.jpg');

    final result = await select(
      [existingImage, newImage],
      existing: existingReferences([existingImage]),
    );

    expect(result.imagePaths, [
      existingImage.path,
      p.join(tempDir.path, 'app_images', 'copy_1.jpg'),
    ]);
    expect(result.newlyCopiedImagePaths, [result.imagePaths.last]);
    expect(result.selectedLocalImagePaths, [
      existingImage.path,
      result.imagePaths.last,
    ]);
    expect(await File(result.imagePaths.last).exists(), isTrue);
  });

  test('removing a selected image does not delete its physical file', () async {
    final removedImage = await createImage('removed.jpg');

    final result = await select(
      [],
      existing: existingReferences([removedImage]),
    );

    expect(result.imagePaths, isEmpty);
    expect(result.selectedLocalImagePaths, isEmpty);
    expect(await removedImage.exists(), isTrue);
  });

  test('deduplicates File and path-string representations', () async {
    final image = await createImage('same.jpg');

    final result = await select(
      [image, image.path],
      existing: existingReferences([image]),
    );

    expect(result.imagePaths, [image.path]);
    expect(result.newlyCopiedImagePaths, isEmpty);
    expect(result.selectedLocalImagePaths, [image.path]);
  });

  test('preserves a selected relative legacy filename', () async {
    final legacyDirectory = Directory(p.join(tempDir.path, 'images'));
    await legacyDirectory.create();
    final image = File(p.join(legacyDirectory.path, 'legacy.jpg'));
    await image.writeAsBytes([1, 2, 3, 4]);

    final result = await select(
      [image],
      existing: {localImagePathKey(image.path): 'legacy.jpg'},
      legacyImagesDirectory: legacyDirectory.path,
    );

    expect(result.imagePaths, ['legacy.jpg']);
    expect(result.newlyCopiedImagePaths, isEmpty);
  });

  test('keeps the order of the remaining selected images', () async {
    final imageA = await createImage('a.jpg');
    final imageB = await createImage('b.jpg');
    final imageC = await createImage('c.jpg');

    final result = await select(
      [imageC, imageA, imageB],
      existing: existingReferences([imageA, imageB, imageC]),
    );

    expect(result.imagePaths, [imageC.path, imageA.path, imageB.path]);
  });

  test('registers metadata only after the business Hive record is committed',
      () async {
    final businessBox = await Hive.openBox<dynamic>('savedSheetSizes');
    final image = await createImage('registered.jpg');
    final metadata = ImageSyncMetadata.create(
      factoryId: 'factory-1',
      recordSyncId: 'record-1',
      recordType: 'customers',
      localOriginalPath: image.path,
    );

    await businessBox.put('record-key', {'sync_id': 'record-1'});
    await registerImagesAfterCommit(() async {
      expect(businessBox.get('record-key'), isNotNull);
      expect(await ImageSyncService().register(metadata), isTrue);
    });

    expect(businessBox.get('record-key'), {'sync_id': 'record-1'});
    expect(
      (await ImageSyncService().getMetadata(metadata.imageId))?.imageId,
      metadata.imageId,
    );
  });

  test('registration failure leaves the committed business record intact',
      () async {
    final businessBox = await Hive.openBox<dynamic>('savedSheetSizes');
    final missingImage = File(p.join(tempDir.path, 'missing.jpg'));
    final metadata = ImageSyncMetadata.create(
      factoryId: 'factory-1',
      recordSyncId: 'record-1',
      recordType: 'customers',
      localOriginalPath: missingImage.path,
    );
    await businessBox.put('record-key', {'sync_id': 'record-1'});
    await registerImagesAfterCommit(
      () => ImageSyncService().register(metadata),
    );

    expect(businessBox.get('record-key'), {'sync_id': 'record-1'});
    expect(await ImageSyncService().getMetadata(metadata.imageId), isNull);
  });

  test('registers retained and newly copied selected images after commit',
      () async {
    final businessBox = await Hive.openBox<dynamic>('savedSheetSizes');
    final retainedImage = await createImage('retained.jpg');
    final newImage = await createImage('new.jpg');
    final selection = await select(
      [retainedImage, newImage],
      existing: existingReferences([retainedImage]),
    );

    await businessBox.put('record-key', {
      'sync_id': 'record-1',
      'imagePaths': selection.imagePaths,
    });
    await registerImagesAfterCommit(
      () => ImageSyncService().registerSelectedLocalImages(
        localImagePaths: selection.selectedLocalImagePaths,
        factoryId: 'factory-1',
        recordSyncId: 'record-1',
        recordType: 'customers',
      ),
    );

    expect(
      businessBox.get('record-key')['imagePaths'],
      selection.imagePaths,
    );
    final imageBox = await Hive.openBox<dynamic>(ImageSyncService.boxName);
    expect(imageBox.values, hasLength(2));
    expect(
      imageBox.values.map(
        (value) => ImageSyncMetadata.fromMap(
          Map<Object?, Object?>.from(value as Map),
        ).localOriginalPath,
      ),
      containsAll([
        p.normalize(p.absolute(retainedImage.path)),
        p.normalize(p.absolute(selection.newlyCopiedImagePaths.single)),
      ]),
    );
  });

  test('excludes removed images, remote URLs, and missing retained files',
      () async {
    final retainedImage = await createImage('retained.jpg');
    final removedImage = await createImage('removed.jpg');
    final missingImagePath = p.join(tempDir.path, 'images', 'missing.jpg');
    const remoteUrl = 'https://example.test/remote.jpg';

    final selection = await select(
      [retainedImage, 'missing.jpg', remoteUrl],
      existing: {
        ...existingReferences([retainedImage, removedImage]),
        localImagePathKey(missingImagePath): 'missing.jpg',
      },
    );
    await registerImagesAfterCommit(
      () => ImageSyncService().registerSelectedLocalImages(
        localImagePaths: selection.selectedLocalImagePaths,
        factoryId: 'factory-1',
        recordSyncId: 'record-1',
        recordType: 'customers',
      ),
    );

    final imageBox = await Hive.openBox<dynamic>(ImageSyncService.boxName);
    expect(imageBox.values, hasLength(1));
    final metadata = ImageSyncMetadata.fromMap(
      Map<Object?, Object?>.from(imageBox.values.single as Map),
    );
    expect(metadata.localOriginalPath,
        p.normalize(p.absolute(retainedImage.path)));
    expect(
        selection.imagePaths, [retainedImage.path, 'missing.jpg', remoteUrl]);
    expect(selection.selectedLocalImagePaths, [
      retainedImage.path,
      missingImagePath,
    ]);
  });

  test('repeated retained-image saves deduplicate per record association',
      () async {
    final image = await createImage('retained.jpg');
    final service = ImageSyncService();

    for (var save = 0; save < 2; save++) {
      final businessBox = await Hive.openBox<dynamic>('savedSheetSizes');
      await businessBox.put('record-key', {
        'sync_id': 'record-1',
        'imagePaths': [image.path],
      });
      await registerImagesAfterCommit(
        () => service.registerSelectedLocalImages(
          localImagePaths: [image.path],
          factoryId: 'factory-1',
          recordSyncId: 'record-1',
          recordType: 'customers',
        ),
      );
    }

    await service.registerSelectedLocalImages(
      localImagePaths: [image.path],
      factoryId: 'factory-1',
      recordSyncId: 'record-2',
      recordType: 'customers',
    );

    final imageBox = await Hive.openBox<dynamic>(ImageSyncService.boxName);
    expect(imageBox.values, hasLength(2));
    expect(
      imageBox.values.map(
        (value) => ImageSyncMetadata.fromMap(
          Map<Object?, Object?>.from(value as Map),
        ).recordSyncId,
      ),
      containsAll(['record-1', 'record-2']),
    );
  });
}
