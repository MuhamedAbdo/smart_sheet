import 'dart:io';
import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_image_compress/flutter_image_compress.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:image/image.dart' as img;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:smart_sheet/services/cloudinary_service.dart';
import 'package:smart_sheet/models/image_sync_metadata.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

typedef ImageSyncSignatureRequester = Future<Map<String, dynamic>> Function(
  String recordType,
  String syncId,
  String folder,
  String publicId,
);

typedef SignedWebpUploader = Future<CloudinaryUploadResult> Function(
  File webpFile,
  Map<String, dynamic> signedParameters,
);

typedef CustomerImageUrlAppender = Future<void> Function(
  String syncId,
  String secureUrl,
);

typedef CustomerImageUrlCanceller = Future<void> Function(
  String syncId,
  String publicId,
);

typedef CloudinaryImageDeleter = Future<void> Function(
  String syncId,
  String cloudinaryPublicId,
);

class ImageSyncService {
  static const String boxName = 'image_sync';
  static const int webpQuality = 80;
  static const String _cloudinaryName = 'f0yihpiy';
  static const Duration _imageLeaseDuration = Duration(minutes: 10);
  static Future<void> _registrationTail = Future<void>.value();
  static Future<void> _metadataWriteTail = Future<void>.value();
  static Future<void>? _workerRun;
  static bool _workerRequested = false;
  static Timer? _retryTimer;
  static ImageSyncService? _retryTimerService;

  ImageSyncService({
    ImageSyncSignatureRequester? signatureRequester,
    SignedWebpUploader? signedWebpUploader,
    CustomerImageUrlAppender? customerImageUrlAppender,
    CustomerImageUrlCanceller? customerImageUrlCanceller,
    CloudinaryImageDeleter? cloudinaryImageDeleter,
  })  : _signatureRequester = signatureRequester ?? _requestSignature,
        _signedWebpUploader = signedWebpUploader ??
            ((file, parameters) => CloudinaryService.uploadSignedWebp(
                  file,
                  signedParameters: parameters,
                )),
        _customerImageUrlAppender =
            customerImageUrlAppender ?? _appendCustomerImageUrl,
        _customerImageUrlCanceller =
            customerImageUrlCanceller ?? _cancelCustomerImageUrl,
        _cloudinaryImageDeleter =
            cloudinaryImageDeleter ?? _deleteCloudinaryImage;

  final ImageSyncSignatureRequester _signatureRequester;
  final SignedWebpUploader _signedWebpUploader;
  final CustomerImageUrlAppender _customerImageUrlAppender;
  final CustomerImageUrlCanceller _customerImageUrlCanceller;
  final CloudinaryImageDeleter _cloudinaryImageDeleter;

  Future<Box<dynamic>> _openBox() async {
    if (Hive.isBoxOpen(boxName)) return Hive.box<dynamic>(boxName);
    return Hive.openBox<dynamic>(boxName);
  }

  Future<ImageSyncMetadata> syncImage(String imageId) {
    if (imageId.trim().isEmpty) {
      throw ArgumentError.value(imageId, 'imageId', 'Must not be empty');
    }
    return _serialize(() async {
      final metadata = await getMetadata(imageId);
      if (metadata == null) {
        throw StateError('No registered image metadata found for $imageId');
      }
      if (metadata.status == ImageSyncMetadata.cancelledStatus) {
        await _syncPendingCancellation(imageId);
        return await getMetadata(imageId) ?? metadata;
      }
      if (metadata.status == 'complete') {
        return _syncImageSerialized(imageId);
      }

      final leaseToken = await _claimImageLease(imageId);
      if (leaseToken == null) {
        throw StateError('Image $imageId is currently leased by another sync');
      }
      try {
        return await _syncImageSerialized(
          imageId,
          leaseToken: leaseToken,
        );
      } finally {
        await _releaseImageLease(imageId, leaseToken);
        await _refreshRetryTimerSafely();
      }
    });
  }

