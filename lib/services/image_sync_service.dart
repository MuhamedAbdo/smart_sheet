import 'dart:io';
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';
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
