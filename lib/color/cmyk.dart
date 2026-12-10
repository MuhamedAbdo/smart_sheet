class CMYK {
  final int c, m, y, k;

  CMYK(this.c, this.m, this.y, this.k);

  List<int> toRGB() {
    int total = c + m + y + k;
    if (total == 0) return [255, 255, 255];
    double cf = c / total;
    double mf = m / total;
    double yf = y / total;
    double kf = k / total;

    double r = 255 * (1 - cf) * (1 - kf);
    double g = 255 * (1 - mf) * (1 - kf);
    double b = 255 * (1 - yf) * (1 - kf);

    return [
      r.round().clamp(0, 255).toInt(),
      g.round().clamp(0, 255).toInt(),
      b.round().clamp(0, 255).toInt(),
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