  Future<ImageSyncMetadata> _syncImageSerialized(
    String imageId, {
    String? leaseToken,
  }) async {
    var metadata = await getMetadata(imageId);
    if (metadata == null) {
      throw StateError('No registered image metadata found for $imageId');
    }
    if (metadata.status == ImageSyncMetadata.cancelledStatus) {
      await _syncPendingCancellation(imageId);
      return await getMetadata(imageId) ?? metadata;
    }
    if (metadata.recordType != 'customers') {
      throw ArgumentError.value(
        metadata.recordType,
        'recordType',
        'Only customer images can be uploaded',
      );
    }
    if (metadata.status == 'complete') {
      if (metadata.publicId == null || metadata.secureUrl == null) {
        throw StateError('Completed image metadata is missing Cloudinary data');
      }
      return metadata;
    }

    try {
      if (metadata.secureUrl == null) {
        await _ensureLocalWebp(metadata, leaseToken: leaseToken);
        metadata = await getMetadata(imageId) ?? metadata;
        if (metadata.status == ImageSyncMetadata.cancelledStatus) {
          await _syncPendingCancellation(imageId);
          return await getMetadata(imageId) ?? metadata;
        }

        final expectedFolder =
            'assets/folders/home/smart_sheet/${metadata.factoryId}';
        // The persisted UUID reserves one Cloudinary path for this entry's retries.
        final publicId = metadata.publicId ?? const Uuid().v4();
        final folder = metadata.cloudinaryFolder ?? expectedFolder;
        if (!RegExp(
              r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
            ).hasMatch(publicId) ||
            folder != expectedFolder) {
          throw StateError('Stored Cloudinary upload identity is invalid');
        }
        if (metadata.publicId == null || metadata.cloudinaryFolder == null) {
          metadata = await _updateStoredMetadata(
              imageId,
              {
                'publicId': publicId,
                'cloudinaryFolder': folder,
              },
              leaseToken: leaseToken);
        }
        metadata = await getMetadata(imageId) ?? metadata;
        if (metadata.status == ImageSyncMetadata.cancelledStatus) {
          await _syncPendingCancellation(imageId);
          return await getMetadata(imageId) ?? metadata;
        }

        final webpPath = metadata.localWebpPath;
        if (webpPath == null || webpPath.trim().isEmpty) {
          throw StateError('A prepared WebP file is not available');
        }
        final documentsDirectory = await getApplicationDocumentsDirectory();
        final webpDirectoryPath = p.join(
          documentsDirectory.path,
          'app_images',
          'webp',
        );
        final normalizedWebpPath = p.normalize(p.absolute(webpPath));
        if (!_isWithinWebpDirectory(normalizedWebpPath, webpDirectoryPath)) {
          throw StateError('Prepared WebP path is outside managed storage');
        }
        final webpFile = File(normalizedWebpPath);
        if (!await _isValidWebpFile(webpFile)) {
          throw StateError('Prepared WebP file is missing or invalid');
        }
        final originalFile = File(metadata.localOriginalPath);
        if (!await originalFile.exists()) {
          throw FileSystemException(
            'Original image is missing',
            metadata.localOriginalPath,
          );
        }
        final resolvedWebpPath =
            p.normalize(await webpFile.resolveSymbolicLinks());
        final resolvedOriginalPath =
            p.normalize(await originalFile.resolveSymbolicLinks());
        final resolvedWebpDirectory = p.normalize(
          await Directory(webpDirectoryPath).resolveSymbolicLinks(),
        );
        if (!_isWithinWebpDirectory(
              resolvedWebpPath,
              resolvedWebpDirectory,
            ) ||
            _localPathIdentity(resolvedWebpPath) ==
                _localPathIdentity(resolvedOriginalPath)) {
          throw StateError('Prepared WebP resolves to an unsafe source path');
        }

        final signedParameters = await _signatureRequester(
          metadata.recordType,
          metadata.recordSyncId,
          folder,
          publicId,
        );
        final expiresAtValue = signedParameters['expiresAt']?.toString();
        if (expiresAtValue != null) {
          final expiresAt = DateTime.tryParse(expiresAtValue);
          if (expiresAt == null || !expiresAt.isAfter(DateTime.now().toUtc())) {
            throw StateError('Cloudinary upload signature has expired');
          }
        }
        metadata = await getMetadata(imageId) ?? metadata;
        if (metadata.status == ImageSyncMetadata.cancelledStatus) {
          await _syncPendingCancellation(imageId);
          return await getMetadata(imageId) ?? metadata;
        }
        final upload = await _signedWebpUploader(webpFile, signedParameters);
        final expectedCloudinaryPublicId = '$folder/$publicId';
        if (upload.publicId != expectedCloudinaryPublicId ||
            !_isExpectedCloudinaryUrl(
              upload.secureUrl,
              metadata.factoryId,
              publicId,
            )) {
          throw const FormatException(
            'Cloudinary returned an unexpected customer asset',
          );
        }
        metadata = await _updateStoredMetadata(
            imageId,
            {
              'secureUrl': upload.secureUrl,
              'status': 'uploaded_pending_append',
            },
            leaseToken: leaseToken);
        metadata = await getMetadata(imageId) ?? metadata;
        if (metadata.status == ImageSyncMetadata.cancelledStatus) {
          await _syncPendingCancellation(imageId);
          return await getMetadata(imageId) ?? metadata;
        }
      } else {
        if (metadata.publicId == null ||
            !_isExpectedCloudinaryUrl(
              metadata.secureUrl!,
              metadata.factoryId,
              metadata.publicId!,
            )) {
          throw StateError('Stored Cloudinary upload metadata is invalid');
        }
      }

      metadata = await getMetadata(imageId) ?? metadata;
      if (metadata.status == ImageSyncMetadata.cancelledStatus) {
        await _syncPendingCancellation(imageId);
        return await getMetadata(imageId) ?? metadata;
      }
      await _customerImageUrlAppender(
        metadata.recordSyncId,
        metadata.secureUrl!,
      );
      metadata = await getMetadata(imageId) ?? metadata;
      if (metadata.status == ImageSyncMetadata.cancelledStatus) {
        await _syncPendingCancellation(imageId);
        return await getMetadata(imageId) ?? metadata;
      }
      return await _updateStoredMetadata(
          imageId,
          {
            'status': 'complete',
            'retryCount': 0,
            'nextRetryAt': null,
            'lastError': null,
            'leaseToken': null,
            'leaseUntil': null,
          },
          leaseToken: leaseToken);
    } catch (error, stackTrace) {
      try {
        final latest = await getMetadata(imageId);
        if (latest != null &&
            latest.status == ImageSyncMetadata.cancelledStatus) {
          await _syncPendingCancellation(imageId);
          return await getMetadata(imageId) ?? latest;
        }
        if (latest != null) {
          final retryCount = latest.retryCount + 1;
          final delaySeconds = 1 << retryCount.clamp(1, 12).toInt();
          await _updateStoredMetadata(
              imageId,
              {
                'status': latest.secureUrl == null
                    ? 'retryable_error'
                    : 'uploaded_pending_append',
                'retryCount': retryCount,
                'nextRetryAt': DateTime.now()
                    .toUtc()
                    .add(Duration(seconds: delaySeconds))
                    .toIso8601String(),
                'lastError': error.toString().substring(
                      0,
                      error.toString().length > 500
                          ? 500
                          : error.toString().length,
                    ),
                'leaseToken': null,
                'leaseUntil': null,
              },
              leaseToken: leaseToken);
        }
      } catch (persistenceError) {
        Error.throwWithStackTrace(
          StateError(
            'Image sync failed and retry state could not be saved: '
            '$persistenceError',
          ),
          stackTrace,
        );
      }
      Error.throwWithStackTrace(error, stackTrace);
    }
  }

  Future<ImageSyncMetadata> _updateStoredMetadata(
    String imageId,
    Map<String, dynamic> updates, {
    String? leaseToken,
  }) async {
    return _serializeMetadataWrite(() async {
      final box = await _openBox();
      final value = box.get(imageId);
      if (value is! Map) {
        throw StateError('Registered image metadata disappeared: $imageId');
      }
      final currentMap = Map<Object?, Object?>.from(value);
      if (leaseToken != null && currentMap['leaseToken'] != leaseToken) {
        throw StateError('Image sync lease ownership changed for $imageId');
      }
      final effectiveUpdates = Map<String, dynamic>.from(updates);
      if (currentMap['status'] == ImageSyncMetadata.cancelledStatus &&
          effectiveUpdates['status'] != ImageSyncMetadata.cancelledStatus) {
        effectiveUpdates['status'] = ImageSyncMetadata.cancelledStatus;
      }
      final updatedMap = Map<String, dynamic>.from(currentMap)
        ..addAll(effectiveUpdates)
        ..['updatedAt'] = DateTime.now().toUtc().toIso8601String();
      await box.put(imageId, updatedMap);
      return ImageSyncMetadata.fromMap(updatedMap);
    });
  }

