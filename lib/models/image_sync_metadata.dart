import 'package:uuid/uuid.dart';

class ImageSyncMetadata {
  static const int currentSchemaVersion = 3;
  static const String initialStatus = 'local_registered';
  static const String cancelledStatus = 'cancelled';

  final int schemaVersion;
  final String imageId;
  final String factoryId;
  final String recordSyncId;
  final String recordType;
  final String localOriginalPath;
  final String? localWebpPath;
  final String? cloudinaryFolder;
  final String? publicId;
  final String? secureUrl;
  final String? format;
  final int? bytes;
  final int? width;
  final int? height;
  final String status;
  final bool cancellationSynced;
  final int retryCount;
  final DateTime? nextRetryAt;
  final String? lastError;
  // Independent Cloudinary asset deletion state. These never reuse the
  // cancellation retry fields above and default to safe values so existing
  // Hive records remain readable.
  final bool cloudinaryDeletionSynced;
  final int cloudinaryDeletionRetryCount;
  final DateTime? cloudinaryDeletionNextRetryAt;
  final String? cloudinaryDeletionLastError;
  final DateTime createdAt;
  final DateTime updatedAt;
  final String? contentSha256;
  final String? leaseToken;
  final DateTime? leaseUntil;
  final Map<String, dynamic> unknownFields;

  const ImageSyncMetadata({
    this.schemaVersion = currentSchemaVersion,
    required this.imageId,
    required this.factoryId,
    required this.recordSyncId,
    required this.recordType,
    required this.localOriginalPath,
    this.localWebpPath,
    this.cloudinaryFolder,
    this.publicId,
    this.secureUrl,
    this.format,
    this.bytes,
    this.width,
    this.height,
    this.status = initialStatus,
    this.cancellationSynced = false,
    this.retryCount = 0,
    this.nextRetryAt,
    this.lastError,
    this.cloudinaryDeletionSynced = false,
    this.cloudinaryDeletionRetryCount = 0,
    this.cloudinaryDeletionNextRetryAt,
    this.cloudinaryDeletionLastError,
    required this.createdAt,
    required this.updatedAt,
    this.contentSha256,
    this.leaseToken,
    this.leaseUntil,
    this.unknownFields = const {},
  });

  factory ImageSyncMetadata.create({
    required String factoryId,
    required String recordSyncId,
    required String recordType,
    required String localOriginalPath,
    String? format,
    int? bytes,
  }) {
    final now = DateTime.now().toUtc();
    return ImageSyncMetadata(
      imageId: const Uuid().v4(),
      factoryId: factoryId.trim(),
      recordSyncId: recordSyncId.trim(),
      recordType: recordType.trim(),
      localOriginalPath: localOriginalPath,
      format: format,
      bytes: bytes,
      createdAt: now,
      updatedAt: now,
    );
  }

  void validate() {
    if (imageId.trim().isEmpty) {
      throw ArgumentError.value(imageId, 'imageId', 'Must not be empty');
    }
    if (factoryId.trim().isEmpty) {
      throw ArgumentError.value(factoryId, 'factoryId', 'Must not be empty');
    }
    if (recordSyncId.trim().isEmpty) {
      throw ArgumentError.value(
          recordSyncId, 'recordSyncId', 'Must not be empty');
    }
    if (recordType.trim().isEmpty) {
      throw ArgumentError.value(recordType, 'recordType', 'Must not be empty');
    }
    if (localOriginalPath.trim().isEmpty) {
      throw ArgumentError.value(
          localOriginalPath, 'localOriginalPath', 'Must not be empty');
    }
  }

  static DateTime _requiredUtc(dynamic value, String fieldName) {
    if (value is DateTime) return value.toUtc();
    if (value is String && value.trim().isNotEmpty) {
      final parsed = DateTime.tryParse(value);
      if (parsed != null) return parsed.toUtc();
    }
    throw FormatException('Invalid or missing $fieldName');
  }

  static DateTime? _nullableUtc(dynamic value) {
    if (value == null) return null;
    if (value is DateTime) return value.toUtc();
    if (value is String) {
      if (value.trim().isEmpty) return null;
      final parsed = DateTime.tryParse(value);
      if (parsed != null) return parsed.toUtc();
    }
    return null;
  }

