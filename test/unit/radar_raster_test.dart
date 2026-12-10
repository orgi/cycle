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

  test('every pixel shows the radar pixel under its centre', () {
    // Exact per-pixel projection against the interpolated one: they may
    // only differ right at a radar pixel's edge.
    final out = rasterizeRadar(job(frame));
    final rnd = math.Random(7);
    var checked = 0;
    for (var n = 0; n < 2000; n++) {
      final x = rnd.nextInt(side), y = rnd.nextInt(side);
      final mx = left + (x + 0.5) * pixelSize, my = top + (y + 0.5) * pixelSize;
      final lon = mx / mapSize * 360 - 180;
      final lat = 90 -
          360 / math.pi * math.atan(math.exp(-(0.5 - my / mapSize) * 2 * math.pi));
      final (px, py) = opera.projection.forward(lat, lon);
      final col = px / 1000, row = -py / 1000;
      final edge = (col - col.round()).abs() < 0.02 ||
          (row - row.round()).abs() < 0.02;
      if (edge) continue;
      expect(rgba(out, x, y), colourOf(synthetic(col.floor(), row.floor())),
          reason: 'pixel $x,$y');
      checked++;
    }
    expect(checked, greaterThan(1800));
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