  Future<T> _serializeMetadataWrite<T>(Future<T> Function() action) async {
    final previous = _metadataWriteTail;
    final release = Completer<void>();
    _metadataWriteTail = release.future;

    await previous;
    try {
      return await action();
    } finally {
      release.complete();
    }
  }

  Future<void> syncDueImages() {
    _workerRequested = true;
    final running = _workerRun;
    if (running != null) return running;

    final run = _runWorkerLoop();
    _workerRun = run;
    return run;
  }

  Future<void> _runWorkerLoop() async {
    try {
      do {
        _workerRequested = false;
        await _syncDueImagesPass();
      } while (_workerRequested);
    } finally {
      await _refreshRetryTimerSafely();

      _workerRun = null;
      if (_workerRequested) {
        unawaited(syncDueImages().catchError(_logWorkerFailure));
      }
    }
  }

  Future<void> _syncDueImagesPass() async {
    final box = await _openBox();
    for (final key in box.keys.toList()) {
      try {
        final value = box.get(key);
        if (value is! Map) {
          debugPrint('[ImageSync] Skipping invalid metadata at key $key');
          continue;
        }

        final metadata = ImageSyncMetadata.fromMap(
          Map<Object?, Object?>.from(value),
        );
        if (key != metadata.imageId) {
          debugPrint(
            '[ImageSync] Skipping metadata whose key does not match '
            'imageId ${metadata.imageId}',
          );
          continue;
        }
        if (metadata.status == 'complete') continue;
        final now = DateTime.now().toUtc();
        if (!_isWorkerStatus(metadata.status) &&
            !_isCancellationDue(metadata, now) &&
            !_isCloudinaryDeletionDue(metadata, now)) {
          debugPrint(
            '[ImageSync] Skipping unsupported status '
            '${metadata.status} for ${metadata.imageId}',
          );
          continue;
        }

        await _syncDueImage(metadata.imageId);
      } catch (error, stackTrace) {
        debugPrint(
          '[ImageSync] Skipping invalid or failed record at key $key: '
          '$error\n$stackTrace',
        );
      }
    }
  }

  bool _isWorkerStatus(String status) =>
      status == ImageSyncMetadata.initialStatus ||
      status == 'retryable_error' ||
      status == 'uploaded_pending_append';

  bool _hasPendingCancellation(ImageSyncMetadata metadata) =>
      metadata.status == ImageSyncMetadata.cancelledStatus &&
      metadata.publicId != null &&
      !metadata.cancellationSynced;

  bool _isCancellationDue(ImageSyncMetadata metadata, DateTime now) =>
      _hasPendingCancellation(metadata) && _isRetryDue(metadata, now);

  bool _needsCloudinaryDeletion(ImageSyncMetadata metadata) =>
      metadata.status == ImageSyncMetadata.cancelledStatus &&
      metadata.publicId != null &&
      metadata.cancellationSynced &&
      !metadata.cloudinaryDeletionSynced;

  bool _isCloudinaryDeletionDue(ImageSyncMetadata metadata, DateTime now) =>
      _needsCloudinaryDeletion(metadata) &&
      (metadata.cloudinaryDeletionNextRetryAt == null ||
          !metadata.cloudinaryDeletionNextRetryAt!.isAfter(now));

  Future<void> _syncDueImage(String imageId) async {
    try {
      await _serialize(() async {
        final metadata = await getMetadata(imageId);
        if (metadata == null) return;
        if (metadata.status == ImageSyncMetadata.cancelledStatus) {
          final now = DateTime.now().toUtc();
          if (_isCancellationDue(metadata, now)) {
            await _syncPendingCancellation(imageId);
          } else if (_isCloudinaryDeletionDue(metadata, now)) {
            await _syncPendingCloudinaryDeletion(imageId);
          }
          return;
        }
        if (!_isWorkerStatus(metadata.status) ||
            !_isRetryDue(metadata, DateTime.now().toUtc())) {
          return;
        }

        final leaseToken = await _claimImageLease(
          imageId,
          dueOnly: true,
        );
        if (leaseToken == null) return;

        try {
          await _syncImageSerialized(
            imageId,
            leaseToken: leaseToken,
          );
        } catch (error, stackTrace) {
          debugPrint(
            '[ImageSync] Worker failed for $imageId: $error\n$stackTrace',
          );
        } finally {
          await _releaseImageLease(imageId, leaseToken);
        }
      });
    } catch (error, stackTrace) {
      debugPrint(
        '[ImageSync] Could not process $imageId: $error\n$stackTrace',
      );
    }
  }

  bool _isRetryDue(ImageSyncMetadata metadata, DateTime now) =>
      metadata.nextRetryAt == null || !metadata.nextRetryAt!.isAfter(now);

  Future<String?> _claimImageLease(
    String imageId, {
    bool dueOnly = false,
  }) async {
    final metadata = await getMetadata(imageId);
    if (metadata == null) return null;
    if (dueOnly &&
        (!_isWorkerStatus(metadata.status) ||
            !_isRetryDue(metadata, DateTime.now().toUtc()))) {
      return null;
    }

    final now = DateTime.now().toUtc();
    final currentLeaseIsValid =
        metadata.leaseToken?.trim().isNotEmpty == true &&
            metadata.leaseUntil != null &&
            metadata.leaseUntil!.isAfter(now);
    if (currentLeaseIsValid) return null;

    final leaseToken = const Uuid().v4();
    await _updateStoredMetadata(imageId, {
      'leaseToken': leaseToken,
      'leaseUntil': now.add(_imageLeaseDuration).toIso8601String(),
    });

    final claimedMetadata = await getMetadata(imageId);
    if (claimedMetadata?.leaseToken != leaseToken) return null;
    return leaseToken;
  }

