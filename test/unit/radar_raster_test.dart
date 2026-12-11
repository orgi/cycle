import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:cycle/core/radar/cloud_geotiff.dart';
import 'package:cycle/core/radar/radar_frame.dart';
import 'package:cycle/core/radar/radar_palette.dart';
import 'package:cycle/core/radar/radar_raster.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final opera = parseCloudGeoTiff(
      File('test/fixtures/opera/opera_dbzh_20261209T2035_head.tiff')
          .readAsBytesSync());
  final level0 = opera.levels[0];
  const munichTile = 5 * 8 + 4; // column 2067, row 2861

  /// Rain of 40 dBZ within 3 km of Munich's cell, no coverage from 6 km west
  /// of it (column 2061), no echo elsewhere.
  int synthetic(int col, int row) {
    if (col < 2061) return kRadarNoData;
    if ((col - 2067).abs() <= 3 && (row - 2861).abs() <= 3) {
      return radarLevelOf(40);
    }
    return kRadarNoEcho;
  }

  Uint8List tileOf(int index, int Function(int, int) f) {
    final tx = index % level0.tilesAcross, ty = index ~/ level0.tilesAcross;
    final t = Uint8List(512 * 512);
    for (var y = 0; y < 512; y++) {
      for (var x = 0; x < 512; x++) {
        t[y * 512 + x] = f(tx * 512 + x, ty * 512 + y);
      }
    }
    return t;
  }

  final frame = RadarFrame(
    time: DateTime.utc(2026, 12, 9, 20, 35),
    image: opera,
    tiles: {const RadarTileKey(0, munichTile): tileOf(munichTile, synthetic)},
  );

  // Zoom 12 (25.5 m a map pixel here); a 200 × 200 picture of 4 map pixels
  // each, ~20 km across, centred on Munich.
  const zoom = 12;
  final mapSize = 256.0 * math.pow(2, zoom);
  double mercX(double lon) => (lon + 180) / 360 * mapSize;
  double mercY(double lat) {
    final s = math.sin(lat * math.pi / 180);
    return (0.5 - math.log((1 + s) / (1 - s)) / (4 * math.pi)) * mapSize;
  }

  const pixelSize = 4.0, side = 200;
  final left = mercX(11.58) - side / 2 * pixelSize;
  final top = mercY(48.14) - side / 2 * pixelSize;

  RadarRasterJob job(RadarFrame f) => RadarRasterJob.of(f, 0,
      mapSize: mapSize,
      left: left,
      top: top,
      pixelSize: pixelSize,
      width: side,
      height: side);

  List<int> rgba(Uint8List out, int x, int y) =>
      out.sublist((y * side + x) * 4, (y * side + x) * 4 + 4);

  List<int> colourOf(int level) {
    final t = radarRgbaTable();
    return level == kRadarNoEcho
        ? [0, 0, 0, 0]
        : t.sublist(level * 4, level * 4 + 4);
  }

  test('rain over Munich is drawn over Munich', () {
    final out = rasterizeRadar(job(frame));
    expect(out, hasLength(side * side * 4));
    expect(rgba(out, side ~/ 2, side ~/ 2), colourOf(radarLevelOf(40)));
    // ~10 km east: no echo, transparent.
    expect(rgba(out, side - 5, side ~/ 2), [0, 0, 0, 0]);
    // ~10 km west: outside the (synthetic) coverage, grey.
    expect(rgba(out, 5, side ~/ 2), colourOf(kRadarNoData));
  });

  /// The exact radar column/row (continuous; a pixel's centre is at +0.5)
  /// under picture pixel [x], [y] of a picture starting at [left0].
  (double, double) colRowOf(
    int x,
    int y, {
    double? left0,
    double size = pixelSize,
  }) {
    final mx = (left0 ?? left) + (x + 0.5) * size;
    final my = top + (y + 0.5) * size;
    final lon = mx / mapSize * 360 - 180;
    final lat =
        90 -
        360 /
            math.pi *
            math.atan(math.exp(-(0.5 - my / mapSize) * 2 * math.pi));
    final (px, py) = opera.projection.forward(lat, lon);
    return (px / 1000, -py / 1000);
  }

  RadarFrame frameOf(int Function(int, int) f, {int tile = munichTile}) =>
      RadarFrame(
        time: frame.time,
        image: opera,
        tiles: {RadarTileKey(0, tile): tileOf(tile, f)},
      );

  test('a smooth field is drawn where it is, exactly', () {
    // Rain rising 0.2 mm/h a radar pixel eastwards and 0.1 southwards.
    // Averaging and the B-spline keep such a field as it is, so each
    // pixel's class is the field's there — up to the 0.5 dBZ packing
    // (±3.6 %), so points that close to a class edge are skipped.
    double field(double col, double row) =>
        5 + (col - 2067) * 0.2 + (row - 2861) * 0.1;
    final out = rasterizeRadar(
      job(frameOf((c, r) => radarLevelOf(
          radarDbzOfRate(field(c.toDouble(), r.toDouble()))))),
    );
    final classes = radarClassRgba();
    var checked = 0;
    for (var y = 0; y < side; y += 3) {
      for (var x = 0; x < side; x += 3) {
        final (col, row) = colRowOf(x, y);
        // Radar pixel centres are at +0.5.
        final rate = field(col - 0.5, row - 0.5);
        if (kRadarClasses.any((c) => (rate / c.$1 - 1).abs() < 0.04)) {
          continue;
        }
        final k = radarClassOfRate(rate) * 4;
        expect(rgba(out, x, y), classes.sublist(k, k + 4),
            reason: 'pixel $x,$y: $rate mm/h');
        checked++;
      }
    }
    expect(checked, greaterThan(3000));
  });

  test('no 1 km pattern: rain alternating pixel by pixel is one colour', () {
    // A checkerboard of 3.8 mm/h and dry radar pixels averages 1.9 mm/h:
    // one class (1-2 mm/h) all over. The B-spline alone ripples ±11 %
    // round the mean, across the 2 mm/h edge — a 1 km grid of dots.
    final wet = radarLevelOf(radarDbzOfRate(3.8));
    final out = rasterizeRadar(
      job(frameOf((c, r) => (c + r).isEven ? wet : kRadarNoEcho)),
    );
    final k = radarClassOfRate(1.9) * 4;
    final colour = radarClassRgba().sublist(k, k + 4);
    for (var y = 0; y < side; y += 2) {
      for (var x = 0; x < side; x += 2) {
        expect(rgba(out, x, y), colour, reason: 'pixel $x,$y');
      }
    }
  });

  for (final dbz in [15.0, 40.0]) {
    test('$dbz dBZ ends at a sharp edge between a wet and a dry radar pixel',
        () {
      // Rain from column 2067 on; drawn at 64 m a picture pixel.
      const fine = 2.5;
      final left0 = mercX(11.58) - side / 2 * fine;
      final out = rasterizeRadar(
        RadarRasterJob.of(
          frameOf((c, r) => c >= 2067 ? radarLevelOf(dbz) : kRadarNoEcho),
          0,
          mapSize: mapSize,
          left: left0,
          top: top,
          pixelSize: fine,
          width: side,
          height: side,
        ),
      );
      const y = 100;
      final row = [for (var x = 0; x < side; x++) rgba(out, x, y)];
      // Nothing, then flat class colours rising to the rain's (through the
      // lower classes first, as on DWD's map) — never a blend in between,
      // and never past the rain's class (no ring of a heavier class round a
      // shower).
      final classColours = [
        for (final dbz in kRadarClassDbz) colourOf(radarLevelOf(dbz + 0.3)),
      ].map((c) => c.toString()).toList();
      final edge = row.indexWhere((p) => p[3] > 0);
      expect(edge, greaterThan(0));
      var lastClass = -1;
      for (var x = 0; x < side; x++) {
        if (x < edge) {
          expect(row[x], [0, 0, 0, 0], reason: 'x $x');
          continue;
        }
        final k = classColours.indexOf(row[x].toString());
        expect(k, greaterThanOrEqualTo(lastClass), reason: 'x $x: ${row[x]}');
        lastClass = k;
      }
      expect(row.last, colourOf(radarLevelOf(dbz)));
      // Light rain's bands reach a few km out (averaged over ~4 km each
      // way, heavier rain's further), as on DWD's map — not more.
      final col = colRowOf(edge, y, left0: left0, size: fine).$1;
      expect(col, inInclusiveRange(dbz < 20 ? 2065.0 : 2062.0, 2067.0));
    });
  }

  test('a lone shower is a round patch, not a 1 km square', () {
    // One radar pixel with 30 dBZ, dry around; drawn at 38 m a picture
    // pixel, 7.6 km across. Taking the radar pixel under each picture pixel
    // (0.18.0, or DWD's own map) draws a square, whose corners reach √2 as
    // far as its sides.
    const fine = 1.5;
    final (c0, r0) = colRowOf(side ~/ 2, side ~/ 2, left0: left, size: 4);
    final wet = (c0.floor(), r0.floor());
    final left0 = mercX(11.58) - side / 2 * fine;
    final top0 = mercY(48.14) - side / 2 * fine;
    final out = rasterizeRadar(
      RadarRasterJob.of(
        frameOf((c, r) => (c, r) == wet ? radarLevelOf(30) : kRadarNoEcho),
        0,
        mapSize: mapSize,
        left: left0,
        top: top0,
        pixelSize: fine,
        width: side,
        height: side,
      ),
    );
    // The farthest drawn pixel (in radar pixels from the wet one's centre)
    // in each 15° sector round it.
    final reach = List.filled(24, 0.0);
    for (var x = 0; x < side; x++) {
      for (var y = 0; y < side; y++) {
        if (rgba(out, x, y)[3] == 0) continue;
        expect(x > 0 && y > 0 && x < side - 1 && y < side - 1, isTrue,
            reason: 'the patch fits the picture');
        final mx = left0 + (x + 0.5) * fine, my = top0 + (y + 0.5) * fine;
        final lon = mx / mapSize * 360 - 180;
        final lat = 90 -
            360 /
                math.pi *
                math.atan(math.exp(-(0.5 - my / mapSize) * 2 * math.pi));
        final (px, py) = opera.projection.forward(lat, lon);
        final dc = px / 1000 - (wet.$1 + 0.5), dr = -py / 1000 - (wet.$2 + 0.5);
        final sector =
            ((math.atan2(dr, dc) + math.pi) / (2 * math.pi) * 24).floor() % 24;
        reach[sector] = math.max(reach[sector], math.sqrt(dc * dc + dr * dr));
      }
    }
    expect(reach.reduce(math.min), greaterThan(0.4));
    // Round: the farthest reach at most 20 % beyond the nearest.
    expect(reach.reduce(math.max) / reach.reduce(math.min), lessThan(1.2));
  });

  test("a neighbouring tile that isn't loaded doesn't fade the rain", () {
    // Rain over the whole tile, whose western edge is column 2048; the tile
    // west of it isn't loaded.
    final left0 = left - 600;
    final out = rasterizeRadar(
      RadarRasterJob.of(
        frameOf((c, r) => radarLevelOf(40)),
        0,
        mapSize: mapSize,
        left: left0,
        top: top,
        pixelSize: pixelSize,
        width: side,
        height: side,
      ),
    );
    var inside = 0, outside = 0;
    for (var y = 0; y < side; y += 5) {
      for (var x = 0; x < side; x += 2) {
        final col = colRowOf(x, y, left0: left0).$1;
        if (col >= 2048.02) {
          expect(
            rgba(out, x, y),
            colourOf(radarLevelOf(40)),
            reason: 'pixel $x,$y',
          );
          inside++;
        } else if (col < 2047.48) {
          expect(rgba(out, x, y), [0, 0, 0, 0], reason: 'pixel $x,$y');
          outside++;
        }
      }
    }
    expect(inside, greaterThan(100));
    expect(outside, greaterThan(100));
  });

  test('a tile not loaded draws nothing', () {
    final empty = RadarFrame(time: frame.time, image: opera);
    expect(rasterizeRadar(job(empty)).every((b) => b == 0), isTrue);
  });

  test('the job only carries the chosen level', () {
    final mixed = frame.withTiles({const RadarTileKey(1, 0): Uint8List(4)});
    expect(job(mixed).tiles.keys, [munichTile]);
    expect(job(mixed).pixelSizeX, 1000);
  });
}
