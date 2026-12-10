import 'dart:math';

import 'cmyk.dart';

CMYK normalizeTo100(CMYK original) {
  int total = original.c + original.m + original.y + original.k;
  if (total == 0) return CMYK(0, 0, 0, 0);
  double factor = 100.0 / total;
  return CMYK(
    (original.c * factor).round().clamp(0, 100).toInt(),
    (original.m * factor).round().clamp(0, 100).toInt(),
    (original.y * factor).round().clamp(0, 100).toInt(),
    (original.k * factor).round().clamp(0, 100).toInt(),
  );
}

class ColorMixResult {
  final CMYK formula;
  final List<int> rgb;
  final double deltaE;
  final bool inGamut;
  ColorMixResult(this.formula, this.rgb, this.deltaE, this.inGamut);
}

class ColorMixingEngine {
  static List<int> forwardMix(CMYK formula) => formula.toRGB();

  static List<double> _rgbToLab(List<int> rgb) {
    double r = rgb[0] / 255.0;
    double g = rgb[1] / 255.0;
    double b = rgb[2] / 255.0;
    r = r > 0.04045 ? pow((r + 0.055) / 1.055, 2.4).toDouble() : r / 12.92;
    g = g > 0.04045 ? pow((g + 0.055) / 1.055, 2.4).toDouble() : g / 12.92;
    b = b > 0.04045 ? pow((b + 0.055) / 1.055, 2.4).toDouble() : b / 12.92;
    double x = (r * 0.4124564 + g * 0.3575761 + b * 0.1804375) / 0.95047;
    double y = (r * 0.2126729 + g * 0.7151522 + b * 0.0721750) / 1.00000;
    double z = (r * 0.0193339 + g * 0.1191920 + b * 0.9503041) / 1.08883;
    double fx =
        x > 0.008856 ? pow(x, 1 / 3.0).toDouble() : (7.787 * x + 16 / 116);
    double fy =
        y > 0.008856 ? pow(y, 1 / 3.0).toDouble() : (7.787 * y + 16 / 116);
    double fz =
        z > 0.008856 ? pow(z, 1 / 3.0).toDouble() : (7.787 * z + 16 / 116);
    double L = 116 * fy - 16;
    double a = 500 * (fx - fy);
    double bb = 200 * (fy - fz);
    return [L, a, bb];
  }

  static double deltaE(List<int> rgb1, List<int> rgb2) {
    final l1 = _rgbToLab(rgb1);
    final l2 = _rgbToLab(rgb2);
    final dl = l1[0] - l2[0];
    final da = l1[1] - l2[1];
    final db = l1[2] - l2[2];
    return sqrt(dl * dl + da * da + db * db);
  }

  static ColorMixResult inverseMix(List<int> targetRgb,
      {int step = 5, double gamutThreshold = 12.0}) {
    int tc = targetRgb[0].clamp(0, 255);
    int tg = targetRgb[1].clamp(0, 255);
    int tb = targetRgb[2].clamp(0, 255);
    var best = CMYK(0, 0, 0, 0);
    double bestDe = double.infinity;
    for (int c = 0; c <= 100; c += step) {
      for (int m = 0; m <= 100; m += step) {
        for (int y = 0; y <= 100; y += step) {
          for (int k = 0; k <= 100; k += step) {
            final cand = CMYK(c, m, y, k);
            final rgb = cand.toRGB();
            final de = deltaE(rgb, [tc, tg, tb]);
            if (de < bestDe) {
              bestDe = de;
              best = cand;
            }
          }
        }
      }
    }
    // refine +/- step
    for (int c = (best.c - step).clamp(0, 100);
        c <= (best.c + step).clamp(0, 100);
        c++) {
      for (int m = (best.m - step).clamp(0, 100);
          m <= (best.m + step).clamp(0, 100);
          m++) {
        for (int y = (best.y - step).clamp(0, 100);
            y <= (best.y + step).clamp(0, 100);
            y++) {
          for (int k = (best.k - step).clamp(0, 100);
              k <= (best.k + step).clamp(0, 100);
              k++) {
            final cand = CMYK(c, m, y, k);
            final rgb = cand.toRGB();
            final de = deltaE(rgb, [tc, tg, tb]);
            if (de < bestDe) {
              bestDe = de;
              best = cand;
            }
          }
        }
      }
    }
    final pred = best.toRGB();
    return ColorMixResult(best, pred, bestDe, bestDe <= gamutThreshold);
  }
}
