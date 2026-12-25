// lib/src/screens/flexo/color_palette_screen.dart

import 'dart:io';
import 'package:flutter/material.dart';
import 'color_detail_screen.dart';
import 'camera_color_picker_screen.dart';
import 'color_vault_screen.dart';
import '../color/cmyk.dart';
export '../color/cmyk.dart';
export '../color/color_mixing_engine.dart' show normalizeTo100;

class ColorPaletteScreen extends StatelessWidget {
  const ColorPaletteScreen({super.key});

  @visibleForTesting
  static Future<void> openCameraAndNavigateToDetail(
    BuildContext context, {
    Future<CameraColorPickerResult?> Function()? pickColor,
  }) async {
    final result = await (pickColor?.call() ??
        Navigator.push<CameraColorPickerResult>(
          context,
          MaterialPageRoute(builder: (_) => const CameraColorPickerScreen()),
        ));
    if (result != null && context.mounted) {
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => ColorDetailScreen(
            originalCmyk: result.formula,
            targetRgb: result.targetRgb,
          ),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    // إنشاء ألوان CMYK
    final colors = _generateCMYKColors();

    return Scaffold(
      appBar: AppBar(
        title: const Text(
          'بالتة ألوان',
          style: TextStyle(
            fontSize: 20,
            fontWeight: FontWeight.bold,
          ),
        ),
        centerTitle: true,
        elevation: 1,
        actions: [
          IconButton(
            icon: const Icon(Icons.inventory_2),
            onPressed: () => Navigator.push(context,
                MaterialPageRoute(builder: (_) => const ColorVaultScreen())),
          ),
           if (!Platform.isWindows) ...[
             IconButton(
               icon: const Icon(Icons.camera_alt),
               onPressed: () => openCameraAndNavigateToDetail(context),
             ),
           ],
          // أيقونة التركيب اليدوي (نحنا مش عملينها دلوقتي، ممكن تضيفها لاحقًا)
          // IconButton(
          //   icon: const Icon(Icons.opacity),
          //   onPressed: () {
          //     // context.push('/manual_mix');
          //   },
          // ),
        ],
      ),
      body: Padding(
        padding: const EdgeInsets.all(8.0),
        child: GridView.builder(
          gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: 4,
            crossAxisSpacing: 4,
            mainAxisSpacing: 4,
            childAspectRatio: 0.8,
          ),
          itemCount: colors.length,
          itemBuilder: (context, index) {
            final color = colors[index];
            final rgb = color.toRGB();
            final displayColor = Color.fromRGBO(rgb[0], rgb[1], rgb[2], 1.0);

            return GestureDetector(
              onTap: () {
                // ✅ Navigate to Color Detail Screen using standard Navigator
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (context) =>
                        ColorDetailScreen(originalCmyk: color),
                  ),
                );
              },
              child: Container(
                decoration: BoxDecoration(
                  color: displayColor,
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(
                    color: Theme.of(context).dividerColor,
                    width: 0.5,
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  List<CMYK> _generateCMYKColors() {
    // ✅ إنشاء ألوان مرتبة حسب المكون المسيطر وفرق 10%
    final List<CMYK> colors = [];

    // عدد الألوان لكل مكون
    int colorsPerGroup = 50; // 200 / 4 = 50

    // 1. Cyan Dominant
    for (int i = 0; i < colorsPerGroup; i++) {
      int c = 100 - (i * 2); // 100 -> 2
      int m = (i * 2) % 101; // 0 -> 100
      int y = (i * 3) % 101; // 0 -> 100
      int k = (i * 1) % 101; // 0 -> 100

      // ضمان المجموع = 100%
      int sum = c + m + y + k;
      if (sum != 100) k = 100 - c - m - y;
      k = k.clamp(0, 100).toInt(); // تأمين القيمة

      colors.add(CMYK(c, m, y, k));
    }

    // 2. Magenta Dominant
    for (int i = 0; i < colorsPerGroup; i++) {
      int m = 100 - (i * 2); // 100 -> 2
      int c = (i * 2) % 101; // 0 -> 100
      int y = (i * 3) % 101; // 0 -> 100
      int k = (i * 1) % 101; // 0 -> 100

      // ضمان المجموع = 100%
      int sum = c + m + y + k;
      if (sum != 100) k = 100 - c - m - y;
      k = k.clamp(0, 100).toInt(); // تأمين القيمة

      colors.add(CMYK(c, m, y, k));
    }

    // 3. Yellow Dominant
    for (int i = 0; i < colorsPerGroup; i++) {
      int y = 100 - (i * 2); // 100 -> 2
      int c = (i * 2) % 101; // 0 -> 100
      int m = (i * 3) % 101; // 0 -> 100
      int k = (i * 1) % 101; // 0 -> 100

      // ضمان المجموع = 100%
      int sum = c + m + y + k;
      if (sum != 100) k = 100 - c - m - y;
      k = k.clamp(0, 100).toInt(); // تأمين القيمة

      colors.add(CMYK(c, m, y, k));
    }

    // 4. Black Dominant
    for (int i = 0; i < colorsPerGroup; i++) {
      int k = 100 - (i * 2); // 100 -> 2
      int c = (i * 2) % 101; // 0 -> 100
      int m = (i * 3) % 101; // 0 -> 100
      int y = (i * 1) % 101; // 0 -> 100

      // ضمان المجموع = 100%
      int sum = c + m + y + k;
      if (sum != 100) k = 100 - c - m - y;
      k = k.clamp(0, 100).toInt(); // تأمين القيمة

      colors.add(CMYK(c, m, y, k));
    }

    return colors;
  }
}
