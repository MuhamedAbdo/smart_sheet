import 'dart:convert';
import 'dart:io';

import 'package:hive/hive.dart';

Object? printable(Object? value) {
  if (value is DateTime) return value.toUtc().toIso8601String();
  if (value == null || value is String || value is num || value is bool) {
    return value;
  }
  return null;
}

Future<void> main(List<String> args) async {
  if (args.length != 1) {
    throw ArgumentError(
      'Pass the directory containing the copied image_sync.hive',
    );
  }

  final directory = Directory(args.single);
  final hiveFile = File(
    '${directory.path}${Platform.pathSeparator}image_sync.hive',
  );

  if (!await hiveFile.exists()) {
    throw StateError('image_sync.hive was not found in the supplied directory');
  }

  final bytes = await hiveFile.readAsBytes();
  Box<dynamic>? box;

  try {
    box = await Hive.openBox<dynamic>('image_sync', bytes: bytes);

    for (final key in box.keys) {
      final row = <String, Object?>{
        'key': key is String || key is num ? key : key.toString(),
      };

      final value = box.get(key);

      if (value is Map) {
        final fields = Map<Object?, Object?>.from(value);

        for (final field in const [
          'status',
          'recordType',
          'nextRetryAt',
          'leaseUntil',
        ]) {
          if (fields.containsKey(field)) {
            row[field] = printable(fields[field]);
          }
        }

        row['secureUrlExists'] =
            fields.containsKey('secureUrl') && fields['secureUrl'] != null;
      }

      stdout.writeln(jsonEncode(row));
    }
  } finally {
    if (box != null && box.isOpen) {
      await box.close();
    }
  }
}