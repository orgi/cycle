import 'dart:io';
import 'dart:typed_data';

import 'package:cycle/core/radar/cloud_geotiff.dart';
import 'package:cycle/core/radar/radar_frame.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // The real OPERA grid: 3800 × 4400 km in 512 px tiles, 8 across.
  final opera = parseCloudGeoTiff(
      File('test/fixtures/opera/opera_dbzh_20261209T2035_head.tiff')
          .readAsBytesSync());

  RadarArea around(double lat, double lon, double halfDeg, double mpp) =>
      RadarArea(
        south: lat - halfDeg,
        west: lon - halfDeg,
        north: lat + halfDeg,
        east: lon + halfDeg,
        metersPerPixel: mpp,
      );

  test('riding zoom near Munich: full resolution, one tile', () {
    // Munich is at column 2067, row 2861 → tile row 5, column 4.
    final r = radarTilesFor(opera, around(48.14, 11.58, 0.01, 2.4));
    expect(r.level, 0);
    expect(r.tiles, [5 * 8 + 4]);
  });

  test('zoomed out, coarser levels save the download', () {
    // ~1 km a screen pixel: 2 km radar pixels are enough.
    expect(radarTilesFor(opera, around(48, 13, 1, 1000)).level, 1);
    // All of Europe at 5 km a pixel: never more than 4 tiles.
    final europe = radarTilesFor(
      opera,
      const RadarArea(
          south: 36, west: -10, north: 66, east: 30, metersPerPixel: 5000),
    );
    expect(europe.level, greaterThanOrEqualTo(2));
    expect(europe.tiles.length, lessThanOrEqualTo(4));
    expect(europe.tiles, isNotEmpty);
  });

  test('too many tiles at a level → a coarser one', () {
    // Germany + Austria at 600 m a pixel would be 4+ full-resolution tiles.
    final r = radarTilesFor(
      opera,
      const RadarArea(
          south: 46, west: 5, north: 55, east: 17.5, metersPerPixel: 600),
      maxTiles: 2,
    );
    expect(r.level, greaterThan(0));
    expect(r.tiles.length, lessThanOrEqualTo(2));
  });

  test('outside the composite there is nothing to load', () {
    expect(radarTilesFor(opera, around(40.7, -74, 0.5, 50)).tiles, isEmpty);
  });

  test('frames are immutable; withTiles adds', () {
    final frame = RadarFrame(time: DateTime.utc(2026, 12, 9, 20, 35), image: opera);
    final more = frame.withTiles({const RadarTileKey(0, 44): Uint8List(4)});
    expect(frame.tiles, isEmpty);
    expect(more.tiles.keys, [const RadarTileKey(0, 44)]);
    expect(() => more.tiles[const RadarTileKey(0, 1)] = Uint8List(1),
        throwsUnsupportedError);
  });
}
