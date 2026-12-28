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

  test('packs a surface rain rate through its reflectivity', () {
    // OPERA RATE: mm/h, NaN where dry ("undetect"), the fill outside.
    expect(
      radarLevelsOfRate(
          Float32List.fromList([double.nan, 0, -9999000, 1, 10]),
          noData: -9999000),
      [
        kRadarNoEcho,
        kRadarNoEcho,
        kRadarNoData,
        radarLevelOf(radarDbzOfRate(1)),
        radarLevelOf(radarDbzOfRate(10)),
      ],
    );
    expect(radarLevelsOfRate(Float32List.fromList([-9999000])),
        [kRadarNoData]); // even undeclared
    // Every class's rain lands in its class (0.5 dBZ steps: ~7 % in mm/h).
    for (final (rate, _) in kRadarClasses) {
      for (final r in [rate * 1.08, rate * 1.3]) {
        final level = radarLevelsOfRate(Float32List.fromList([r]))[0];
        expect(radarClassOfRate(radarRateOfDbz(dbzOfLevel(level))),
            radarClassOfRate(r),
            reason: '$r mm/h');
      }
    }
    // 0.05 mm/h is rain the radar saw, below the lowest class: drawn as
    // nothing, but still counted in the averaging.
    final drizzle = radarLevelsOfRate(Float32List.fromList([0.05]))[0];
    expect(drizzle, isNot(kRadarNoEcho));
    expect(radarColorOfLevel(drizzle), 0);
  });

  test("DWD's classes, from 0.1 mm/h, in reflectivity (Marshall-Palmer)", () {
    expect(kRadarClasses, hasLength(15));
    expect(kRadarClasses.first, (0.1, 0x33FFFF));
    expect(kRadarClasses.last, (150, 0x0000FE));
    // Z = 200 R^1.6.
    expect(radarDbzOfRate(1), closeTo(23.01, 0.01));
    expect(radarDbzOfRate(10), closeTo(39.01, 0.01));
    expect(kRadarMinDbz, closeTo(radarDbzOfRate(0.1), 0.01));
    expect(kRadarClassDbz.first, closeTo(kRadarMinDbz, 0.01));
    for (var i = 1; i < kRadarClassDbz.length; i++) {
      expect(kRadarClassDbz[i], greaterThan(kRadarClassDbz[i - 1]));
    }
    expect(kRadarMinRate, 0.1);
    expect(radarRateOfDbz(radarDbzOfRate(3.3)), closeTo(3.3, 1e-9));
  });

  test('colours: nothing below 0.1 mm/h, then flat class colours', () {
    int rgbAt(double mmPerHour) => radarColorOfDbz(radarDbzOfRate(mmPerHour));
    expect(radarColorOfLevel(kRadarNoEcho), 0);
    expect(radarColorOfDbz(kRadarMinDbz - 0.05), 0);
    expect(radarColorOfLevel(kRadarNoData), kRadarNoDataColor);
    // Each class, anywhere in it, is its colour; the edges are sharp.
    for (var k = 0; k < kRadarClasses.length; k++) {
      final (rate, rgb) = kRadarClasses[k];
      final colour = (kRadarAlpha << 24) | rgb;
      expect(rgbAt(rate * 1.001), colour, reason: '$rate mm/h');
      if (k + 1 < kRadarClasses.length) {
        expect(rgbAt(kRadarClasses[k + 1].$1 * 0.999), colour,
            reason: 'just below the next class after $rate mm/h');
      }
    }
    expect(rgbAt(500), (kRadarAlpha << 24) | 0x0000FE);
  });

  test('see-through: the map stays readable under any rain', () {
    for (var level = 1; level < kRadarNoData; level++) {
      final a = radarColorOfLevel(level) >>> 24;
      expect(a == 0 || a == kRadarAlpha, isTrue, reason: 'level $level');
    }
    // A white street under the heaviest rain keeps over a third of its
    // contrast against a black map.
    expect(1 - kRadarAlpha / 255, greaterThan(0.33));
  });

  test('the class of a rain rate (what the smoothed field is drawn with)',
      () {
    expect(radarClassOfRate(0.099), -1);
    expect(radarClassOfRate(0), -1);
    expect(radarClassOfRate(double.nan), -1);
    for (var k = 0; k < kRadarClasses.length; k++) {
      expect(radarClassOfRate(kRadarClasses[k].$1), k);
      if (k + 1 < kRadarClasses.length) {
        expect(radarClassOfRate(kRadarClasses[k + 1].$1 * 0.999), k);
      }
    }
    expect(radarClassOfRate(1000), kRadarClasses.length - 1);
    // The same colours as the levels', away from a class edge.
    final classes = radarClassRgba();
    final table = radarRgbaTable();
    for (final dbz in [8.0, 12.0, 25.5, 40.0, 54.5, 69.5]) {
      final k = radarClassOfRate(radarRateOfDbz(dbz)) * 4;
      final level = radarLevelOf(dbz) * 4;
      expect(classes.sublist(k, k + 4), table.sublist(level, level + 4),
          reason: '$dbz dBZ');
    }
  });

  test('the RGBA table is premultiplied', () {
    final table = radarRgbaTable();
    final level = radarLevelOf(32); // 3-5 mm/h: 0xCCE601
    const a = kRadarAlpha;
    expect(table.sublist(level * 4, level * 4 + 4), [
      (0xCC * a / 255).round(),
      (0xE6 * a / 255).round(),
      (0x01 * a / 255).round(),
      a,
    ]);
    expect(table.sublist(0, 4), [0, 0, 0, 0]);
    final k = radarClassOfRate(4) * 4;
    expect(radarClassRgba().sublist(k, k + 4), table.sublist(level * 4, level * 4 + 4));
  });
}
