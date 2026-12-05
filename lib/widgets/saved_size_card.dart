import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:path_provider/path_provider.dart';
import 'package:http/http.dart' as http;
import 'package:intl/intl.dart';
import 'package:file_picker/file_picker.dart';
import 'package:smart_sheet/widgets/full_screen_image_page.dart';
import 'package:smart_sheet/utils/permission_helper.dart';
import 'package:smart_sheet/widgets/smart_sheet_card.dart';
import 'package:smart_sheet/widgets/item_edit_history_sheet.dart';

class SavedSizeCard extends StatelessWidget {
  final Map<String, dynamic> record;
  final VoidCallback onEdit;
  final VoidCallback onDelete;
  // التغيير هنا: مسمى الزر أصبح بدء إنتاج بدلاً من طباعة
  final Function(Map<String, dynamic>) onStartProduction;
  final Function(Map<String, dynamic>)? onStartProductionLine;
  final Function(Map<String, dynamic>)? onStartDieCutting;
  final Function(Map<String, dynamic>)? onStartStaples;
  final VoidCallback? onRefresh;
  final bool canEdit;
  final bool canDelete;
  final bool canAddFlexo;
  final bool canAddProductionLine;
  final bool canAddDieCutting;
  final bool canAddStaples;

  const SavedSizeCard({
    super.key,
    required this.record,
    required this.onEdit,
    required this.onDelete,
    required this.onStartProduction,
    this.onStartProductionLine,
    this.onStartDieCutting,
    this.onStartStaples,
    this.onRefresh,
    required this.canEdit,
    required this.canDelete,
    required this.canAddFlexo,
    this.canAddProductionLine = false,
    this.canAddDieCutting = false,
    this.canAddStaples = false,
  });

  // دالة مساعدة لجلب مسار مجلد الصور
  Future<String> _getImagesDirPath() async {
    final appDir = await getApplicationDocumentsDirectory();
    return '${appDir.path}/images';
  }

