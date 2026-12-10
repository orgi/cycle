import 'dart:typed_data';

import 'package:cycle/core/radar/radar_palette.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('packs reflectivity, no echo and no coverage into a byte', () {
    expect(radarLevelOf(double.nan), kRadarNoEcho);
    expect(radarLevelOf(-9999000, noData: -9999000), kRadarNoData);
    expect(radarLevelOf(-9999000), kRadarNoData); // even undeclared
    expect(radarLevelOf(-10), 1);
    expect(radarLevelOf(-40), 1); // clamped
    expect(radarLevelOf(10), 41);
    expect(dbzOfLevel(41), 10);
    expect(radarLevelOf(35.5), 92);
    expect(dbzOfLevel(92), 35.5);
    expect(radarLevelOf(500), 254); // clamped, never "no data"
    expect(
      radarLevelsOf(Float32List.fromList([double.nan, 20, -9999000]),
          noData: -9999000),
      [kRadarNoEcho, 61, kRadarNoData],
    );
  });

  test('colours: nothing below the threshold, the scale above it', () {
    expect(radarColorOfLevel(kRadarNoEcho), 0);
    expect(radarColorOfLevel(radarLevelOf(9.5)), 0);
    expect(radarColorOfLevel(radarLevelOf(10)), kRadarColorStops.first.$2);
    expect(radarColorOfLevel(radarLevelOf(70)), kRadarColorStops.last.$2);
    expect(radarColorOfLevel(kRadarNoData), kRadarNoDataColor);
    // Heavier rain is never less opaque.
    var alpha = 0;
    for (var dbz = 10.0; dbz <= 60; dbz += 0.5) {
      final a = radarColorOfLevel(radarLevelOf(dbz)) >>> 24;
      expect(a, greaterThanOrEqualTo(alpha), reason: '$dbz dBZ');
      alpha = a;
    }
  });

  test('the RGBA table is premultiplied', () {
    final table = radarRgbaTable();
    final level = radarLevelOf(32); // a stop: 0xCCFFE14D
    final a = 0xCC;
    expect(table.sublist(level * 4, level * 4 + 4), [
      (0xFF * a / 255).round(),
      (0xE1 * a / 255).round(),
      (0x4D * a / 255).round(),
      a,
    ]);
    expect(table.sublist(0, 4), [0, 0, 0, 0]);
  });
}