  Future<void> _releaseImageLease(String imageId, String leaseToken) async {
    final metadata = await getMetadata(imageId);
    if (metadata?.leaseToken != leaseToken) return;

    await _updateStoredMetadata(
      imageId,
      {'leaseToken': null, 'leaseUntil': null},
      leaseToken: leaseToken,
    );
  }

  Future<void> _refreshRetryTimer() async {
    final box = await _openBox();
    final now = DateTime.now().toUtc();
    DateTime? nextWake;

    for (final key in box.keys) {
      try {
        final value = box.get(key);
        if (value is! Map) continue;
        final metadata = ImageSyncMetadata.fromMap(
          Map<Object?, Object?>.from(value),
        );
        if (!_isWorkerStatus(metadata.status) &&
            !_hasPendingCancellation(metadata) &&
            !_needsCloudinaryDeletion(metadata)) {
          continue;
        }

        DateTime? candidate;
        if (_isWorkerStatus(metadata.status) ||
            _hasPendingCancellation(metadata)) {
          candidate = metadata.nextRetryAt ?? now;
        }
        if (_needsCloudinaryDeletion(metadata)) {
          final cloudinaryWake = metadata.cloudinaryDeletionNextRetryAt ?? now;
          candidate = candidate == null
              ? cloudinaryWake
              : (cloudinaryWake.isBefore(candidate)
                  ? cloudinaryWake
                  : candidate);
        }
        if (candidate == null) continue;

        var wakeAt = candidate;
        final leaseIsValid = metadata.leaseToken?.trim().isNotEmpty == true &&
            metadata.leaseUntil != null &&
            metadata.leaseUntil!.isAfter(now);
        if (leaseIsValid && metadata.leaseUntil!.isAfter(wakeAt)) {
          wakeAt = metadata.leaseUntil!;
        }
        if (wakeAt.isAfter(now) &&
            (nextWake == null || wakeAt.isBefore(nextWake))) {
          nextWake = wakeAt;
        }
      } catch (error) {
        debugPrint('[ImageSync] Ignoring invalid metadata at key $key: $error');
      }
    }

    _retryTimer?.cancel();
    _retryTimer = null;
    _retryTimerService = nextWake == null ? null : this;
    if (nextWake == null) return;

    final delay = nextWake.difference(DateTime.now().toUtc());
    _retryTimer = Timer(
      delay.isNegative ? Duration.zero : delay,
      () {
        final service = _retryTimerService;
        _retryTimer = null;
        _retryTimerService = null;
        if (service != null) {
          unawaited(service.syncDueImages().catchError(_logWorkerFailure));
        }
      },
    );
  }

  static void _logWorkerFailure(Object error, StackTrace stackTrace) {
    debugPrint('[ImageSync] Worker run failed: $error\n$stackTrace');
  }

  Future<void> _refreshRetryTimerSafely() async {
    try {
      await _refreshRetryTimer();
    } catch (error, stackTrace) {
      debugPrint(
        '[ImageSync] Failed to refresh the retry timer: $error\n$stackTrace',
      );
    }
  }

  @visibleForTesting
  static void cancelScheduledRetry() {
    _retryTimer?.cancel();
    _retryTimer = null;
    _retryTimerService = null;
  }

  bool _isExpectedCloudinaryUrl(
    String value,
    String factoryId,
    String publicId,
  ) {
    final uri = Uri.tryParse(value);
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host != 'res.cloudinary.com' ||
        uri.hasQuery ||
        uri.hasFragment) {
      return false;
    }
    final segments = uri.pathSegments;
    if (segments.length < 9 ||
        segments[0] != _cloudinaryName ||
        segments[1] != 'image' ||
        segments[2] != 'upload') {
      return false;
    }

