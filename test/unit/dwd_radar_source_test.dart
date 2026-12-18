import 'dart:io';
import 'dart:typed_data';

import 'package:cycle/core/radar/cloud_geotiff.dart';
import 'package:cycle/core/radar/dwd_radar_source.dart';
import 'package:cycle/core/radar/radar_frame.dart';
import 'package:cycle/core/radar/radar_palette.dart';
import 'package:cycle/core/radar/radar_source.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../support/test_cog.dart';

void main() {
  final munich = File(
    'test/fixtures/dwd/rv_20261214T2100_munich.tiff',
  ).readAsBytesSync();
  final graz = File(
    'test/fixtures/dwd/rv_20261214T2100_graz.tiff',
  ).readAsBytesSync();
  final referenceTime = File(
    'test/fixtures/dwd/reference_time.json',
  ).readAsBytesSync();
  final grid = DwdRadarSource.grid;

  /// The tile of [grid] at full resolution holding [lat], [lon], and the
  /// pixel within it.
  (RadarTileKey, int) pixelOf(double lat, double lon) {
    final col = ((lon - 1.47) / 0.013).floor();
    final row = ((56.21 - lat) / 0.009).floor();
    final key = RadarTileKey(0, (row ~/ 256) * 6 + col ~/ 256);
    return (key, (row % 256) * 256 + col % 256);
  }

  double rateOf(int level) => radarRateOfDbz(dbzOfLevel(level));

  group('the grid', () {
    test('~1 km tiles of 256 px, coarser levels halving it', () {
      expect(
        [for (final l in grid.levels) (l.width, l.height)],
        [(1326, 1167), (663, 584), (332, 292), (166, 146)],
      );
      expect([for (final l in grid.levels) l.tilesAcross], [6, 3, 2, 1]);
      expect([for (final l in grid.levels) l.tilesDown], [5, 3, 2, 1]);
      // 0.013° east-west at 48° N.
      expect(grid.pixelMetersOf(0, 48), closeTo(969, 1));
      expect(grid.pixelMetersOf(1, 48), closeTo(1938, 2));
    });

    test('a tile at the grid edge is cut there', () {
      final last = grid.tileBox(0, 29); // bottom-right
      expect(last.width, 1326 - 5 * 256);
      expect(last.height, 1167 - 4 * 256);
      expect(last.east, closeTo(1.47 + 1326 * 0.013, 1e-9));
      expect(last.south, closeTo(56.21 - 1167 * 0.009, 1e-9));
      final first = grid.tileBox(0, 0);
      expect((first.west, first.north), (1.47, 56.21));
      expect(first.width, 256);
    });

    test('riding near Munich: one full-resolution tile', () {
      final r = radarTilesFor(
        grid,
        const RadarArea(
          south: 48.13,
          west: 11.57,
          north: 48.15,
          east: 11.59,
          metersPerPixel: 2.4,
        ),
        maxTiles: RadarProvider.dwd.maxTiles,
      );
      expect(r.level, 0);
      expect(r.tiles, [pixelOf(48.14, 11.58).$1.index]);
    });

    test('zoomed out: coarser; beyond the grid: nothing', () {
      final germany = radarTilesFor(
        grid,
        const RadarArea(
          south: 47,
          west: 5,
          north: 55,
          east: 15,
          metersPerPixel: 2000,
        ),
        maxTiles: RadarProvider.dwd.maxTiles,
      );
      expect(germany.level, greaterThan(0));
      expect(germany.tiles.length, lessThanOrEqualTo(6));
      expect(
        radarTilesFor(
          grid,
          const RadarArea(
            south: 38.6,
            west: -9.2,
            north: 38.8,
            east: -9.0,
            metersPerPixel: 10,
          ),
        ).tiles,
        isEmpty,
      );
    });
  });

  group('readGeographicTiff', () {
    test("a real answer of DWD's map server", () {
      final r = readGeographicTiff(munich);
      expect((r.width, r.height), (65, 61));
      expect(r.west, closeTo(11.1902, 1e-4));
      expect(r.north, closeTo(48.4148, 1e-4));
      expect(r.lonStep, closeTo(0.012895, 1e-6));
      expect(r.latStep, closeTo(0.008659, 1e-6));
      expect(r.noData, 4294967296);
      // Rain over Munich at 21:00 UTC on 14 Dec 2026 (DWD's map: light).
      expect(r.at(48.14, 11.58), inInclusiveRange(0.005, 0.05));
      expect(r.at(47.0, 11.58), isNull); // beyond the answer
      // Graz: beyond DWD's radars (-999).
      expect(readGeographicTiff(graz).at(47.05, 15.45), -999);
    });

    for (final (name, tile, deflate, littleEndian, transform) in [
      ('tiled, Deflate, big-endian', 16, true, false, true),
      ('in strips, uncompressed', null, false, false, true),
      ('little-endian, tie point and scale', 8, true, true, false),
    ]) {
      test('round-trips: $name', () {
        double f(int c, int r) => c * 100.0 + r;
        final r = readGeographicTiff(
          buildTestGeographicTiff(
            width: 21,
            height: 13,
            tile: tile,
            deflate: deflate,
            littleEndian: littleEndian,
            transform: transform,
            sample: f,
          ),
        );
        expect((r.width, r.height), (21, 13));
        for (var row = 0; row < 13; row++) {
          for (var col = 0; col < 21; col++) {
            final lat = 48.5 - (row + 0.5) * 0.009;
            final lon = 11.0 + (col + 0.5) * 0.013;
            expect(r.at(lat, lon), f(col, row), reason: '$col,$row');
          }
        }
        expect(r.at(48.5 + 0.001, 11.05), isNull);
        expect(r.at(48.45, 11.0 + 21 * 0.013 + 0.001), isNull);
      });
    }

    test("anything it can't read is a FormatException", () {
      double f(int c, int r) => 0;
      for (final bytes in [
        buildTestGeographicTiff(modelType: 1, sample: f), // projected
        buildTestGeographicTiff(geographicType: 4258, sample: f),
        Uint8List.sublistView(munich, 0, 1000), // cut short
        Uint8List.fromList(
          '<?xml version="1.0"?><ows:ExceptionReport/>'.codeUnits,
        ), // the server's error
        Uint8List(0),
      ]) {
        expect(() => readGeographicTiff(bytes), throwsFormatException);
      }
    });
  });

  group('the newest time', () {
    test('asked at a fixed point, never the rider\'s', () async {
      final asked = <Uri>[];
      final source = DwdRadarSource(
        client: MockClient((request) async {
          asked.add(request.url);
          return http.Response.bytes(referenceTime, 200);
        }),
      );
      final found = await source.newest(DateTime.utc(2026, 12, 15, 22, 9));
      expect(found!.time, DateTime.utc(2026, 12, 15, 22, 5));
      expect(found.grid, same(grid));
      final uri = asked.single;
      expect(uri.host, 'maps.dwd.de');
      expect(uri.queryParameters['request'], 'GetFeatureInfo');
      expect(uri.queryParameters['layers'], 'dwd:Niederschlagsradar');
      expect(uri.queryParameters['bbox'], '10.49,50.99,10.51,51.01');
      // The analysis' time, not the layer's "current" time (a forecast).
      expect(found.time, isNot(DateTime.utc(2026, 12, 15, 22, 10)));
    });

    test('none newer than the one shown: null', () async {
      final source = DwdRadarSource(
        client: MockClient(
          (_) async => http.Response.bytes(referenceTime, 200),
        ),
      );
      final now = DateTime.utc(2026, 12, 15, 22, 9);
      expect(
        await source.newest(now, after: DateTime.utc(2026, 12, 15, 22, 5)),
        isNull,
      );
      expect(
        await source.newest(now, after: DateTime.utc(2026, 12, 15, 22)),
        isNotNull,
      );
    });

    test(
      'errors: server/network "unreachable", other answers unreadable',
      () async {
        Future<Object?> outcome(MockClientHandler h) async {
          try {
            await DwdRadarSource(
              client: MockClient(h),
            ).newest(DateTime.utc(2026));
            return null;
          } catch (e) {
            return e;
          }
        }

        expect(
          await outcome((_) async => http.Response('', 500)),
          isA<RadarUnreachable>(),
        );
        expect(
          await outcome((_) async => throw http.ClientException('down')),
          isA<RadarUnreachable>(),
        );
        expect(
          await outcome((_) async => http.Response('', 404)),
          isA<FormatException>(),
        );
        expect(
          await outcome((_) async => http.Response('{"features":[]}', 200)),
          isA<FormatException>(),
        );
        expect(
          await outcome((_) async => http.Response('<html>', 200)),
          isA<FormatException>(),
        );
      },
    );
  });

  group('a tile', () {
    final time = DateTime.utc(2026, 12, 14, 21);

    test(
      'the request: its box and time, a size only below full resolution',
      () {
        final source = DwdRadarSource();
        final full = source.tileUri(time, const RadarTileKey(0, 21));
        final s = Uri.decodeComponent(full.toString());
        final b = grid.tileBox(0, 21);
        expect(full.path, '/geoserver/wcs');
        expect(s, contains('coverageId=dwd__Niederschlagsradar'));
        expect(s, contains('subset=Lat(${b.south},${b.north})'));
        expect(s, contains('subset=Long(${b.west},${b.east})'));
        expect(s, contains('subset=time("2026-12-14T21:00:00.000Z")'));
      // An observed picture is its own analysis.
      expect(s, contains('subset=REFERENCE_TIME("2026-12-14T21:00:00.000Z")'));
        expect(s, contains('geotiff:compression=Deflate'));
        expect(s, isNot(contains('scaleSize')));
        final coarse = Uri.decodeComponent(
          source.tileUri(time, const RadarTileKey(2, 3)).toString(),
        );
        final c = grid.tileBox(2, 3);
        expect(c.width, 332 - 256);
        expect(coarse, contains('scaleSize=i(${c.width}),j(${c.height})'));
      },
    );

    test(
      "a real answer: rain over Munich, read into the tile's pixels",
      () async {
        final (key, munichPixel) = pixelOf(48.14, 11.58);
        final source = DwdRadarSource(
          client: MockClient((_) async => http.Response.bytes(munich, 200)),
        );
        final tile = await source.tile(time, grid, key);
        expect(tile, hasLength(256 * 256));
        // The answer's value at the pixel's centre, in mm/h.
        final answer = readGeographicTiff(munich);
        final col = ((11.58 - 1.47) / 0.013).floor();
        final row = ((56.21 - 48.14) / 0.009).floor();
        final mmh =
            answer.at(
              56.21 - (row + 0.5) * 0.009,
              1.47 + (col + 0.5) * 0.013,
            )! *
            12;
        expect(mmh, greaterThan(0.1));
        // Packed to 0.5 dBZ: within ~4 %.
        expect(rateOf(tile[munichPixel]) / mmh, closeTo(1, 0.04));
        // Beyond the answer's box: no coverage; within it, rain and dry.
        expect(tile[0], kRadarNoData);
        final counts = <String, int>{};
        for (final v in tile) {
          final k = v == kRadarNoData
              ? 'none'
              : (v == kRadarNoEcho ? 'dry' : 'wet');
          counts[k] = (counts[k] ?? 0) + 1;
        }
        expect(counts['wet'], greaterThan(500));
        expect(counts['dry'], greaterThan(200));
      },
    );

    test('values: mm in 5 minutes ×12; -999 and no data not covered', () {
      // A synthetic answer over the Munich tile's first 4 × 4 pixels.
      final b = grid.tileBox(0, 21);
      final values = [0.1, 0.0, -0.001, -999.0, 4294967296.0, 2.5];
      final answer = readGeographicTiff(
        buildTestGeographicTiff(
          width: 6,
          height: 1,
          west: b.west,
          north: b.north,
          lonStep: 0.013,
          latStep: 0.009,
          sample: (c, r) => values[c],
        ),
      );
      final tile = DwdRadarSource.packTile(answer, const RadarTileKey(0, 21));
      expect(rateOf(tile[0]), closeTo(1.2, 0.05)); // 0.1 mm / 5 min
      expect(tile[1], kRadarNoEcho);
      expect(tile[2], kRadarNoEcho);
      expect(tile[3], kRadarNoData);
      expect(tile[4], kRadarNoData);
      expect(rateOf(tile[5]), closeTo(30, 1.2));
      expect(tile[256], kRadarNoData); // the row below: not in the answer
    });

    test(
      'errors: 5xx unreachable, an unreadable answer a FormatException',
      () async {
        Future<Object?> outcome(http.Response r) async {
          try {
            await DwdRadarSource(
              client: MockClient((_) async => r),
            ).tile(time, grid, const RadarTileKey(0, 21));
            return null;
          } catch (e) {
            return e;
          }
        }

        expect(await outcome(http.Response('', 503)), isA<RadarUnreachable>());
        expect(await outcome(http.Response('', 400)), isA<FormatException>());
        expect(
          await outcome(http.Response('<ows:ExceptionReport/>', 200)),
          isA<FormatException>(),
        );
      },
    );
  });
}
