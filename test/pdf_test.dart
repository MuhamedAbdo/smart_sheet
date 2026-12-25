import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:pdf/pdf.dart';
import 'package:smart_sheet/services/job_order_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory hiveDirectory;

  setUp(() async {
    hiveDirectory = await Directory.systemTemp.createTemp('smart_sheet_test_');
    Hive.init(hiveDirectory.path);
    await Hive.openBox('settings');
  });

  tearDown(() async {
    await Hive.close();
    await hiveDirectory.delete(recursive: true);
  });

  test('generateNativePdf preserves the selected A5 page format', () async {
    final data = JobOrderData(
      customerName: 'شركة الاختبار التجريبية',
      orderNumber: 'ORD-2026-001',
      items: [
        JobOrderItem(
          productName: 'كرتونة تجريبية',
          productCode: 'COD-101',
          quantity: '5000',
        ),
      ],
    );

    final pdfBytes = await JobOrderService.generateNativePdf(
      data,
      format: PdfPageFormat.a5,
    );
    final pdfContent = latin1.decode(pdfBytes);
    final pageBoxes = RegExp(
      r'/MediaBox\s*\[\s*0\s+0\s+([\d.]+)\s+([\d.]+)\s*\]',
    ).allMatches(pdfContent);

    expect(pageBoxes, hasLength(2));
    for (final pageBox in pageBoxes) {
      expect(
        double.parse(pageBox.group(1)!),
        closeTo(PdfPageFormat.a5.width, 0.01),
      );
      expect(
        double.parse(pageBox.group(2)!),
        closeTo(PdfPageFormat.a5.height, 0.01),
      );
    }
  });
}