    var folderIndex = 3;
    if (RegExp(r'^v[0-9]+$').hasMatch(segments[folderIndex])) {
      folderIndex++;
    }
    if (segments.length != folderIndex + 6 ||
        segments[folderIndex] != 'assets' ||
        segments[folderIndex + 1] != 'folders' ||
        segments[folderIndex + 2] != 'home' ||
        segments[folderIndex + 3] != 'smart_sheet' ||
        segments[folderIndex + 4] != factoryId) {
      return false;
    }
    return segments.last == '$publicId.webp' &&
        RegExp(
          r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.webp$',
        ).hasMatch(segments.last);
  }

  String? _publicIdFromCloudinaryUrl(String value, String factoryId) {
    final newFormat = _publicIdFromNewCloudinaryUrl(value, factoryId);
    if (newFormat != null) return newFormat;
    return _publicIdFromOldCloudinaryUrl(value, factoryId);
  }

  String? _publicIdFromNewCloudinaryUrl(String value, String factoryId) {
    final uri = Uri.tryParse(value);
    if (uri == null) return null;
    final segments = uri.pathSegments;
    if (segments.isEmpty || !segments.last.endsWith('.webp')) return null;
    final publicId = segments.last.substring(0, segments.last.length - 5);
    return _isExpectedCloudinaryUrl(value, factoryId, publicId)
        ? publicId
        : null;
  }

  /// يستخرج public_id من روابط التنسيق القديم:
  /// https://res.cloudinary.com/f0yihpiy/image/upload/(vN/)?smart_sheet/<factoryId>/<rest>
  String? _publicIdFromOldCloudinaryUrl(String value, String factoryId) {
    final uri = Uri.tryParse(value);
    if (uri == null) return null;
    final segments = uri.pathSegments;
    if (segments.length < 6) return null;
    if (segments[0] != _cloudinaryName ||
        segments[1] != 'image' ||
        segments[2] != 'upload') {
      return null;
    }
    var idx = 3;
    if (RegExp(r'^v[0-9]+$').hasMatch(segments[idx])) idx++;
    if (segments[idx] != 'smart_sheet') return null;
    idx++;
    if (idx >= segments.length || segments[idx] != factoryId) return null;
    idx++;
    if (idx >= segments.length) return null;
    final restParts = segments.sublist(idx);
    final last = restParts.last;
    if (!last.toLowerCase().endsWith('.webp')) return null;
    final publicIdWithoutExt = last.substring(0, last.length - 5);
    final prefix = restParts.length > 1
        ? '${restParts.sublist(0, restParts.length - 1).join('/')}/'
        : '';
    return 'smart_sheet/$factoryId/$prefix$publicIdWithoutExt';
  }

  static Future<Map<String, dynamic>> _requestSignature(
    String recordType,
    String syncId,
    String folder,
    String publicId,
  ) async {
    final response = await Supabase.instance.client.functions.invoke(
      'image-sync-signature',
      body: {
        'recordType': recordType,
        'syncId': syncId,
        'folder': folder,
        'publicId': publicId,
      },
    );
    if (response.data is! Map) {
      throw const FormatException('Invalid image upload signature response');
    }
    return Map<String, dynamic>.from(response.data as Map);
  }

  static Future<void> _appendCustomerImageUrl(
    String syncId,
    String secureUrl,
  ) async {
    await Supabase.instance.client.rpc(
      'append_customer_image_url',
      params: {'p_sync_id': syncId, 'p_image_url': secureUrl},
    );
  }

  static Future<void> _cancelCustomerImageUrl(
    String syncId,
    String publicId,
  ) async {
    debugPrint(
      '[ImageSync][RPC-INVOKE] cancel_customer_image_url request: '
      'syncId=$syncId, publicId=$publicId',
    );
    await Supabase.instance.client.rpc(
      'cancel_customer_image_url',
      params: {'p_sync_id': syncId, 'p_public_id': publicId},
    );
    debugPrint(
      '[ImageSync][RPC-RESPONSE] cancel_customer_image_url completed: '
      'syncId=$syncId, publicId=$publicId',
    );
  }

  static Future<void> _deleteCloudinaryImage(
    String syncId,
    String cloudinaryPublicId,
  ) async {
    debugPrint(
      '[ImageSync][EDGE-FUNCTION-INVOKE] cloudinary-delete-image request: '
      'syncId=$syncId, publicId=$cloudinaryPublicId',
    );
    final response = await Supabase.instance.client.functions.invoke(
      'cloudinary-delete-image',
      body: {'syncId': syncId, 'publicId': cloudinaryPublicId},
    );
    final status = response.status;
    debugPrint(
      '[ImageSync][EDGE-FUNCTION-RESPONSE] cloudinary-delete-image: '
      'syncId=$syncId, publicId=$cloudinaryPublicId, status=$status, '
      'data=$response.data',
    );
    if (status < 200 || status >= 300) {
      throw StateError(
        'Cloudinary image deletion failed with status $status',
      );
    }
  }

  Future<void> cancelImage({
    required String factoryId,
    required String recordSyncId,
    required String imageReference,
  }) async {
    final normalizedFactoryId = factoryId.trim();
    final normalizedSyncId = recordSyncId.trim();
    final normalizedReference = imageReference.trim();
    debugPrint(
      '[ImageSync][CANCEL] cancelImage start: factoryId=$normalizedFactoryId, '
      'recordSyncId=$normalizedSyncId, imageReference=$normalizedReference',
    );
    if (normalizedFactoryId.isEmpty ||
        normalizedSyncId.isEmpty ||
        normalizedReference.isEmpty) {
      throw ArgumentError('Image cancellation identity must not be empty');
    }

    final publicId = _publicIdFromCloudinaryUrl(
      normalizedReference,
      normalizedFactoryId,
    );
    debugPrint(
      '[ImageSync][CANCEL] extracted publicId=$publicId from reference=$normalizedReference',
    );
    final referencePathIdentity = _localPathIdentity(normalizedReference);
    final box = await _openBox();
    final matches = <ImageSyncMetadata>[];
    for (final value in box.values) {
      if (value is! Map) continue;
      try {
        final metadata = ImageSyncMetadata.fromMap(
          Map<Object?, Object?>.from(value),
        );
        if (metadata.factoryId != normalizedFactoryId ||
            metadata.recordSyncId != normalizedSyncId) {
          continue;
        }
        final matchesLocalPath = _localPathIdentity(
              metadata.localOriginalPath,
            ) ==
            referencePathIdentity;
        final matchesCloudAsset = publicId != null &&
            (metadata.publicId == publicId ||
                metadata.secureUrl == normalizedReference);
        if (matchesLocalPath || matchesCloudAsset) {
          matches.add(metadata);
        }
      } on FormatException catch (error) {
        debugPrint('[ImageSync] Skipping invalid stored metadata: $error');
      }
    }
    debugPrint(
      '[ImageSync][CANCEL] found ${matches.length} matching metadata records '
      'for factoryId=$normalizedFactoryId, recordSyncId=$normalizedSyncId',
    );

    if (matches.isEmpty && publicId != null) {
      debugPrint(
        '[ImageSync][CANCEL] no matches found; creating new cancelled record '
        'with publicId=$publicId',
      );
      final cancelled = await _serializeMetadataWrite(() async {
        for (final value in box.values) {
          if (value is! Map) continue;
          final stored = ImageSyncMetadata.fromMap(
            Map<Object?, Object?>.from(value),
          );
          if (stored.factoryId == normalizedFactoryId &&
              stored.recordSyncId == normalizedSyncId &&
              stored.publicId == publicId) {
            return stored;
          }
        }

        final now = DateTime.now().toUtc();
        final metadata = ImageSyncMetadata(
          imageId: const Uuid().v4(),
          factoryId: normalizedFactoryId,
          recordSyncId: normalizedSyncId,
          recordType: 'customers',
          localOriginalPath: normalizedReference,
          publicId: publicId,
          cloudinaryFolder:
              'assets/folders/home/smart_sheet/$normalizedFactoryId',
          secureUrl: normalizedReference,
          status: ImageSyncMetadata.cancelledStatus,
          createdAt: now,
          updatedAt: now,
        );
        await box.put(metadata.imageId, metadata.toMap());
        return metadata;
      });
      matches.add(cancelled);
    }

    try {
      for (final metadata in matches) {
        debugPrint(
          '[ImageSync][CANCEL] processing metadata imageId=${metadata.imageId}, '
          'status=${metadata.status}, publicId=${metadata.publicId}, '
          'cancellationSynced=${metadata.cancellationSynced}, '
          'cloudinaryDeletionSynced=${metadata.cloudinaryDeletionSynced}',
        );
        await _updateStoredMetadata(
          metadata.imageId,
          {
            'status': ImageSyncMetadata.cancelledStatus,
            'cancellationSynced':
                metadata.cancellationSynced || metadata.publicId == null,
            'nextRetryAt': null,
            'lastError': null,
          },
        );
        await _syncPendingCancellation(metadata.imageId);
        debugPrint(
          '[ImageSync][CANCEL] _syncPendingCancellation completed for '
          'imageId=${metadata.imageId}',
        );
      }
    } finally {
      await _refreshRetryTimerSafely();
      debugPrint(
        '[ImageSync][CANCEL] cancelImage finished: factoryId=$normalizedFactoryId, '
        'recordSyncId=$normalizedSyncId',
      );
    }
  }

  Future<ImageSyncMetadata> _syncPendingCancellation(String imageId) async {
    final metadata = await getMetadata(imageId);
    if (metadata == null) {
      throw StateError('No registered image metadata found for $imageId');
    }
    debugPrint(
      '[ImageSync][CANCELLATION] _syncPendingCancellation start: imageId=$imageId, '
      'status=${metadata.status}, publicId=${metadata.publicId}, '
      'secureUrl=${metadata.secureUrl}, cancellationSynced=${metadata.cancellationSynced}, '
      'cloudinaryDeletionSynced=${metadata.cloudinaryDeletionSynced}',
    );
    if (metadata.status != ImageSyncMetadata.cancelledStatus) {
      debugPrint(
        '[ImageSync][CANCELLATION] status is not cancelled; returning early.',
      );
      return metadata;
    }

    final effectivePublicId = metadata.publicId ??
        (metadata.secureUrl != null
            ? _publicIdFromCloudinaryUrl(
                metadata.secureUrl!, metadata.factoryId)
            : null);
    debugPrint(
      '[ImageSync][CANCELLATION] effectivePublicId=$effectivePublicId for imageId=$imageId',
    );
    if (effectivePublicId == null) {
      debugPrint(
        '[ImageSync][CANCELLATION] no effectivePublicId; cannot cancel, '
        'returning early for imageId=$imageId.',
      );
      return metadata;
    }

    if (!metadata.cancellationSynced) {
      try {
        final folder = metadata.cloudinaryFolder ??
            'assets/folders/home/smart_sheet/${metadata.factoryId}';
        debugPrint(
          '[ImageSync][RPC] calling cancel_customer_image_url: '
          'recordSyncId=${metadata.recordSyncId}, publicId=$effectivePublicId',
        );
        await _customerImageUrlCanceller(
          metadata.recordSyncId,
          '$folder/$effectivePublicId',
        );
        debugPrint(
          '[ImageSync][RPC] cancel_customer_image_url SUCCEEDED: '
          'recordSyncId=${metadata.recordSyncId}, publicId=$effectivePublicId',
        );
        await _updateStoredMetadata(imageId, {
          'status': ImageSyncMetadata.cancelledStatus,
          'cancellationSynced': true,
          'retryCount': 0,
          'nextRetryAt': null,
          'lastError': null,
        });
      } catch (error) {
        debugPrint(
          '[ImageSync][RPC] cancel_customer_image_url FAILED: '
          'recordSyncId=${metadata.recordSyncId}, publicId=$effectivePublicId, '
          'error=$error',
        );
        final latest = await getMetadata(imageId);
        if (latest == null) rethrow;
        if (latest.cancellationSynced) {
          // Supabase cancellation already succeeded; fall through to the
          // independent Cloudinary deletion attempt below.
        } else {
          final retryCount = latest.retryCount + 1;
          final delaySeconds = 1 << retryCount.clamp(1, 12).toInt();
          await _updateStoredMetadata(imageId, {
            'status': ImageSyncMetadata.cancelledStatus,
            'retryCount': retryCount,
            'nextRetryAt': DateTime.now()
                .toUtc()
                .add(Duration(seconds: delaySeconds))
                .toIso8601String(),
            'lastError': error.toString().substring(
                  0,
                  error.toString().length > 500 ? 500 : error.toString().length,
                ),
          });
          rethrow;
        }
      }
    } else {
      debugPrint(
        '[ImageSync][CANCELLATION] cancellationSynced already true; skipping '
        'RPC for imageId=$imageId.',
      );
    }

    // Cloudinary asset deletion is attempted only after the Supabase
    // cancellation has succeeded, and it never reverses that success.
    await _syncPendingCloudinaryDeletion(imageId);
    return await getMetadata(imageId) ?? metadata;
  }

  /// Deletes the underlying Cloudinary asset for a cancelled image.
  ///
  /// This state is tracked independently from the Supabase cancellation so a
  /// Cloudinary failure stays retryable without re-running a successful
  /// cancellation. Failures are recorded and swallowed here; they never
  /// propagate to the caller.
  Future<void> _syncPendingCloudinaryDeletion(String imageId) async {
    final metadata = await getMetadata(imageId);
    if (metadata == null) {
      debugPrint(
        '[ImageSync][CLOUDINARY-DELETE] metadata not found for imageId=$imageId',
      );
      return;
    }
    debugPrint(
      '[ImageSync][CLOUDINARY-DELETE] start: imageId=$imageId, '
      'status=${metadata.status}, publicId=${metadata.publicId}, '
      'secureUrl=${metadata.secureUrl}, cancellationSynced=${metadata.cancellationSynced}, '
      'cloudinaryDeletionSynced=${metadata.cloudinaryDeletionSynced}',
    );
    if (metadata.status != ImageSyncMetadata.cancelledStatus ||
        !metadata.cancellationSynced ||
        metadata.cloudinaryDeletionSynced) {
      debugPrint(
        '[ImageSync][CLOUDINARY-DELETE] skipping: status=${metadata.status}, '
        'cancellationSynced=${metadata.cancellationSynced}, '
        'cloudinaryDeletionSynced=${metadata.cloudinaryDeletionSynced}',
      );
      return;
    }

    final effectivePublicId = metadata.publicId ??
        (metadata.secureUrl != null
            ? _publicIdFromCloudinaryUrl(
                metadata.secureUrl!, metadata.factoryId)
            : null);
    debugPrint(
      '[ImageSync][CLOUDINARY-DELETE] effectivePublicId=$effectivePublicId for imageId=$imageId',
    );
    if (effectivePublicId == null) {
      debugPrint(
        '[ImageSync][CLOUDINARY-DELETE] no effectivePublicId; cannot delete, '
        'returning early for imageId=$imageId.',
      );
      return;
    }

    final folder = metadata.cloudinaryFolder ??
        'assets/folders/home/smart_sheet/${metadata.factoryId}';
    final cloudinaryPublicId = '$folder/$effectivePublicId';
    debugPrint(
      '[ImageSync][EDGE-FUNCTION] calling cloudinary-delete-image: '
      'recordSyncId=${metadata.recordSyncId}, publicId=$cloudinaryPublicId',
    );
    try {
      await _cloudinaryImageDeleter(metadata.recordSyncId, cloudinaryPublicId);
      debugPrint(
        '[ImageSync][EDGE-FUNCTION] cloudinary-delete-image SUCCEEDED: '
        'recordSyncId=${metadata.recordSyncId}, publicId=$cloudinaryPublicId',
      );
      await _updateStoredMetadata(imageId, {
        'cloudinaryDeletionSynced': true,
        'cloudinaryDeletionRetryCount': 0,
        'cloudinaryDeletionNextRetryAt': null,
        'cloudinaryDeletionLastError': null,
      });
    } catch (error) {
      debugPrint(
        '[ImageSync][EDGE-FUNCTION] cloudinary-delete-image FAILED: '
        'recordSyncId=${metadata.recordSyncId}, publicId=$cloudinaryPublicId, '
        'error=$error',
      );
      final latest = await getMetadata(imageId);
      if (latest == null || latest.cloudinaryDeletionSynced) return;
      final retryCount = latest.cloudinaryDeletionRetryCount + 1;
      final delaySeconds = 1 << retryCount.clamp(1, 12).toInt();
      await _updateStoredMetadata(imageId, {
        'cloudinaryDeletionRetryCount': retryCount,
        'cloudinaryDeletionNextRetryAt': DateTime.now()
            .toUtc()
            .add(Duration(seconds: delaySeconds))
            .toIso8601String(),
        'cloudinaryDeletionLastError': error.toString().substring(
              0,
              error.toString().length > 500 ? 500 : error.toString().length,
            ),
      });
    }
  }

  Future<bool> register(ImageSyncMetadata metadata) async {
    return _serialize(() => _registerSerialized(metadata));
  }

  Future<T> _serialize<T>(Future<T> Function() action) async {
    final previous = _registrationTail;
    final release = Completer<void>();
    _registrationTail = release.future;

    await previous;
    try {
      return await action();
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
        await _serialize(() async {
          final registered = await _registerSerialized(metadata);
          final imageMetadata = registered
              ? metadata
              : await _findRegisteredAssociation(metadata);
          if (imageMetadata != null) {
            await _ensureLocalWebp(imageMetadata);
          }
        });
      } catch (error, stackTrace) {
        debugPrint(
          '[ImageSync] Isolated registration failure for $localPath: '
          '$error\n$stackTrace',
        );
      }
    }
  }

  Future<ImageSyncMetadata?> _findRegisteredAssociation(
    ImageSyncMetadata metadata,
  ) async {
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
          return registered;
        }
      } on FormatException catch (error) {
        debugPrint('[ImageSync] Skipping invalid stored metadata: $error');
      }
    }
    return null;
  }

  Future<void> _ensureLocalWebp(
    ImageSyncMetadata metadata, {
    String? leaseToken,
  }) async {
    if (!Platform.isAndroid && !Platform.isWindows) {
      debugPrint(
        '[ImageSync] WebP conversion is supported only on Android and '
        'Windows; skipped ${metadata.localOriginalPath}',
      );
      return;
    }

    File? stagingFile;
    try {
      final documentsDirectory = await getApplicationDocumentsDirectory();
      final webpDirectoryPath = p.normalize(
        p.absolute(
          p.join(documentsDirectory.path, 'app_images', 'webp'),
        ),
      );
      final webpDirectory = Directory(webpDirectoryPath);
      final finalFile = File(
        p.join(webpDirectoryPath, '${metadata.imageId}.webp'),
      );
      final normalizedFinalPath = p.normalize(p.absolute(finalFile.path));
      if (!_isWithinWebpDirectory(
            normalizedFinalPath,
            webpDirectoryPath,
          ) ||
          _localPathIdentity(normalizedFinalPath) ==
              _localPathIdentity(metadata.localOriginalPath)) {
        throw ArgumentError('Unsafe WebP destination for ${metadata.imageId}');
      }

      if (!_isManagedImagePath(
        metadata.localOriginalPath,
        documentsDirectory.path,
      )) {
        debugPrint(
          '[ImageSync] WebP source is outside managed image directories; '
          'skipped ${metadata.localOriginalPath}',
        );
        return;
      }

      final originalFile = File(metadata.localOriginalPath);
      if (!await originalFile.exists()) {
        debugPrint(
          '[ImageSync] WebP source is missing: ${metadata.localOriginalPath}',
        );
        return;
      }

      final originalResolvedPath =
          _localPathIdentity(await originalFile.resolveSymbolicLinks());
      final normalizedFinalIdentity = _localPathIdentity(normalizedFinalPath);
      final resolvedFinalIdentity = await finalFile.exists()
          ? _localPathIdentity(await finalFile.resolveSymbolicLinks())
          : normalizedFinalIdentity;
      if (originalResolvedPath == normalizedFinalIdentity ||
          originalResolvedPath == resolvedFinalIdentity) {
        debugPrint(
          '[ImageSync] WebP source resolves to its output file; '
          'skipped ${metadata.localOriginalPath}',
        );
        return;
      }

      final existingPath = metadata.localWebpPath;
      if (existingPath != null && existingPath.trim().isNotEmpty) {
        final normalizedExistingPath = p.normalize(p.absolute(existingPath));
        if (_isWithinWebpDirectory(
              normalizedExistingPath,
              webpDirectoryPath,
            ) &&
            _localPathIdentity(normalizedExistingPath) !=
                _localPathIdentity(metadata.localOriginalPath)) {
          final existingFile = File(normalizedExistingPath);
          if (await existingFile.exists()) {
            if (_localPathIdentity(
                  await existingFile.resolveSymbolicLinks(),
                ) ==
                originalResolvedPath) {
              debugPrint(
                '[ImageSync] WebP source resolves to its cached output; '
                'skipped ${metadata.localOriginalPath}',
              );
              return;
            }
            if (await _isValidWebpFile(existingFile)) return;
          }
        }
        if (!_isWithinWebpDirectory(
          normalizedExistingPath,
          webpDirectoryPath,
        )) {
          debugPrint(
            '[ImageSync] Rejected WebP path outside managed directory: '
            '$existingPath',
          );
        }
      }

      if (await _isValidWebpFile(finalFile)) {
        await _persistLocalWebpPath(
          metadata.imageId,
          finalFile.path,
          leaseToken: leaseToken,
        );
        return;
      }

      // على المنصات المدعومة نستخدم الضغط الأصلي (Native) لتفادي تحميل
      // الصورة الخام كاملة في ذاكرة Dart أثناء الحفظ (خطر OOM).
      if (Platform.isAndroid) {
        File? nativeStagingFile;
        try {
          await webpDirectory.create(recursive: true);
          nativeStagingFile = File(
            p.join(
              webpDirectory.path,
              '.${metadata.imageId}.${const Uuid().v4()}.tmp.webp',
            ),
          );
          final compressed = await FlutterImageCompress.compressAndGetFile(
            originalFile.absolute.path,
            nativeStagingFile.path,
            format: CompressFormat.webp,
            minWidth: 1600,
            minHeight: 1600,
            quality: ImageSyncService.webpQuality,
          );
          final compressedFile =
              compressed == null ? null : File(compressed.path);
          if (compressedFile != null) nativeStagingFile = compressedFile;
          if (compressedFile != null &&
              await compressedFile.exists() &&
              await _isValidWebpFile(compressedFile)) {
            if (await finalFile.exists()) {
              await finalFile.delete();
            }
            final completedFile = await compressedFile.rename(finalFile.path);
            await _persistLocalWebpPath(
              metadata.imageId,
              completedFile.path,
              leaseToken: leaseToken,
            );
            return;
          }
        } catch (error, stackTrace) {
          debugPrint(
            '[ImageSync] Native WebP conversion failed for ${metadata.imageId}; '
            'falling back to Dart encoder: $error\n$stackTrace',
          );
        } finally {
          if (nativeStagingFile != null && await nativeStagingFile.exists()) {
            try {
              await nativeStagingFile.delete();
            } catch (_) {}
          }
        }
      }

      final originalBytes = await originalFile.readAsBytes();
      final webpBytes = await compute<Uint8List, Uint8List>(
        _encodeWebp,
        originalBytes,
        debugLabel: 'encode local WebP',
      );
      await webpDirectory.create(recursive: true);

      stagingFile = File(
        p.join(
          webpDirectory.path,
          '.${p.basename(finalFile.path)}.${const Uuid().v4()}.tmp',
        ),
      );
      await stagingFile.writeAsBytes(webpBytes, flush: true);

      if (!await _isValidWebpFile(stagingFile)) {
        throw const FormatException('Generated WebP failed validation');
      }

      if (await finalFile.exists()) {
        if (await _isValidWebpFile(finalFile)) {
          await stagingFile.delete();
          stagingFile = null;
          await _persistLocalWebpPath(
            metadata.imageId,
            finalFile.path,
            leaseToken: leaseToken,
          );
          return;
        }
        await finalFile.delete();
      }

      final completedFile = await stagingFile.rename(finalFile.path);
      stagingFile = null;
      await _persistLocalWebpPath(
        metadata.imageId,
        completedFile.path,
        leaseToken: leaseToken,
      );
    } catch (error, stackTrace) {
      debugPrint(
        '[ImageSync] WebP conversion failed for ${metadata.imageId} '
        '(${metadata.localOriginalPath}): $error\n$stackTrace',
      );
    } finally {
      if (stagingFile != null && await stagingFile.exists()) {
        await stagingFile.delete();
      }
    }
  }

  bool _isWithinWebpDirectory(String filePath, String directoryPath) {
    final normalizedFilePath = p.normalize(p.absolute(filePath));
    final normalizedDirectoryPath = p.normalize(p.absolute(directoryPath));
    if (Platform.isWindows) {
      return p.isWithin(
        normalizedDirectoryPath.toLowerCase(),
        normalizedFilePath.toLowerCase(),
      );
    }
    return p.isWithin(normalizedDirectoryPath, normalizedFilePath);
  }

  Future<bool> _isValidWebpFile(File file) async {
    if (!await file.exists() || await file.length() == 0) return false;
    final bytes = await file.readAsBytes();
    if (bytes.length < 12 ||
        bytes[0] != 0x52 ||
        bytes[1] != 0x49 ||
        bytes[2] != 0x46 ||
        bytes[3] != 0x46 ||
        bytes[8] != 0x57 ||
        bytes[9] != 0x45 ||
        bytes[10] != 0x42 ||
        bytes[11] != 0x50) {
      return false;
    }
    return compute<Uint8List, bool>(
      _isDecodableWebp,
      bytes,
      debugLabel: 'validate local WebP',
    );
  }

  Future<void> _persistLocalWebpPath(
    String imageId,
    String path, {
    String? leaseToken,
  }) async {
    await _updateStoredMetadata(
      imageId,
      {'localWebpPath': path},
      leaseToken: leaseToken,
    );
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
            if (registered.status == ImageSyncMetadata.cancelledStatus) {
              return false;
            }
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

Uint8List _encodeWebp(Uint8List originalBytes) {
  var decoded = img.decodeImage(originalBytes);
  if (decoded == null) {
    throw const FormatException('Original image could not be decoded');
  }
  const int maxDimension = 1600;
  if (decoded.width > maxDimension || decoded.height > maxDimension) {
    final bool isLandscape = decoded.width >= decoded.height;
    decoded = img.copyResize(
      decoded,
      width: isLandscape ? maxDimension : null,
      height: isLandscape ? null : maxDimension,
      interpolation: img.Interpolation.average,
    );
  }
  return img.encodeWebP(
    decoded,
    quality: ImageSyncService.webpQuality,
    lossless: false,
  );
}

bool _isDecodableWebp(Uint8List bytes) {
  return img.decodeImage(bytes) != null;
}
