import 'dart:io';
import 'dart:typed_data';

import 'package:cycle/core/radar/cloud_geotiff.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/test_cog.dart';

/// The first 30 726 bytes of a real OPERA DBZH composite (2026-12-09 20:35
/// UTC): the header plus the coarsest overview's only tile. © EUMETNET,
/// CC BY 4.0 — see test/fixtures/opera/README.md.
Uint8List _realHead() => File(
        'test/fixtures/opera/opera_dbzh_20261209T2035_head.tiff')
    .readAsBytesSync();

void main() {
  group('real OPERA file', () {
    test('header: levels, grid, projection, no-data', () {
      final tiff = parseCloudGeoTiff(_realHead());
      expect(
        [for (final l in tiff.levels) (l.width, l.height)],
        [(3800, 4400), (1900, 2200), (950, 1100), (475, 550), (237, 275)],
      );
      expect(tiff.levels.every((l) => l.tileWidth == 512 && l.tileHeight == 512),
          isTrue);
      expect(tiff.levels[0].tileOffsets, hasLength(8 * 9));
      expect(tiff.samplesPerPixel, 2);
      expect(tiff.compression, 8);
      expect(tiff.pixelSizeX, 1000);
      expect(tiff.pixelSizeY, 1000);
      expect(tiff.originX, closeTo(0, 0.001));
      expect(tiff.originY, closeTo(0, 0.001));
      expect(tiff.projection.centerLatitude, 55);
      expect(tiff.projection.centerLongitude, 10);
      expect(tiff.projection.falseEasting, 1950000);
      expect(tiff.projection.falseNorthing, -2100000);
      expect(tiff.noData, -9999000);
      // Overview pixels cover the same extent (GDAL: extent / width).
      expect(tiff.pixelSizeXOf(4), closeTo(3800000 / 237, 1e-9));
      expect(tiff.pixelSizeYOf(4), closeTo(16000, 1e-9));
    });

    test('a header cut short asks for more bytes', () {
      final head = _realHead();
      expect(
        () => parseCloudGeoTiff(Uint8List.sublistView(head, 0, 600)),
        throwsA(isA<CogNeedsMoreBytes>()
            .having((e) => e.needed, 'needed', greaterThan(600))),
      );
    });

    test('decodes the coarsest tile: rain, no echo and no coverage', () {
      final head = _realHead();
      final tiff = parseCloudGeoTiff(head);
      final level = tiff.levels[4];
      final offset = level.tileOffsets.single;
      final count = level.tileByteCounts.single;
      final values = decodeCogTile(
          tiff, level, Uint8List.sublistView(head, offset, offset + count));
      double at(int col, int row) => values[row * level.tileWidth + col];
      // Reference values read with an independent (Python) decoder.
      expect(at(129, 178), 19.0); // near Munich
      expect(at(151, 177), 17.5); // near Vienna
      expect(at(126, 42), 35.0);
      expect(at(0, 0), -9999000); // outside the radar coverage
      expect(at(121, 141).isNaN, isTrue); // covered, nothing detected
    });
  });

  group('synthetic COG', () {
    double sample(int col, int row) => col == row ? double.nan : col + row / 100;

    test('round-trips every tile of every level', () {
      final tiff = parseCloudGeoTiff(buildTestCog(sample: sample));
      final bytes = buildTestCog(sample: sample);
      expect([for (final l in tiff.levels) (l.width, l.height)],
          [(64, 48), (32, 24), (16, 12)]);
      final level = tiff.levels[0];
      for (var t = 0; t < level.tileOffsets.length; t++) {
        final values = decodeCogTile(
          tiff,
          level,
          Uint8List.sublistView(bytes, level.tileOffsets[t],
              level.tileOffsets[t] + level.tileByteCounts[t]),
        );
        final tx = t % level.tilesAcross, ty = t ~/ level.tilesAcross;
        for (var y = 0; y < 16; y++) {
          for (var x = 0; x < 16; x++) {
            final col = tx * 16 + x, row = ty * 16 + y;
            final v = values[y * 16 + x];
            if (col == row) {
              expect(v.isNaN, isTrue);
            } else {
              expect(v, closeTo(sample(col, row), 1e-4));
            }
          }
        }
      }
    });

    test('a long header needs a second, longer read', () {
      final bytes = buildTestCog(sample: sample, gap: 20000);
      expect(() => parseCloudGeoTiff(Uint8List.sublistView(bytes, 0, 16384)),
          throwsA(isA<CogNeedsMoreBytes>()));
      expect(parseCloudGeoTiff(bytes).levels, hasLength(3));
    });

    test('rejects files it would draw wrongly', () {
      expect(
        () => parseCloudGeoTiff(buildTestCog(sample: sample, coordTransform: 1)),
        throwsFormatException,
      );
      final big = buildTestCog(sample: sample)..[2] = 43;
      expect(() => parseCloudGeoTiff(big), throwsFormatException);
      expect(() => parseCloudGeoTiff(Uint8List.fromList(List.filled(64, 0))),
          throwsFormatException);
    });
  });
}
