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

  test('see-through: the map stays readable under any rain', () {
    for (final (dbz, argb) in kRadarColorStops) {
      expect(argb >>> 24, lessThanOrEqualTo(kRadarMaxAlpha), reason: '$dbz');
    }
    for (var level = 1; level < kRadarNoData; level++) {
      expect(
        radarColorOfLevel(level) >>> 24,
        lessThanOrEqualTo(kRadarMaxAlpha),
      );
    }
    // A white street under the heaviest rain keeps over a third of its
    // contrast against a black map.
    expect(1 - kRadarMaxAlpha / 255, greaterThan(0.33));
  });

  test('the edge fades in over the first dBZ above the threshold', () {
    expect(radarFadeOf(kRadarNoEchoDbz), 0);
    expect(radarFadeOf(kRadarMinDbz), 0);
    expect(radarFadeOf(kRadarMinDbz + kRadarFadeDbz / 2), 0.5);
    expect(radarFadeOf(kRadarMinDbz + kRadarFadeDbz), 1);
    expect(radarFadeOf(60), 1);
    expect(kRadarNoEchoDbz, lessThan(kRadarMinDbz));
  });

  test('the ramp: the scale every 0.1 dBZ, faded in at the edge', () {
    final ramp = radarRgbaRamp();
    final table = radarRgbaTable();
    List<int> at(double dbz) {
      final i = radarRampIndexOf(dbz) * 4;
      return ramp.sublist(i, i + 4);
    }

    expect(ramp, hasLength(kRadarRampLength * 4));
    expect(at(kRadarMinDbz), [0, 0, 0, 0]);
    // Past the fade, a level's colour.
    for (final dbz in [12.0, 25.5, 40.0, 54.5, 70.0]) {
      final level = radarLevelOf(dbz) * 4;
      expect(at(dbz), table.sublist(level, level + 4), reason: '$dbz');
    }
    expect(at(90), at(70));
    // Halfway through the fade, half as opaque.
    final full = radarColorOfDbz(kRadarMinDbz + kRadarFadeDbz / 2) >>> 24;
    expect(at(kRadarMinDbz + kRadarFadeDbz / 2)[3], (full / 2).round());
    // Never less opaque for heavier rain.
    for (var i = 1; i < kRadarRampLength; i++) {
      expect(
        ramp[i * 4 + 3],
        greaterThanOrEqualTo(ramp[i * 4 - 1]),
        reason: 'entry $i',
      );
    }
  });

  test('the RGBA table is premultiplied', () {
    final table = radarRgbaTable();
    final level = radarLevelOf(32); // a stop: 0x8CFFE14D
    final a = 0x8C;
    expect(table.sublist(level * 4, level * 4 + 4), [
      (0xFF * a / 255).round(),
      (0xE1 * a / 255).round(),
      (0x4D * a / 255).round(),
      a,
    ]);
    expect(table.sublist(0, 4), [0, 0, 0, 0]);
  });
}
