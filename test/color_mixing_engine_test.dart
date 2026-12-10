import 'package:flutter_test/flutter_test.dart';
import 'package:smart_sheet/color/cmyk.dart';
import 'package:smart_sheet/color/color_mixing_engine.dart';

void main() {
  test('forward mix black', () {
    expect(ColorMixingEngine.forwardMix(CMYK(0, 0, 0, 100)), [0, 0, 0]);
  });
  test('forward mix white', () {
    expect(ColorMixingEngine.forwardMix(CMYK(0, 0, 0, 0)), [255, 255, 255]);
  });
  test('forward mix cyan', () {
    expect(ColorMixingEngine.forwardMix(CMYK(100, 0, 0, 0)), [0, 255, 255]);
  });
  test('normalize zero safe', () {
    final n = normalizeTo100(CMYK(0, 0, 0, 0));
    expect(n.c, 0);
    expect(n.m, 0);
    expect(n.y, 0);
    expect(n.k, 0);
  });
  test('normalize sums 100', () {
    final n = normalizeTo100(CMYK(10, 20, 30, 40));
    expect(n.c + n.m + n.y + n.k, 100);
  });
  test('inverse mix black', () {
    final r = ColorMixingEngine.inverseMix([0, 0, 0]);
    expect(r.formula.k, greaterThan(0));
    expect(r.deltaE, lessThan(5));
    expect(r.inGamut, true);
  });
  test('inverse mix white', () {
    final r = ColorMixingEngine.inverseMix([255, 255, 255]);
    expect(r.deltaE, lessThan(5));
  });
  test('component independence', () {
    final a = CMYK(30, 40, 50, 10);
    final b = CMYK(31, 40, 50, 10);
    expect(
        ColorMixingEngine.forwardMix(a)[0] !=
            ColorMixingEngine.forwardMix(b)[0],
        true);
  });
  test('out of gamut detection', () {
    final r = ColorMixingEngine.inverseMix([255, 0, 255]); // magenta-ish bright
    // just ensure no crash and fields valid
    expect(r.deltaE.isFinite, true);
  });
  test('scale invariance', () {
    final base = CMYK(10, 20, 30, 40);
    final norm = normalizeTo100(base);
    final scaled = CMYK(20, 40, 60, 80);
    expect(ColorMixingEngine.forwardMix(base), ColorMixingEngine.forwardMix(norm));
    expect(ColorMixingEngine.forwardMix(base), ColorMixingEngine.forwardMix(scaled));
  });
  test('no division by zero in inverse', () {
    expect(() => ColorMixingEngine.inverseMix([128, 128, 128]), returnsNormally);
  });
  test('reported dark saturated color reaches low deltaE', () {
    final r = ColorMixingEngine.inverseMix([84, 33, 23]);
    expect(r.deltaE, lessThan(5));
    expect(r.inGamut, true);
    final pred = ColorMixingEngine.forwardMix(r.formula);
    expect(ColorMixingEngine.deltaE(pred, r.rgb), lessThan(1));
  });
  test('inverse mix accuracy across multiple colors', () {
    final targets = [
      [0, 0, 0],
      [255, 255, 255],
      [0, 255, 255],
      [255, 0, 0],
      [255, 0, 255],
      [0, 0, 255],
      [128, 128, 128],
      [200, 120, 80],
      [50, 50, 50],
      [180, 60, 40],
      [30, 60, 90],
      [220, 180, 60],
      [240, 200, 150],
      [100, 150, 200],
      [60, 90, 60],
    ];
    for (final t in targets) {
      final r = ColorMixingEngine.inverseMix(t);
      expect(r.deltaE, lessThan(10),
          reason: 'target $t got deltaE ${r.deltaE} '
              'with ${r.formula} -> ${r.rgb}');
      expect(r.rgb, isNotEmpty);
    }
  });
  test('predicted rgb matches displayed formula', () {
    final r = ColorMixingEngine.inverseMix([84, 33, 23]);
    expect(ColorMixingEngine.forwardMix(r.formula), r.rgb);
  });
  test('scale invariance across arbitrary ratios', () {
    final base = CMYK(8, 16, 32, 24);
    final scaled = CMYK(16, 32, 64, 48);
    final halved = CMYK(4, 8, 16, 12);
    final norm = normalizeTo100(base);
    final baseRgb = ColorMixingEngine.forwardMix(base);
    expect(ColorMixingEngine.forwardMix(scaled), baseRgb);
    expect(ColorMixingEngine.forwardMix(halved), baseRgb);
    expect(ColorMixingEngine.forwardMix(norm), baseRgb);
  });
  test('rich black: high K with chromatic CMY stays dark and saturated', () {
    final dark = CMYK(10, 16, 18, 90);
    final rgb = ColorMixingEngine.forwardMix(dark);
    expect(rgb[0], lessThan(120));
    expect(rgb[0] - rgb[1], greaterThan(30));
  });
}