  static int? _nullableInt(dynamic value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value);
    return null;
  }

  factory ImageSyncMetadata.fromMap(Map<Object?, Object?> map) {
    const knownKeys = {
      'schemaVersion',
      'imageId',
      'factoryId',
      'recordSyncId',
      'recordType',
      'localOriginalPath',
      'localWebpPath',
      'cloudinaryFolder',
      'publicId',
      'secureUrl',
      'format',
      'bytes',
      'width',
      'height',
      'status',
      'cancellationSynced',
      'retryCount',
      'nextRetryAt',
      'lastError',
      'cloudinaryDeletionSynced',
      'cloudinaryDeletionRetryCount',
      'cloudinaryDeletionNextRetryAt',
      'cloudinaryDeletionLastError',
      'createdAt',
      'updatedAt',
      'contentSha256',
      'leaseToken',
      'leaseUntil',
    };

    final unknown = <String, dynamic>{};
    for (final entry in map.entries) {
      if (entry.key is String && !knownKeys.contains(entry.key)) {
        unknown[entry.key as String] = entry.value;
      }
    }

    final imageId = map['imageId']?.toString();
    final factoryId = map['factoryId']?.toString();
    final recordSyncId = map['recordSyncId']?.toString();
    final recordType = map['recordType']?.toString();
    final localOriginalPath = map['localOriginalPath']?.toString();
    if (imageId == null ||
        imageId.trim().isEmpty ||
        factoryId == null ||
        factoryId.trim().isEmpty ||
        recordSyncId == null ||
        recordSyncId.trim().isEmpty ||
        recordType == null ||
        recordType.trim().isEmpty ||
        localOriginalPath == null ||
        localOriginalPath.trim().isEmpty) {
      throw const FormatException(
          'Missing required image sync identity metadata');
    }

    final metadata = ImageSyncMetadata(
      schemaVersion: _nullableInt(map['schemaVersion']) ?? currentSchemaVersion,
      imageId: imageId,
      factoryId: factoryId,
      recordSyncId: recordSyncId,
      recordType: recordType,
      localOriginalPath: localOriginalPath,
      localWebpPath: map['localWebpPath']?.toString(),
      cloudinaryFolder: map['cloudinaryFolder']?.toString(),
      publicId: map['publicId']?.toString(),
      secureUrl: map['secureUrl']?.toString(),
      format: map['format']?.toString(),
      bytes: _nullableInt(map['bytes']),
      width: _nullableInt(map['width']),
      height: _nullableInt(map['height']),
      status: map['status']?.toString().trim().isNotEmpty == true
          ? map['status'].toString()
          : initialStatus,
      cancellationSynced: map['cancellationSynced'] == true,
      retryCount: _nullableInt(map['retryCount']) ?? 0,
      nextRetryAt: _nullableUtc(map['nextRetryAt']),
      lastError: map['lastError']?.toString(),
      cloudinaryDeletionSynced: map['cloudinaryDeletionSynced'] == true,
      cloudinaryDeletionRetryCount:
          _nullableInt(map['cloudinaryDeletionRetryCount']) ?? 0,
      cloudinaryDeletionNextRetryAt:
          _nullableUtc(map['cloudinaryDeletionNextRetryAt']),
      cloudinaryDeletionLastError:
          map['cloudinaryDeletionLastError']?.toString(),
      createdAt: _requiredUtc(map['createdAt'], 'createdAt'),
      updatedAt: _requiredUtc(map['updatedAt'], 'updatedAt'),
      contentSha256: map['contentSha256']?.toString(),
      leaseToken: map['leaseToken']?.toString(),
      leaseUntil: _nullableUtc(map['leaseUntil']),
      unknownFields: unknown,
    );
    metadata.validate();
    return metadata;
  }

  Map<String, dynamic> toMap() {
    final map = <String, dynamic>{
      ...unknownFields,
      'schemaVersion': schemaVersion,
      'imageId': imageId,
      'factoryId': factoryId,
      'recordSyncId': recordSyncId,
      'recordType': recordType,
      'localOriginalPath': localOriginalPath,
      'localWebpPath': localWebpPath,
      'cloudinaryFolder': cloudinaryFolder,
      'publicId': publicId,
      'secureUrl': secureUrl,
      'format': format,
      'bytes': bytes,
      'width': width,
      'height': height,
      'status': status,
      'cancellationSynced': cancellationSynced,
      'retryCount': retryCount,
      'nextRetryAt': nextRetryAt?.toUtc().toIso8601String(),
      'lastError': lastError,
      'cloudinaryDeletionSynced': cloudinaryDeletionSynced,
      'cloudinaryDeletionRetryCount': cloudinaryDeletionRetryCount,
      'cloudinaryDeletionNextRetryAt':
          cloudinaryDeletionNextRetryAt?.toUtc().toIso8601String(),
      'cloudinaryDeletionLastError': cloudinaryDeletionLastError,
      'createdAt': createdAt.toUtc().toIso8601String(),
      'updatedAt': updatedAt.toUtc().toIso8601String(),
      'contentSha256': contentSha256,
      'leaseToken': leaseToken,
      'leaseUntil': leaseUntil?.toUtc().toIso8601String(),
    };
    return map;
  }
}
