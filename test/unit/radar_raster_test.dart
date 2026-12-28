import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:cycle/core/radar/cloud_geotiff.dart';
import 'package:cycle/core/radar/radar_frame.dart';
import 'package:cycle/core/radar/radar_grid.dart';
import 'package:cycle/core/radar/radar_palette.dart';
import 'package:cycle/core/radar/radar_raster.dart';
import 'package:cycle/core/weather/precip_grid.dart';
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

  Uint8List draw(RadarRasterJob j) => rasterizeRadar(j).rgba;

  List<int> rgba(Uint8List out, int x, int y) =>
      out.sublist((y * side + x) * 4, (y * side + x) * 4 + 4);

  List<int> colourOf(int level) {
    final t = radarRgbaTable();
    return level == kRadarNoEcho
        ? [0, 0, 0, 0]
        : t.sublist(level * 4, level * 4 + 4);
  }

  test('rain over Munich is drawn over Munich', () {
    final out = draw(job(frame));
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
    final out = draw(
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
    final out = draw(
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
      final out = draw(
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
      // Light rain's bands reach a few radar pixels out (averaged over 2
      // each way, heavier rain's further), as on DWD's map — not more.
      final col = colRowOf(edge, y, left0: left0, size: fine).$1;
      expect(col, inInclusiveRange(dbz < 20 ? 2065.0 : 2062.0, 2067.0));
    });
  }

  test("a small shower keeps its core's class", () {
    // 3 × 3 radar pixels (6 km of OPERA's 2 km rain rate) of 4 mm/h, dry
    // around: averaged 2 pixels each way and through the B-spline, the
    // middle keeps 2.6 mm/h, the 2-3 mm/h class. Averaged 4 each way (what
    // suited 1 km pixels) it was 1.8 — two classes below the rain's.
    final rain = radarLevelOf(radarDbzOfRate(4));
    final out = draw(job(frameOf((c, r) =>
        (c - 2067).abs() <= 1 && (r - 2861).abs() <= 1 ? rain : kRadarNoEcho)));
    final (col, row) = colRowOf(side ~/ 2, side ~/ 2);
    expect((col.floor(), row.floor()), (2067, 2861));
    final k = radarClassOfRate(2.6) * 4;
    expect(rgba(out, side ~/ 2, side ~/ 2), radarClassRgba().sublist(k, k + 4));
  });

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
    final out = draw(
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
    final out = draw(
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
    expect(draw(job(empty)).every((b) => b == 0), isTrue);
  });

  test('the job only carries the chosen level', () {
    final mixed = frame.withTiles({const RadarTileKey(1, 0): Uint8List(4)});
    expect(job(mixed).layers.single.tiles.keys, [munichTile]);
    expect(job(mixed).layers.single.pixelSizeX, 1000);
    expect(rasterizeRadar(job(mixed)).layersUsed, 1);
    expect(rasterizeRadar(job(mixed)).beyondFirst, isTrue); // the grey west
  });

  group('DWD first, OPERA beyond', () {
    // A DWD-like grid (~1 km, latitude/longitude) from [west] eastwards,
    // one tile of 64 × 64 pixels with [f] in it.
    RadarFrame dwdOf(int Function(int, int) f, {double west = 11.58}) {
      final grid = LatLonGrid(
        west: west,
        north: 48.4,
        lonStep: 0.013,
        latStep: 0.009,
        width: 64,
        height: 64,
        tileSize: 64,
        levelCount: 2,
      );
      final t = Uint8List(64 * 64);
      for (var r = 0; r < 64; r++) {
        for (var c = 0; c < 64; c++) {
          t[r * 64 + c] = f(c, r);
        }
      }
      return RadarFrame(
        time: frame.time,
        image: grid,
        provider: RadarProvider.dwd,
        tiles: {const RadarTileKey(0, 0): t},
      );
    }

    RadarRasterJob both(RadarFrame dwd, RadarFrame opera, {PrecipField? precip}) =>
        RadarRasterJob(
          layers: [RadarRasterLayer.of(dwd, 0), RadarRasterLayer.of(opera, 0)],
          mapSize: mapSize,
          left: left,
          top: top,
          pixelSize: pixelSize,
          width: side,
          height: side,
          precip: precip,
        );

    final wet40 = colourOf(radarLevelOf(40));
    const east = side - 5, west = 5, mid = side ~/ 2;

    test("DWD's picture where its grid reaches, OPERA's beyond", () {
      // DWD: rain from Munich eastwards; OPERA: dry everywhere.
      final out = rasterizeRadar(
        both(dwdOf((c, r) => radarLevelOf(40)),
            frameOf((c, r) => kRadarNoEcho)),
      );
      expect(rgba(out.rgba, east, mid), wet40);
      expect(rgba(out.rgba, west, mid), [0, 0, 0, 0]);
      expect(out.beyondFirst, isTrue);
      expect(out.layersUsed, 3);
      // The other way round: OPERA's rain shows beyond DWD's dry grid.
      final other = rasterizeRadar(
        both(dwdOf((c, r) => kRadarNoEcho),
            frameOf((c, r) => radarLevelOf(40))),
      );
      expect(rgba(other.rgba, east, mid), [0, 0, 0, 0]);
      expect(rgba(other.rgba, west, mid), wet40);
    });

    test("where DWD's radars don't reach (−999), OPERA's picture", () {
      // DWD's grid over the whole picture, its western half not covered.
      final out = rasterizeRadar(
        both(
          dwdOf((c, r) => c < 10 ? kRadarNoData : kRadarNoEcho, west: 11.33),
          frameOf((c, r) => radarLevelOf(40)),
        ),
      );
      expect(rgba(out.rgba, west, mid), wet40);
      expect(rgba(out.rgba, east, mid), [0, 0, 0, 0]);
      expect(out.beyondFirst, isTrue);
    });

    test("all inside DWD's coverage: OPERA isn't needed", () {
      final out = rasterizeRadar(
        both(dwdOf((c, r) => radarLevelOf(40), west: 11.33),
            frameOf((c, r) => kRadarNoEcho)),
      );
      expect(rgba(out.rgba, west, mid), wet40);
      expect(out.beyondFirst, isFalse);
      expect(out.layersUsed, 1);
    });

    test('grey only where no radar covers', () {
      final out = rasterizeRadar(
        both(dwdOf((c, r) => kRadarNoEcho), frameOf((c, r) => kRadarNoData)),
      );
      expect(rgba(out.rgba, west, mid), colourOf(kRadarNoData));
      expect(rgba(out.rgba, east, mid), [0, 0, 0, 0]);
    });

    test("DWD's tile still loading: nothing there, not OPERA's picture", () {
      final loading = RadarFrame(
        time: frame.time,
        image: dwdOf((c, r) => 0).image,
        provider: RadarProvider.dwd,
      );
      final out = rasterizeRadar(
        both(loading, frameOf((c, r) => radarLevelOf(40))),
      );
      expect(rgba(out.rgba, east, mid), [0, 0, 0, 0]);
      expect(rgba(out.rgba, west, mid), wet40); // beyond DWD's grid
      expect(out.layersUsed, 2);
    });

    test("DWD's rates are its map's, snow included; OPERA's are read as snow",
        () {
      final everywhere = PrecipField(1, {
        for (var i = 940; i < 990; i++)
          for (var j = 210; j < 260; j++) PrecipPoint(i, j).key: 1.0,
      });
      final out = rasterizeRadar(
        both(dwdOf((c, r) => radarLevelOf(30)),
            frameOf((c, r) => radarLevelOf(30)),
            precip: everywhere),
      );
      List<int> classColour(double mmPerHour) {
        final k = radarClassOfRate(mmPerHour) * 4;
        return radarClassRgba().sublist(k, k + 4);
      }

      expect(rgba(out.rgba, east, mid), classColour(2.7));
      expect(rgba(out.rgba, west, mid), classColour(0.7));
      // Stars on both.
      final xs = [for (var i = 0; i < out.marks.length; i += 3) out.marks[i]];
      expect(xs.any((x) => x < side * pixelSize / 4), isTrue);
      expect(xs.any((x) => x > side * pixelSize * 3 / 4), isTrue);
    });

    test("DWD's 1 km grid is smoothed 4 pixels each way, coarser ones 2", () {
      final dwd = dwdOf((c, r) => 0);
      expect(RadarRasterLayer.of(dwd, 0).smoothRadius, 4);
      expect(RadarRasterLayer.of(dwd, 1).smoothRadius, 2);
      expect(RadarRasterLayer.of(frame, 0).smoothRadius, 2);
      expect(RadarRasterLayer.of(dwd, 0).snowAsRain, isFalse);
      expect(RadarRasterLayer.of(frame, 0).snowAsRain, isTrue);
    });

    test('a smooth field on the 1 km grid is drawn where it is (9 taps)', () {
      // Rain rising 0.15 mm/h a pixel eastwards and 0.1 southwards: the
      // binomial kernel 4 each way and the B-spline keep it as it is.
      final grid = LatLonGrid(
        west: 11.40,
        north: 48.30,
        lonStep: 0.013,
        latStep: 0.009,
        width: 64,
        height: 64,
        tileSize: 64,
        levelCount: 1,
      );
      double field(double col, double row) => 3 + col * 0.15 + row * 0.1;
      final t = Uint8List(64 * 64);
      for (var r = 0; r < 64; r++) {
        for (var c = 0; c < 64; c++) {
          t[r * 64 + c] =
              radarLevelOf(radarDbzOfRate(field(c.toDouble(), r.toDouble())));
        }
      }
      final out = rasterizeRadar(RadarRasterJob(
        layers: [
          RadarRasterLayer.of(
            RadarFrame(
              time: frame.time,
              image: grid,
              provider: RadarProvider.dwd,
              tiles: {const RadarTileKey(0, 0): t},
            ),
            0,
          ),
        ],
        mapSize: mapSize,
        left: left,
        top: top,
        pixelSize: pixelSize,
        width: side,
        height: side,
      ));
      final classes = radarClassRgba();
      var checked = 0;
      for (var y = 0; y < side; y += 3) {
        for (var x = 0; x < side; x += 3) {
          final mx = left + (x + 0.5) * pixelSize;
          final my = top + (y + 0.5) * pixelSize;
          final lon = mx / mapSize * 360 - 180;
          final lat = 90 -
              360 /
                  math.pi *
                  math.atan(math.exp(-(0.5 - my / mapSize) * 2 * math.pi));
          final col = (lon - 11.40) / 0.013, row = (48.30 - lat) / 0.009;
          // Not within the kernel's reach of the grid's edge.
          if (col < 7 || row < 7 || col > 57 || row > 57) continue;
          final rate = field(col - 0.5, row - 0.5);
          if (kRadarClasses.any((c) => (rate / c.$1 - 1).abs() < 0.04)) {
            continue;
          }
          final k = radarClassOfRate(rate) * 4;
          expect(rgba(out.rgba, x, y), classes.sublist(k, k + 4),
              reason: 'pixel $x,$y: $rate mm/h');
          checked++;
        }
      }
      expect(checked, greaterThan(2000));
    });
  });

  group('snow', () {
    // Grid points round Munich (48.14, 11.58) with [share] west of
    // [west] (finest-grid longitude index), [mid] up to [east], 0 beyond.
    PrecipField field(double Function(int lonIndex) share) => PrecipField(1, {
      for (var i = 940; i < 990; i++)
        for (var j = 210; j < 260; j++) PrecipPoint(i, j).key: share(j),
    });
    final everywhere = field((_) => 1);
    final uniform = frameOf((c, r) => radarLevelOf(30)); // 2.7 mm/h of rain

    List<int> classColour(double mmPerHour) {
      final k = radarClassOfRate(mmPerHour) * 4;
      return radarClassRgba().sublist(k, k + 4);
    }

    RadarRasterJob jobWith(RadarFrame f, PrecipField? precip,
            {double? left0, double size = pixelSize}) =>
        RadarRasterJob.of(f, 0,
            mapSize: mapSize,
            left: left0 ?? left,
            top: top,
            pixelSize: size,
            width: side,
            height: side,
            precip: precip);

    (double, double) latLonOf(RadarRasterJob j, double x, double y) {
      final mx = j.left + x, my = j.top + y;
      final lat = 90 -
          360 / math.pi * math.atan(math.exp(-(0.5 - my / mapSize) * 2 * math.pi));
      return (lat, mx / mapSize * 360 - 180);
    }

    test('where it snows, the reflectivity is read as snowfall', () {
      // 30 dBZ is 2.7 mm/h of rain (2-3 mm/h) but 0.7 mm/h of snow's
      // water (Z = 2000 S²: 0.4-1 mm/h) — the class DWD's map shows.
      final rain = rasterizeRadar(jobWith(uniform, null));
      final snow = rasterizeRadar(jobWith(uniform, everywhere));
      final half = rasterizeRadar(jobWith(uniform, field((_) => 0.5)));
      final none = rasterizeRadar(jobWith(uniform, const PrecipField.empty(1)));
      const c = side ~/ 2;
      expect(rgba(rain.rgba, c, c), classColour(2.7));
      expect(rgba(none.rgba, c, c), classColour(2.7));
      expect(rgba(snow.rgba, c, c), classColour(0.7));
      // Half snow, half rain: (2.7 + 0.7) / 2.
      expect(rgba(half.rgba, c, c), classColour(1.7));
      // Snow off: no marks and nothing to ask for.
      expect(rain.markCount, 0);
      expect(rain.wanted, isEmpty);
      // No values yet: drawn as rain, no marks, but it asks for them.
      expect(none.markCount, 0);
      expect(none.wanted, isNotEmpty);
    });

    test('a star in every 14 px square where it snows', () {
      final out = rasterizeRadar(jobWith(uniform, everywhere));
      final squares = (side * pixelSize / 14) * (side * pixelSize / 14);
      expect(out.markCount, inInclusiveRange(squares * 0.95, squares * 1.05));
      for (var i = 2; i < out.marks.length; i += 3) {
        expect(out.marks[i], kRadarMarkSnow);
      }
    });

    test('stars only where it rains, and where enough of it is snow', () {
      // Snow west of 11.50 E, half from 11.50 to 11.65, rain east of it.
      final precip = field((j) => j <= 230 ? 1 : (j <= 233 ? 0.5 : 0));
      final j = jobWith(frameOf(synthetic), precip);
      final out = rasterizeRadar(j);
      expect(out.markCount, greaterThan(0));
      for (var i = 0; i < out.marks.length; i += 3) {
        final x = out.marks[i], y = out.marks[i + 1];
        // On a rain pixel.
        final px = (x / pixelSize).floor(), py = (y / pixelSize).floor();
        expect(rgba(out.rgba, px, py)[3], kRadarAlpha, reason: 'mark $i');
        final (lat, lon) = latLonOf(j, x, y);
        expect(precip.shareAt(lat, lon), greaterThan(0.2), reason: '$lon');
      }

      // Snow everywhere it rains: only stars; mixed: stars and drops.
      final mixed = rasterizeRadar(jobWith(uniform, field((_) => 0.5)));
      final kinds = {for (var i = 2; i < mixed.marks.length; i += 3) mixed.marks[i]};
      expect(kinds, {kRadarMarkSnow.toDouble(), kRadarMarkDrop.toDouble()});
      expect(rasterizeRadar(jobWith(uniform, field((_) => 0))).markCount, 0);
    });

    test('the stars stay put when the map moves', () {
      final a = jobWith(uniform, everywhere);
      final b = jobWith(uniform, everywhere, left0: left + 100.5);
      Set<String> at(RadarRasterJob j) {
        final out = rasterizeRadar(j);
        return {
          for (var i = 0; i < out.marks.length; i += 3)
            // Absolute map pixels, where both pictures overlap.
            if (j.left + out.marks[i] > left + 110 &&
                j.left + out.marks[i] < left + side * pixelSize - 10)
              '${(j.left + out.marks[i]).toStringAsFixed(2)},'
                  '${(j.top + out.marks[i + 1]).toStringAsFixed(2)}',
        };
      }

      final sa = at(a), sb = at(b);
      expect(sa, isNotEmpty);
      expect(sa, sb);
    });

    test('it asks for the grid points round the rain, and only those', () {
      // Rain within 3 km of Munich's radar pixel, none elsewhere.
      final out = rasterizeRadar(
        jobWith(frameOf((c, r) =>
            (c - 2067).abs() <= 3 && (r - 2861).abs() <= 3
                ? radarLevelOf(40)
                : kRadarNoEcho), const PrecipField.empty(1)),
      );
      // The averaged rain reaches ~15 km across: the points round it.
      expect(out.wanted, isNotEmpty);
      expect(out.wanted.length, lessThanOrEqualTo(30));
      for (final key in out.wanted) {
        final p = PrecipPoint.ofKey(key);
        expect((p.latitude - 48.14).abs(), lessThan(0.12), reason: '$p');
        expect((p.longitude - 11.58).abs(), lessThan(0.15), reason: '$p');
      }
      // Dry: nothing to ask for.
      final dry = rasterizeRadar(jobWith(
          frameOf((c, r) => kRadarNoEcho), const PrecipField.empty(1)));
      expect(dry.wanted, isEmpty);
    });
  });
}
