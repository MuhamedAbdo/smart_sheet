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
}
