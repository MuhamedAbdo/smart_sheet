import 'dart:io';
import 'package:hive/hive.dart';

Future<void> main(List<String> args) async {
  if (args.length != 1) {
    throw ArgumentError('Pass the folder containing the copied image_sync.hive');
  }

  final directory = Directory(args.single);
  final hiveFile = File(
    '${directory.path}${Platform.pathSeparator}image_sync.hive',
  );

  if (!await hiveFile.exists()) {
    throw StateError('image_sync.hive was not found in ${directory.path}');
  }

  Hive.init(directory.path);
  final box = await Hive.openBox<dynamic>('image_sync');

  stdout.writeln('image_sync records: ${box.length}');

  await box.close();
}