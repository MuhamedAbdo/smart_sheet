import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

class EditedImageSelection {
  final List<String> imagePaths;
  final List<String> newlyCopiedImagePaths;
  final List<String> selectedLocalImagePaths;

  const EditedImageSelection({
    required this.imagePaths,
    required this.newlyCopiedImagePaths,
    required this.selectedLocalImagePaths,
  });
}

String localImagePathKey(String path) {
  final normalized = p.normalize(p.absolute(path));
  return Platform.isWindows ? normalized.toLowerCase() : normalized;
}

Future<EditedImageSelection> buildEditedImageSelection({
  required List<dynamic> selectedImages,
  required Map<String, String> existingReferencesByLocalPath,
  required String legacyImagesDirectory,
  required bool isWeb,
  required Future<String> Function(File file) copyNewImage,
  required void Function(Object error, StackTrace stackTrace) onImageError,
}) async {
  final imagePaths = <String>[];
  final newlyCopiedImagePaths = <String>[];
  final selectedLocalImagePaths = <String>[];
  final seenReferences = <String>{};

  for (final image in selectedImages) {
    final remoteScheme =
        image is String ? Uri.tryParse(image)?.scheme.toLowerCase() : null;
    if (remoteScheme == 'http' || remoteScheme == 'https') {
      if (seenReferences.add('remote:$image')) {
        imagePaths.add(image);
      }
      continue;
    }

    if (isWeb) continue;

    final rawPath = image is File
        ? image.path
        : image is String
            ? image
            : null;
    if (rawPath == null || rawPath.isEmpty) continue;

    final localPath = !p.isAbsolute(rawPath) &&
            !rawPath.contains('/') &&
            !rawPath.contains('\\')
        ? p.join(legacyImagesDirectory, rawPath)
        : rawPath;
    final pathKey = localImagePathKey(localPath);
    if (!seenReferences.add('local:$pathKey')) continue;

    final existingReference = existingReferencesByLocalPath[pathKey];
    if (existingReference != null) {
      imagePaths.add(existingReference);
      selectedLocalImagePaths.add(localPath);
      continue;
    }

    try {
      final file = File(localPath);
      if (!await file.exists()) continue;

      // إذا كانت الصورة موجودة بالفعل في المجلد الدائم، لا نعيد نسخها بـ UUID جديد.
      final appDir = await getApplicationDocumentsDirectory();
      final imageDirPath = p.join(appDir.path, 'app_images');
      final normalizedSource = p.normalize(p.absolute(localPath));
      if (normalizedSource.startsWith(p.normalize(imageDirPath))) {
        imagePaths.add(localPath);
        newlyCopiedImagePaths.add(localPath);
        selectedLocalImagePaths.add(localPath);
        continue;
      }

      final permanentPath = await copyNewImage(file);
      imagePaths.add(permanentPath);
      newlyCopiedImagePaths.add(permanentPath);
      selectedLocalImagePaths.add(permanentPath);
    } catch (error, stackTrace) {
      onImageError(error, stackTrace);
    }
  }

  return EditedImageSelection(
    imagePaths: imagePaths,
    newlyCopiedImagePaths: newlyCopiedImagePaths,
    selectedLocalImagePaths: selectedLocalImagePaths,
  );
}

Future<void> registerImagesAfterCommit(
  Future<void> Function() register,
) async {
  try {
    await register();
  } catch (error, stackTrace) {
    debugPrint(
      '[ImageSync] Post-commit registration failed: $error\n$stackTrace',
    );
  }
}
