import 'dart:math';

class CMYK {
  final int c, m, y, k;

  CMYK(this.c, this.m, this.y, this.k);

  List<int> toRGB() {
    final s = c + m + y;
    final t = s + k;
    if (t == 0) return [255, 255, 255];
    if (s == 0) return [0, 0, 0];

    final hc = c / s;
    final hm = m / s;
    final hy = y / s;
    final lightness = s / t;

    const p = 5.0;
    final ar = pow(1 - hc, p).toDouble();
    final ag = pow(1 - hm, p).toDouble();
    final ab = pow(1 - hy, p).toDouble();
    final mx = max(ar, max(ag, ab));

    return [
      (255 * lightness * ar / mx).round().clamp(0, 255).toInt(),
      (255 * lightness * ag / mx).round().clamp(0, 255).toInt(),
      (255 * lightness * ab / mx).round().clamp(0, 255).toInt(),
    ];
  }

  String toHex() {
    List<int> rgb = toRGB();
    return '#${rgb[0].toRadixString(16).padLeft(2, '0')}'
            '${rgb[1].toRadixString(16).padLeft(2, '0')}'
            '${rgb[2].toRadixString(16).padLeft(2, '0')}'
        .toUpperCase();
  }

  @override
  String toString() => 'C:$c% M:$m% Y:$y% K:$k%';
}
