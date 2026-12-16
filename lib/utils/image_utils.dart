// lib/utils/image_utils.dart

import 'dart:io';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

/// يحفظ الصورة في مجلد دائم داخل التطبيق (قابل للنسخ الاحتياطي)
Future<String> saveImagePermanently(File imageFile) async {
  final appDir = await getApplicationDocumentsDirectory();
  final imageDir = Directory(p.join(appDir.path, 'app_images'));
  await imageDir.create(recursive: true);

  if (!await imageFile.exists()) {
    throw FileSystemException('Source image does not exist', imageFile.path);
  }

  final ext = p.extension(imageFile.path);
  final safeExt =
      ext.length <= 10 && RegExp(r'^\.[a-zA-Z0-9]+$').hasMatch(ext) ? ext : '';
  final timestamp = DateTime.now().millisecondsSinceEpoch;
  final newFileName = 'img_${timestamp}_${const Uuid().v4()}$safeExt';
  final newPath = p.join(imageDir.path, newFileName);

  final newFile = await imageFile.copy(newPath);
  if (!await newFile.exists() || await newFile.length() == 0) {
    throw FileSystemException('Saved image is missing or empty', newPath);
  }
  return newFile.path;
}
