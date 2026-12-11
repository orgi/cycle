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

  test('a smooth field: each pixel blends the radar pixels around it', () {
    // Rain rising 1.5 dBZ a radar pixel eastwards and 0.5 southwards. The
    // blend of the four radar pixels around a point gives such a field
    // exactly; taking the one under it (0.18.0) was off by up to 1 dBZ, in
    // 1 km squares.
    double field(double col, double row) =>
        20 + (col - 2057) * 1.5 + (row - 2851) * 0.5;
    final out = rasterizeRadar(
      job(frameOf((c, r) => radarLevelOf(field(c.toDouble(), r.toDouble())))),
    );
    final ramp = radarRgbaRamp();
    for (var y = 0; y < side; y += 3) {
      for (var x = 0; x < side; x += 3) {
        final (col, row) = colRowOf(x, y);
        // Radar pixel centres are at +0.5.
        final i = radarRampIndexOf(field(col - 0.5, row - 0.5));
        final got = rgba(out, x, y);
        // Within 0.2 dBZ.
        final near = [
          for (var j = i - 2; j <= i + 2; j++)
            ramp.sublist(j * 4, j * 4 + 4).toString(),
        ];
        expect(near, contains(got.toString()), reason: 'pixel $x,$y');
      }
    }
  });

  test(
    'the rain ends softly, between a radar pixel with rain and one without',
    () {
      // Light rain (15 dBZ) from column 2067 on; drawn at 25 m a picture pixel.
      const fine = 1.0;
      final out = rasterizeRadar(
        RadarRasterJob.of(
          frameOf((c, r) => c >= 2067 ? radarLevelOf(15) : kRadarNoEcho),
          0,
          mapSize: mapSize,
          left: mercX(11.58) - side / 2 * fine,
          top: top,
          pixelSize: fine,
          width: side,
          height: side,
        ),
      );
      final full = radarRgbaTable()[radarLevelOf(15) * 4 + 3];
      const y = 100;
      final alphas = [for (var x = 0; x < side; x++) rgba(out, x, y)[3]];
      // Never less opaque eastwards; from nothing to the full colour…
      for (var x = 1; x < side; x++) {
        expect(alphas[x], greaterThanOrEqualTo(alphas[x - 1]), reason: 'x $x');
      }
      expect(alphas.first, 0);
      expect(alphas.last, full);
      // …over several pixels, starting faint (no colour jumps in at 40 %).
      expect(
        alphas.where((a) => a > 0 && a < full / 2).length,
        greaterThanOrEqualTo(2),
      );
      // Between the two radar pixels' centres.
      for (var x = 0; x < side; x++) {
        final col = colRowOf(
          x,
          y,
          left0: mercX(11.58) - side / 2 * fine,
          size: fine,
        ).$1;
        if (col < 2066.5) expect(alphas[x], 0, reason: 'x $x');
        if (col > 2067.5) expect(alphas[x], full, reason: 'x $x');
      }
    },
  );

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
