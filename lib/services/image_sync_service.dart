import 'dart:io';
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:smart_sheet/models/image_sync_metadata.dart';

class ImageSyncService {
  static const String boxName = 'image_sync';
  static Future<void> _registrationTail = Future<void>.value();

  Future<Box<dynamic>> _openBox() async {
    if (Hive.isBoxOpen(boxName)) return Hive.box<dynamic>(boxName);
    return Hive.openBox<dynamic>(boxName);
  }

  Future<bool> register(ImageSyncMetadata metadata) async {
    final previous = _registrationTail;
    final release = Completer<void>();
    _registrationTail = release.future;

    await previous;
    try {
      return await _registerSerialized(metadata);
    } finally {
      release.complete();
    }
  }

  Future<void> registerSelectedLocalImages({
    required Iterable<String> localImagePaths,
    required String factoryId,
    required String recordSyncId,
    required String recordType,
  }) async {
    Directory? applicationDocumentsDirectory;

    for (final localPath in localImagePaths) {
      try {
        final scheme = Uri.tryParse(localPath)?.scheme.toLowerCase();
        if (scheme == 'http' || scheme == 'https') continue;

        final normalizedPath = p.normalize(p.absolute(localPath));
        final file = File(normalizedPath);
        if (!await file.exists()) {
          debugPrint(
            '[ImageSync] Selected local file no longer exists; skipped: '
            '$localPath',
          );
          continue;
        }

        applicationDocumentsDirectory ??=
            await getApplicationDocumentsDirectory();
        if (!_isManagedImagePath(
          normalizedPath,
          applicationDocumentsDirectory.path,
        )) {
          debugPrint(
            '[ImageSync] Selected local file is outside managed image '
            'directories; skipped: $localPath',
          );
          continue;
        }

        final extension = p.extension(normalizedPath);
        final metadata = ImageSyncMetadata.create(
          factoryId: factoryId,
          recordSyncId: recordSyncId,
          recordType: recordType,
          localOriginalPath: normalizedPath,
          format:
              extension.isEmpty ? null : extension.substring(1).toLowerCase(),
          bytes: await file.length(),
        );
        await register(metadata);
      } catch (error, stackTrace) {
        debugPrint(
          '[ImageSync] Isolated registration failure for $localPath: '
          '$error\n$stackTrace',
        );
      }
    }
  }

  bool _isManagedImagePath(String filePath, String documentsPath) {
    var normalizedFilePath = p.normalize(p.absolute(filePath));
    final managedDirectories = ['app_images', 'images'].map(
      (directoryName) =>
          p.normalize(p.absolute(p.join(documentsPath, directoryName))),
    );

    if (Platform.isWindows) {
      normalizedFilePath = normalizedFilePath.toLowerCase();
      return managedDirectories.any(
        (directory) => p.isWithin(directory.toLowerCase(), normalizedFilePath),
      );
    }

    return managedDirectories.any(
      (directory) => p.isWithin(directory, normalizedFilePath),
    );
  }

  Future<bool> _registerSerialized(ImageSyncMetadata metadata) async {
    try {
      metadata.validate();
      if (metadata.recordType != 'customers') {
        throw ArgumentError.value(
          metadata.recordType,
          'recordType',
          'Stage 1 only supports customers',
        );
      }
      if (metadata.localOriginalPath.trim().isEmpty) {
        throw ArgumentError.value(
          metadata.localOriginalPath,
          'localOriginalPath',
          'Must not be empty',
        );
      }

      final file = File(metadata.localOriginalPath);
      if (!await file.exists()) {
        throw FileSystemException(
          'Local image does not exist',
          metadata.localOriginalPath,
        );
      }

      final box = await _openBox();
      final localPathIdentity = _localPathIdentity(metadata.localOriginalPath);
      for (final value in box.values) {
        if (value is! Map) continue;
        try {
          final registered = ImageSyncMetadata.fromMap(
            Map<Object?, Object?>.from(value),
          );
          if (registered.factoryId == metadata.factoryId &&
              registered.recordType == metadata.recordType &&
              registered.recordSyncId == metadata.recordSyncId &&
              _localPathIdentity(registered.localOriginalPath) ==
                  localPathIdentity) {
            debugPrint(
              '[ImageSync] Duplicate association skipped for '
              '${metadata.recordType}/${metadata.recordSyncId}: '
              '${metadata.localOriginalPath}',
            );
            return false;
          }
        } on FormatException catch (error) {
          debugPrint('[ImageSync] Skipping invalid stored metadata: $error');
        }
      }

      if (box.containsKey(metadata.imageId)) {
        debugPrint(
          '⚠️ [ImageSync] Duplicate imageId skipped: ${metadata.imageId}',
        );
        return false;
      }

      await box.put(metadata.imageId, metadata.toMap());
      debugPrint(
        '✅ [ImageSync] Registered local image ${metadata.imageId} '
        'for ${metadata.recordType}/${metadata.recordSyncId}',
      );
      return true;
    } catch (e, stackTrace) {
      debugPrint(
        '❌ [ImageSync] Registration failed '
        'for ${metadata.imageId}: $e\n$stackTrace',
      );
      rethrow;
    }
  }

  String _localPathIdentity(String path) {
    final normalized = p.normalize(p.absolute(path));
    return Platform.isWindows ? normalized.toLowerCase() : normalized;
  }

  Future<ImageSyncMetadata?> getMetadata(String imageId) async {
    if (imageId.trim().isEmpty) return null;
    final box = await _openBox();
    final value = box.get(imageId);
    if (value is Map) {
      try {
        return ImageSyncMetadata.fromMap(
          Map<Object?, Object?>.from(value),
        );
      } catch (e) {
        debugPrint(
          '⚠️ [ImageSync] Invalid stored metadata for $imageId: $e',
        );
        return null;
      }
    }
    return null;
  }
}