  @override
  Widget build(BuildContext context) {
    final processType = record['processType'] ?? 'تفصيل';
    final clientName = record['clientName']?.toString() ?? '';
    final productName = record['productName']?.toString() ?? '';
    final productCode = record['productCode']?.toString() ?? '';

    final rawImgs = record['imagePaths'] ?? record['image_paths'];
    final images = (rawImgs is List)
        ? rawImgs.map((e) => e.toString()).toList()
        : <String>[];
    final productState = record['productState']?.toString() ??
        record['product_state']?.toString() ??
        'مطبوع';
    final notes = record['notes']?.toString().trim() ?? '';
    final isPrinted = productState == 'مطبوع';

    return SmartSheetCard(
      margin: const EdgeInsets.symmetric(vertical: 6, horizontal: 12),
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // --- السطر الأول: العنوان والأزرار ---
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (clientName.isNotEmpty) ...[
                      Text(
                        clientName,
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 4),
                    ],
                    if (productName.isNotEmpty || productCode.isNotEmpty) ...[
                      if (productName.isNotEmpty)
                        Text("الصنف: $productName",
                            style: const TextStyle(
                                fontSize: 13, color: Colors.grey)),
                      if (productCode.isNotEmpty)
                        Text("الكود: $productCode",
                            style: const TextStyle(
                                fontSize: 13, color: Colors.grey)),
                      const SizedBox(height: 6),
                    ],
                    Chip(
                      label: Text(processType,
                          style: const TextStyle(
                              color: Colors.white, fontSize: 11)),
                      backgroundColor: (processType == 'تكسير')
                          ? Colors.orange
                          : Colors.blue,
                      visualDensity: VisualDensity.compact,
                    ),
                    const SizedBox(height: 4),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 4),
                      decoration: BoxDecoration(
                        color: isPrinted
                            ? Colors.purple.shade700
                            : Colors.teal.shade700,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            isPrinted
                                ? Icons.print_rounded
                                : Icons.crop_square_rounded,
                            size: 13,
                            color: Colors.white,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            productState,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 11,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              // ―― زر المعاينة دائماً ظاهر ――
              IconButton(
                icon: const Icon(Icons.visibility, color: Colors.teal),
                onPressed: () => processType == 'تكسير'
                    ? _showCutterDetails(
                        context, clientName, productName, productCode)
                    : _showFullDetails(context, record),
              ),
              // ―― زر سجل التعديلات ――
              IconButton(
                icon: const Icon(Icons.history_rounded, color: Colors.amber),
                tooltip: 'سجل التعديلات',
                onPressed: () async {
                  final itemId =
                      (record['sync_id'] ?? record['id'] ?? '').toString();
                  final restored = await ItemEditHistorySheet.show(
                    context,
                    itemId: itemId,
                    productName: productName,
                    productCode: productCode,
                    clientName: clientName,
                    canEdit: canEdit,
                  );
                  if (restored == true) {
                    onRefresh?.call();
                  }
                },
              ),
              // ―― أزرار التعديل والحذف بناءً على الصلاحيات ――
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (canEdit)
                    IconButton(
                      icon: const Icon(Icons.edit, color: Colors.blue),
                      onPressed: onEdit,
                    ),
                  if (canDelete)
                    IconButton(
                      icon: const Icon(Icons.delete, color: Colors.red),
                      onPressed: onDelete,
                    ),
                ],
              ),
            ],
          ),

          const Divider(),

          // --- الأبعاد الأساسية ---
          _buildInfoRow("📏 الطول", "${record['length'] ?? '—'} سم"),
          _buildInfoRow("📐 العرض", "${record['width'] ?? '—'} سم"),
          if (record['isSheet'] != true)
            _buildInfoRow("📏 الارتفاع", "${record['height'] ?? '—'} سم"),

          const SizedBox(height: 10),

          // --- بيانات الشيت حسب النوع ---
          if (processType == 'تكسير') ...[
            if ((record['formNumber']?.toString().isNotEmpty ?? false) ||
                (record['form_number']?.toString().isNotEmpty ?? false))
              _buildInfoRow(
                  "📑 رقم الفورمة",
                  record['formNumber']?.toString().isNotEmpty == true
                      ? record['formNumber'].toString()
                      : record['form_number'].toString(),
                  isBold: true),
            _buildInfoRow(
                "📦 طول الشيت", "${record['sheetLengthManual'] ?? '—'} سم",
                isBold: true),
            _buildInfoRow(
                "📐 عرض الشيت", "${record['sheetWidthManual'] ?? '—'} سم",
                isBold: true),
            _buildInfoRow("🔧 النوع", record['cuttingType'] ?? '—'),
          ] else ...[
            if ((record['sheetLengthResult']?.isNotEmpty ?? false) ||
                (record['sheetWidthResult']?.isNotEmpty ?? false))
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  "${record['sheetLengthResult'] ?? ''}\n${record['sheetWidthResult'] ?? ''}",
                  style: const TextStyle(
                      fontSize: 13,
                      color: Colors.indigo,
                      fontWeight: FontWeight.w500),
                ),
              ),
          ],

          // --- قسم الملاحظات (تحت مقاسات الشيت وقبل قسم الصور) ---
          if (notes.isNotEmpty) ...[
            const SizedBox(height: 10),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: Colors.amber.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: Colors.amber.withValues(alpha: 0.4)),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(Icons.notes_rounded,
                      size: 18, color: Colors.amber),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          "ملاحظات الصنف:",
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                            color: Colors.amber,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          notes,
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],

          // --- عرض الصور المعالج ---
          if (images.isNotEmpty) ...[
            const SizedBox(height: 12),
            const Text("📸 الصور:",
                style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
            const SizedBox(height: 6),
            _buildImagesList(images),
          ],

          const SizedBox(height: 12),

          // ―― أزرار الإنتاج بناءً على صلاحية كل قسم ――
          if (canAddFlexo ||
              canAddProductionLine ||
              canAddDieCutting ||
              canAddStaples)
            Align(
              alignment: Alignment.centerLeft,
              child: ElevatedButton.icon(
                onPressed: () {
                  final bool isSuperAdmin = PermissionHelper.isSuperAdmin;
                  if (isSuperAdmin) {
                    _showProductionMenu(context, record);
                  } else {
                    // التوجيه المباشر للعمال (Direct Routing)
                    final worker = PermissionHelper.currentWorker;
                    final dept = worker?.department ?? '';
                    if (dept == 'flexo' && canAddFlexo) {
                      onStartProduction(record);
                    } else if (dept == 'production_line' &&
                        canAddProductionLine &&
                        onStartProductionLine != null) {
                      onStartProductionLine!(record);
                    } else if ((dept == 'crushing' || dept == 'die_cutting') &&
                        canAddDieCutting &&
                        onStartDieCutting != null) {
                      onStartDieCutting!(record);
                    } else if ((dept == 'staple' || dept == 'staples') &&
                        canAddStaples &&
                        onStartStaples != null) {
                      onStartStaples!(record);
                    } else {
                      // حالة احتياطية إذا لم يتطابق أي شيء
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                            content: Text(
                                'عذراً، لا تمتلك الصلاحية المطلوبة لقسمك.'),
                            backgroundColor: Colors.red),
                      );
                    }
                  }
                },
                icon: const Icon(Icons.play_arrow, size: 20),
                label: const Text("بدء إنتاج",
                    style: TextStyle(fontWeight: FontWeight.bold)),
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.indigo,
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(8)),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildInfoRow(String label, String value, {bool isBold = false}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        children: [
          Text("$label: ", style: const TextStyle(fontSize: 14)),
          Text(value,
              style: TextStyle(
                  fontSize: 14,
                  fontWeight: isBold ? FontWeight.bold : FontWeight.normal)),
        ],
      ),
    );
  }

  Widget _buildImagesList(List<String> images) {
    // إذا كل الصور هي URLs (الحالة بعد المزامنة) — نعرضها مباشرة
    final bool allUrls = images.every((p) => p.startsWith('http'));

    if (allUrls) {
      return SizedBox(
        height: 60,
        child: ListView.builder(
          scrollDirection: Axis.horizontal,
          itemCount: images.length,
          itemBuilder: (context, i) {
            return Padding(
              padding: const EdgeInsets.only(left: 8.0),
              child: GestureDetector(
                onTap: () => _showFullScreenImage(context, images, i, ''),
                child: Stack(
                  children: [
                    Container(
                      width: 60,
                      height: 60,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(color: Colors.grey.shade300),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: CachedNetworkImage(
                        imageUrl: images[i],
                        memCacheWidth: 100,
                        memCacheHeight: 100,
                        fit: BoxFit.cover,
                        placeholder: (context, url) => const Center(
                          child: SizedBox(
                            width: 20,
                            height: 20,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                        ),
                        errorWidget: (context, url, error) => Tooltip(
                          message: 'تعذّر التحميل:\n$url\n\n$error',
                          child: const Icon(Icons.image_not_supported_outlined,
                              size: 20, color: Colors.grey),
                        ),
                      ),
                    ),
                    Positioned(
                      top: 2,
                      right: 2,
                      child: Material(
                        color: Colors.transparent,
                        child: InkWell(
                          onTap: () =>
                              _downloadThumbnailImage(context, images[i]),
                          child: Container(
                            width: 24,
                            height: 24,
                            decoration: const BoxDecoration(
                              color: Colors.black54,
                              shape: BoxShape.circle,
                            ),
                            child: const Icon(
                              Icons.download,
                              size: 14,
                              color: Colors.white,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      );
    }

    // مسارات محلية (Desktop فقط) — تحتاج لحساب المسار الكامل
    return FutureBuilder<String>(
      future: _getImagesDirPath(),
      builder: (context, snapshot) {
        final baseDirPath = snapshot.data ?? "";
        return SizedBox(
          height: 60,
          child: ListView.builder(
            scrollDirection: Axis.horizontal,
            itemCount: images.length,
            itemBuilder: (context, i) {
              String path = images[i];
              if (!path.startsWith('http') &&
                  !path.contains(Platform.pathSeparator)) {
                path = "$baseDirPath/$path";
              }

              return Padding(
                padding: const EdgeInsets.only(left: 8.0),
                child: GestureDetector(
                  onTap: () =>
                      _showFullScreenImage(context, images, i, baseDirPath),
                  child: SizedBox(
                    width: 60,
                    height: 60,
                    child: Stack(
                      children: [
                        Container(
                          width: 60,
                          height: 60,
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(color: Colors.grey.shade300),
                          ),
                          clipBehavior: Clip.antiAlias,
                          child: path.startsWith('http')
                              ? CachedNetworkImage(
                                  imageUrl: path,
                                  memCacheWidth: 100,
                                  memCacheHeight: 100,
                                  fit: BoxFit.cover,
                                  placeholder: (context, url) => const Center(
                                    child: SizedBox(
                                      width: 20,
                                      height: 20,
                                      child: CircularProgressIndicator(
                                          strokeWidth: 2),
                                    ),
                                  ),
                                  errorWidget: (context, url, error) => Tooltip(
                                    message: 'تعذّر التحميل:\n$url\n\n$error',
                                    child: const Icon(
                                        Icons.image_not_supported_outlined,
                                        size: 20,
                                        color: Colors.grey),
                                  ),
                                )
                              : Image.file(
                                  File(path.contains('/') || path.contains('\\')
                                      ? path
                                      : '$baseDirPath/$path'),
                                  cacheWidth: 100,
                                  cacheHeight: 100,
                                  fit: BoxFit.cover,
                                  errorBuilder: (context, error, stackTrace) =>
                                      const Icon(
                                          Icons.image_not_supported_outlined,
                                          size: 20,
                                          color: Colors.grey),
                                ),
                        ),
                        Positioned(
                          top: 2,
                          right: 2,
                          child: Material(
                            color: Colors.transparent,
                            child: InkWell(
                              onTap: () =>
                                  _downloadThumbnailImage(context, path),
                              child: Container(
                                width: 24,
                                height: 24,
                                decoration: const BoxDecoration(
                                  color: Colors.black54,
                                  shape: BoxShape.circle,
                                ),
                                child: const Icon(
                                  Icons.download,
                                  size: 14,
                                  color: Colors.white,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              );
            },
          ),
        );
      },
    );
  }

  void _showProductionMenu(BuildContext context, Map<String, dynamic> record) {
    final worker = PermissionHelper.currentWorker;
    final isAdmin = PermissionHelper.isSuperAdmin;

    final showFlexo =
        isAdmin || (worker?.department == 'flexo' && worker?.canAdd == true);
    final showProductionLine = isAdmin ||
        (worker?.department == 'production_line' && worker?.canAdd == true);
    final showDieCutting =
        isAdmin || (worker?.department == 'crushing' && worker?.canAdd == true);
    final showStaple = isAdmin ||
        ((worker?.department == 'staple' || worker?.department == 'staples') &&
            worker?.canAdd == true);

    showModalBottomSheet(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
      ),
      builder: (ctx) {
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 16.0),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text("اختر قسم الإنتاج:",
                  style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
              const SizedBox(height: 16),
              if (showFlexo)
                ListTile(
                  leading: const Icon(Icons.precision_manufacturing,
                      color: Colors.blue),
                  title: const Text("إنتاج فلكسو"),
                  onTap: () {
                    Navigator.pop(ctx);
                    onStartProduction(record);
                  },
                ),
              if (showProductionLine && onStartProductionLine != null)
                ListTile(
                  leading: const Icon(Icons.factory, color: Colors.green),
                  title: const Text("إنتاج خط الإنتاج"),
                  onTap: () {
                    Navigator.pop(ctx);
                    onStartProductionLine!(record);
                  },
                ),
              if (showDieCutting && onStartDieCutting != null)
                ListTile(
                  leading: const Icon(Icons.content_cut, color: Colors.orange),
                  title: const Text("إنتاج تكسير"),
                  onTap: () {
                    Navigator.pop(ctx);
                    onStartDieCutting!(record);
                  },
                ),
              if (showStaple && onStartStaples != null)
                ListTile(
                  leading: const Icon(Icons.push_pin, color: Colors.deepPurple),
                  title: const Text("إنتاج دبوس"),
                  onTap: () {
                    Navigator.pop(ctx);
                    onStartStaples!(record);
                  },
                ),
            ],
          ),
        );
      },
    );
  }

  void _showCutterDetails(
      BuildContext context, String client, String product, String code) {
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text("تفاصيل التكسير"),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (client.isNotEmpty) Text("👤 العميل: $client"),
            if (product.isNotEmpty) Text("🏷️ الصنف: $product"),
            if (code.isNotEmpty) Text("🔢 الكود: $code"),
            const Divider(),
            if ((record['formNumber']?.toString().isNotEmpty ?? false) ||
                (record['form_number']?.toString().isNotEmpty ?? false))
              Text(
                  "📑 رقم الفورمة: ${record['formNumber']?.toString().isNotEmpty == true ? record['formNumber'] : record['form_number']}"),
            Text("📏 طول الشيت: ${record['sheetLengthManual'] ?? '—'} سم"),
            Text("📐 عرض الشيت: ${record['sheetWidthManual'] ?? '—'} سم"),
            Text("🔧 النوع: ${record['cuttingType'] ?? '—'}"),
            Text(
                "🏷️ حالة المنتج: ${record['productState'] ?? record['product_state'] ?? 'مطبوع'}"),
            if (record['notes']?.toString().trim().isNotEmpty ?? false)
              Text("📝 الملاحظات: ${record['notes']}"),
          ],
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text("إغلاق"))
        ],
      ),
    );
  }

  void _showFullDetails(BuildContext context, Map<String, dynamic> record) {
    double length = double.tryParse(record['length']?.toString() ?? '0') ?? 0.0;
    double width = double.tryParse(record['width']?.toString() ?? '0') ?? 0.0;
    double height = double.tryParse(record['height']?.toString() ?? '0') ?? 0.0;

    // استخراج الإعدادات المحفوظة للحسابات
    bool isOverFlap = record['isOverFlap'] ?? false;
    bool isFlap = record['isFlap'] ?? true;
    bool isOneFlap = record['isOneFlap'] ?? false;
    bool isTwoFlap = record['isTwoFlap'] ?? true;
    bool addTwoMm = record['addTwoMm'] ?? false;

    String productionWidth1 = "";
    String productionHeight = height.toStringAsFixed(2);
    String productionWidth2 = "";

    // تنفيذ نفس منطق دالة _calculateSheet الموجودة في شاشة الإدخال لضمان التطابق
    if (isOverFlap && isTwoFlap) {
      productionWidth1 = addTwoMm
          ? (width + 0.2).toStringAsFixed(2)
          : width.toStringAsFixed(2);
      productionWidth2 = productionWidth1;
    } else if (isOverFlap && isOneFlap) {
      productionWidth1 = ".....";
      productionWidth2 = addTwoMm
          ? (width + 0.2).toStringAsFixed(2)
          : width.toStringAsFixed(2);
    } else if (isFlap && isTwoFlap) {
      productionWidth1 = addTwoMm
          ? ((width / 2) + 0.2).toStringAsFixed(2)
          : (width / 2).toStringAsFixed(2);
      productionWidth2 = productionWidth1;
    } else if (isFlap && isOneFlap) {
      productionWidth1 = ".....";
      productionWidth2 = addTwoMm
          ? ((width / 2) + 0.2).toStringAsFixed(2)
          : (width / 2).toStringAsFixed(2);
    } else {
      productionWidth1 = productionWidth2 = ".....";
    }

    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text("تفاصيل المقاس"),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text("📏 الأبعاد: $length × $width × $height سم"),
            const SizedBox(height: 4),
            Text(
                "🏷️ حالة المنتج: ${record['productState'] ?? record['product_state'] ?? 'مطبوع'}"),
            if (record['notes']?.toString().trim().isNotEmpty ?? false) ...[
              const SizedBox(height: 4),
              Text("📝 الملاحظات: ${record['notes']}"),
            ],
            const SizedBox(height: 10),
            if ((record['sheetLengthResult']?.isNotEmpty ?? false) ||
                (record['sheetWidthResult']?.isNotEmpty ?? false))
              Column(
                children: [
                  if (record['sheetLengthResult']?.isNotEmpty ?? false)
                    Text("📐 ${record['sheetLengthResult']}"),
                  if (record['sheetWidthResult']?.isNotEmpty ?? false)
                    Text("📐 ${record['sheetWidthResult']}"),
                  const SizedBox(height: 10),
                ],
              ),
            const Text("🔧 توزيع مقاسات خط الإنتاج",
                style: TextStyle(fontWeight: FontWeight.bold)),
            const SizedBox(height: 5),
            Table(
              border: TableBorder.all(color: Colors.grey),
              children: [
                TableRow(children: [
                  _buildTableCell(productionWidth1),
                  _buildTableCell(productionHeight),
                  _buildTableCell(productionWidth2),
                ])
              ],
            )
          ],
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text("إغلاق"))
        ],
      ),
    );
  }

  Widget _buildTableCell(String value) => Padding(
      padding: const EdgeInsets.all(8), child: Center(child: Text(value)));

  void _showFullScreenImage(
      BuildContext context, List<String> images, int index, String baseDir) {
    final fullPaths = images.map((path) {
      if (path.startsWith('http') || path.contains(Platform.pathSeparator)) {
        return path;
      }
      return "$baseDir/$path";
    }).toList();

    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) =>
            FullScreenImagePage(imagesPaths: fullPaths, initialIndex: index),
      ),
    );
  }

  static void _downloadThumbnailImage(BuildContext context, String imagePath) {
    _downloadImage(context, imagePath);
  }

  static Future<void> _downloadImage(
      BuildContext context, String imagePath) async {
    try {
      if (imagePath.startsWith('http')) {
        await _downloadFromUrlStatic(context, imagePath);
      } else {
        await _copyLocalFileStatic(context, imagePath);
      }
    } catch (e) {
      debugPrint('Error downloading image: $e');
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('فشل تحميل الصورة'),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }

  static Future<void> _downloadFromUrlStatic(
      BuildContext context, String url) async {
    try {
      final response = await http.get(Uri.parse(url));
      if (response.statusCode != 200) {
        throw Exception('Failed to download image: ${response.statusCode}');
      }
      final bytes = response.bodyBytes;

      String extension = '.jpg';
      if (url.contains('.png')) {
        extension = '.png';
      } else if (url.contains('.jpeg')) {
        extension = '.jpeg';
      } else if (url.contains('.webp')) {
        extension = '.webp';
      }

      final timestamp = DateFormat('yyyyMMdd_HHmmss').format(DateTime.now());
      final filename = 'sample_$timestamp$extension';

      if (kIsWeb) {
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('التحميل غير مدعوم على الويب'),
              backgroundColor: Colors.orange,
            ),
          );
        }
        return;
      }

      if (Platform.isAndroid) {
        final downloadsDir = Directory('/storage/emulated/0/Download');
        if (!await downloadsDir.exists()) {
          final externalDir = await getExternalStorageDirectory();
          if (externalDir != null) {
            final file = File('${externalDir.path}/$filename');
            await file.writeAsBytes(bytes);
          } else {
            throw Exception('External storage directory not available');
          }
        } else {
          final file = File('${downloadsDir.path}/$filename');
          await file.writeAsBytes(bytes);
        }

        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('تم حفظ الصورة في المعرض/التحميلات'),
              backgroundColor: Colors.green,
            ),
          );
        }
      } else if (Platform.isWindows || Platform.isLinux) {
        String? outputFile = await FilePicker.platform.saveFile(
          dialogTitle: 'حفظ الصورة',
          fileName: filename,
          type: FileType.custom,
          allowedExtensions: ['jpg', 'jpeg', 'png', 'webp'],
        );

        if (outputFile != null) {
          final file = File(outputFile);
          await file.writeAsBytes(bytes);

          if (context.mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text('تم حفظ الصورة بنجاح'),
                backgroundColor: Colors.green,
              ),
            );
          }
        }
      } else {
        final appDir = await getApplicationDocumentsDirectory();
        final file = File('${appDir.path}/$filename');
        await file.writeAsBytes(bytes);

        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('تم حفظ الصورة في: ${file.path}'),
              backgroundColor: Colors.green,
            ),
          );
        }
      }
    } catch (e) {
      debugPrint('Error in _downloadFromUrlStatic: $e');
      rethrow;
    }
  }

  static Future<void> _copyLocalFileStatic(
      BuildContext context, String sourcePath) async {
    try {
      final sourceFile = File(sourcePath);
      if (!await sourceFile.exists()) {
        throw Exception('Source file does not exist');
      }

      final bytes = await sourceFile.readAsBytes();
      final extension = sourcePath.split('.').last.toLowerCase();
      final timestamp = DateFormat('yyyyMMdd_HHmmss').format(DateTime.now());
      final filename = 'sample_$timestamp.$extension';

      if (kIsWeb) {
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('التحميل غير مدعوم على الويب'),
              backgroundColor: Colors.orange,
            ),
          );
        }
        return;
      }

      if (Platform.isAndroid) {
        final downloadsDir = Directory('/storage/emulated/0/Download');
        if (!await downloadsDir.exists()) {
          final externalDir = await getExternalStorageDirectory();
          if (externalDir != null) {
            final file = File('${externalDir.path}/$filename');
            await file.writeAsBytes(bytes);
          } else {
            throw Exception('External storage directory not available');
          }
        } else {
          final file = File('${downloadsDir.path}/$filename');
          await file.writeAsBytes(bytes);
        }

        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('تم حفظ الصورة في المعرض/التحميلات'),
              backgroundColor: Colors.green,
            ),
          );
        }
      } else if (Platform.isWindows || Platform.isLinux) {
        String? outputFile = await FilePicker.platform.saveFile(
          dialogTitle: 'حفظ الصورة',
          fileName: filename,
          type: FileType.custom,
          allowedExtensions: ['jpg', 'jpeg', 'png', 'webp'],
        );

        if (outputFile != null) {
          final file = File(outputFile);
          await file.writeAsBytes(bytes);

          if (context.mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text('تم حفظ الصورة بنجاح'),
                backgroundColor: Colors.green,
              ),
            );
          }
        }
      } else {
        final appDir = await getApplicationDocumentsDirectory();
        final file = File('${appDir.path}/$filename');
        await file.writeAsBytes(bytes);

        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text('تم حفظ الصورة في: ${file.path}'),
              backgroundColor: Colors.green,
            ),
          );
        }
      }
    } catch (e) {
      debugPrint('Error in _copyLocalFileStatic: $e');
      rethrow;
    }
  }
}
