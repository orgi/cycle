import 'dart:math' as math;
import 'dart:typed_data';

import '../weather/precip_grid.dart';
import 'radar_frame.dart';
import 'radar_grid.dart';
import 'radar_palette.dart';

/// One radar's part of a picture: its grid at the chosen level, the tiles
/// loaded so far, how far it's smoothed and how its snow is read — plain
/// data, so it can be sent to an isolate.
class RadarRasterLayer {
  RadarRasterLayer({
    required this.projection,
    required this.originX,
    required this.originY,
    required this.pixelSizeX,
    required this.pixelSizeY,
    required this.gridWidth,
    required this.gridHeight,
    required this.tileWidth,
    required this.tileHeight,
    required this.tilesAcross,
    required this.tiles,
    this.smoothRadius = 2,
    this.snowAsRain = true,
  });

  /// [frame]'s tiles at [level].
  factory RadarRasterLayer.of(RadarFrame frame, int level) {
    final image = frame.image;
    final l = image.levels[level];
    return RadarRasterLayer(
      projection: image.projection,
      originX: image.originX,
      originY: image.originY,
      pixelSizeX: image.pixelSizeXOf(level),
      pixelSizeY: image.pixelSizeYOf(level),
      gridWidth: l.width,
      gridHeight: l.height,
      tileWidth: l.tileWidth,
      tileHeight: l.tileHeight,
      tilesAcross: l.tilesAcross,
      tiles: {
        for (final e in frame.tiles.entries)
          if (e.key.level == level) e.key.index: e.value,
      },
      smoothRadius: frame.provider.smoothRadiusAt(level),
      snowAsRain: frame.provider.snowAsRain,
    );
  }

  final RadarProjection projection;
  final double originX;
  final double originY;
  final double pixelSizeX;
  final double pixelSizeY;
  final int gridWidth;
  final int gridHeight;
  final int tileWidth;
  final int tileHeight;
  final int tilesAcross;

  /// Packed tiles of that level by index; a missing one draws nothing.
  final Map<int, Uint8List> tiles;

  /// How far rain is averaged, in pixels each way (binomial kernel, σ =
  /// √(radius / 2) pixels).
  final int smoothRadius;

  /// Its rate is the reflectivity read as rain: where it snows, it's read
  /// as snowfall instead ([RadarProvider.snowAsRain]).
  final bool snowAsRain;
}

/// Everything needed to draw one radar picture in the map's Web-Mercator
/// pixels — plain data, so it can be sent to an isolate.
class RadarRasterJob {
  RadarRasterJob({
    required this.layers,
    required this.mapSize,
    required this.left,
    required this.top,
    required this.pixelSize,
    required this.width,
    required this.height,
    this.precip,
  });

  /// The radars to draw, first first: a place is drawn from the first one
  /// that covers it (DWD's, then OPERA's beyond its reach).
  final List<RadarRasterLayer> layers;

  /// The map: its size in pixels at the zoom level (256 · 2^zoom), the map
  /// pixel of the picture's top-left corner, and map pixels per picture pixel.
  final double mapSize;
  final double left;
  final double top;
  final double pixelSize;

  /// The picture's size in pixels.
  final int width;
  final int height;

  /// How much of the precipitation is snow, or null to draw everything as
  /// rain with no marks (the snow is switched off).
  final PrecipField? precip;

  /// The job for [frame]'s tiles at [level].
  factory RadarRasterJob.of(
    RadarFrame frame,
    int level, {
    required double mapSize,
    required double left,
    required double top,
    required double pixelSize,
    required int width,
    required int height,
    PrecipField? precip,
  }) => RadarRasterJob(
    layers: [RadarRasterLayer.of(frame, level)],
    mapSize: mapSize,
    left: left,
    top: top,
    pixelSize: pixelSize,
    width: width,
    height: height,
    precip: precip,
  );
}

/// A drawn radar picture.
class RadarRaster {
  RadarRaster(
    this.rgba,
    this.marks,
    this.wanted, {
    this.beyondFirst = false,
    this.layersUsed = 0,
  });

  /// Premultiplied RGBA bytes (`width × height × 4`).
  final Uint8List rgba;

  /// Where snow falls: three numbers a mark — x and y in map pixels from the
  /// picture's top-left corner, and the kind ([kRadarMarkSnow] or
  /// [kRadarMarkDrop], the drops between stars where it's mixed).
  final Float32List marks;

  /// The grid points ([PrecipPoint.key]) whose snow share matters here:
  /// those around places where it rains or snows (empty without
  /// [RadarRasterJob.precip]).
  final Int32List wanted;

  /// Some of the picture is beyond the first layer's coverage (or grid):
  /// the next radar is needed there.
  final bool beyondFirst;

  /// Which layers drew something (covered, rain or not): bit i = layer i.
  final int layersUsed;

  int get markCount => marks.length ~/ 3;
}

const int kRadarMarkSnow = 1, kRadarMarkDrop = 2;

/// Draws [job]: the picture, and where snow falls ([RadarRaster]).
///
/// Like the DWD app's map: flat class colours ([kRadarClasses]) with sharp
/// edges, over a rain field smoothed across a few km, so the bands follow
/// broad curves rather than the radar's pixels. The radar pixels' rain
/// rates (mm/h; no echo is 0) are averaged with a binomial kernel
/// ([RadarRasterLayer.smoothRadius] pixels each way: 4 on DWD's 1 km grid,
/// σ 1.4 km; 2 on OPERA's 2 km, σ 2 km), over covered pixels only — so
/// rain neither fades towards the coverage's edge nor spills into a tile
/// that isn't loaded — and a cubic B-spline over the 4 × 4 radar pixels
/// around a picture pixel gives a curve with no kink at their edges.
/// Averaged in mm/h, not dBZ: a dry pixel lowers its wet neighbours' rain
/// as it does on the ground, and light rain's band at the edge is a few km
/// wide, as on DWD's map. Where a picture pixel has no value for all 16 (a
/// few km from any coverage), the four around it are blended straight.
///
/// Each place comes from the first layer that covers it; where none does,
/// it's grey (the four radar pixels around are mostly outside every
/// coverage). Where the first layer's tiles aren't loaded yet, nothing is
/// drawn — not the next radar's picture of it.
///
/// History: 0.18.0 drew the radar pixel under each picture pixel
/// (squares); 0.19.1 blended the four around in dBZ with a colour gradient
/// ("smoothed but chunky" — the outlines bent at every pixel's edge — and
/// blurred); classes over a Catmull-Rom field still showed every 1 km
/// pixel's blob. The rider chose this from renders beside the DWD app — on
/// 1 km DBZH with 4 pixels each way (σ 1.4 km); on 2 km RATE (0.29.1) the
/// same 4 pixels blurred the bands to blobs and averaged their cores away,
/// so it's 2 each way there, about as many km as before.
///
/// Snow ([RadarRasterJob.precip]): radar sees snow brighter than rain for
/// the same water, so where it snows OPERA's rate is read as snowfall
/// (Z = 2000 S², Gunn-Marshall, melted mm/h) — 1-2 classes lower, as on
/// DWD's map — blended by the snow share, which runs smoothly between the
/// weather grid's points. DWD's rates are DWD's map's own, snow included,
/// and stay as they are. Stars mark snow and stars with drops sleet, on a
/// jittered grid fixed to the map, so they stay put when the map moves.
///
/// Projecting each pixel exactly (Mercator → latitude/longitude → the
/// radar's grid) would be ~1 µs a pixel; the projection is smooth, so it's
/// done exactly on a grid every [_step] pixels and interpolated in between
/// — off by far less than a radar pixel. The snow share is computed on the
/// same grid.
RadarRaster rasterizeRadar(RadarRasterJob job) {
  final w = job.width, h = job.height;
  final out = Uint8List(w * h * 4);
  final none = RadarRaster(out, Float32List(0), Int32List(0));
  final layers = job.layers;
  if (w <= 0 || h <= 0 || layers.every((l) => l.tiles.isEmpty)) return none;

  final nx = (w + _step - 1) ~/ _step + 1;
  final ny = (h + _step - 1) ~/ _step + 1;
  final count = layers.length;
  final cols = [for (var l = 0; l < count; l++) Float64List(nx * ny)];
  final rows = [for (var l = 0; l < count; l++) Float64List(nx * ny)];
  final precip = job.precip;
  final shares = Float64List(nx * ny);
  final lats = Float64List(nx * ny), lons = Float64List(nx * ny);
  var anySnow = false;
  for (var j = 0; j < ny; j++) {
    for (var i = 0; i < nx; i++) {
      final mx = job.left + (i * _step + 0.5) * job.pixelSize;
      final my = job.top + (j * _step + 0.5) * job.pixelSize;
      final lon = mx / job.mapSize * 360 - 180;
      final yy = 0.5 - my / job.mapSize;
      final lat = 90 - 360 / math.pi * math.atan(math.exp(-yy * 2 * math.pi));
      for (var l = 0; l < count; l++) {
        final layer = layers[l];
        final (x, y) = layer.projection.forward(lat, lon);
        cols[l][j * nx + i] = (x - layer.originX) / layer.pixelSizeX;
        rows[l][j * nx + i] = (layer.originY - y) / layer.pixelSizeY;
      }
      lats[j * nx + i] = lat;
      lons[j * nx + i] = lon;
      if (precip != null) {
        final f = precip.shareAt(lat, lon);
        shares[j * nx + i] = f;
        if (f > 0) anySnow = true;
      }
    }
  }
  final windows = [
    for (var l = 0; l < count; l++) _Window(layers[l], cols[l], rows[l]),
  ];

  final colours = radarClassRgba();
  final bounds = Float64List.fromList([for (final (r, _) in kRadarClasses) r]);
  final grey = radarRgbaTable().sublist(kRadarNoData * 4, kRadarNoData * 4 + 4);
  // Grid points where it rains (before reading snow as snow, so a light
  // snow that ends up below the threshold still keeps its values fresh).
  final wetSample = Uint8List(nx * ny);
  final col = Float64List(count), colStep = Float64List(count);
  final row = Float64List(count), rowStep = Float64List(count);
  var share = 0.0, shareStep = 0.0;
  var beyondFirst = false;
  var used = 0;
  for (var py = 0; py < h; py++) {
    final j = py ~/ _step;
    final gy = (py - j * _step) / _step;
    for (var px = 0; px < w; px++) {
      if (px % _step == 0) {
        // Along a row of the block, the position moves linearly.
        final a = j * nx + px ~/ _step, b = a + 1, c = a + nx, d = c + 1;
        for (var l = 0; l < count; l++) {
          final cs = cols[l], rs = rows[l];
          col[l] = cs[a] * (1 - gy) + cs[c] * gy;
          colStep[l] =
              ((cs[b] - cs[a]) * (1 - gy) + (cs[d] - cs[c]) * gy) / _step;
          row[l] = rs[a] * (1 - gy) + rs[c] * gy;
          rowStep[l] =
              ((rs[b] - rs[a]) * (1 - gy) + (rs[d] - rs[c]) * gy) / _step;
        }
        if (anySnow) {
          share = shares[a] * (1 - gy) + shares[c] * gy;
          shareStep =
              ((shares[b] - shares[a]) * (1 - gy) +
                  (shares[d] - shares[c]) * gy) /
              _step;
        }
      } else {
        for (var l = 0; l < count; l++) {
          col[l] += colStep[l];
          row[l] += rowStep[l];
        }
        share += shareStep;
      }
      // The first layer that covers this place.
      var v = _outside;
      var l = 0;
      var anyNoCoverage = false;
      for (; l < count; l++) {
        v = windows[l].sample(col[l], row[l]);
        if (v == _noCoverage || v == _outside) {
          if (v == _noCoverage) anyNoCoverage = true;
          if (l == 0) beyondFirst = true;
          continue;
        }
        break;
      }
      final o = (py * w + px) * 4;
      if (l == count) {
        if (anyNoCoverage) {
          out[o] = grey[0];
          out[o + 1] = grey[1];
          out[o + 2] = grey[2];
          out[o + 3] = grey[3];
        }
        continue;
      }
      if (v == _unloaded) continue;
      used |= 1 << l;
      var mmh = v;
      if (mmh < kRadarMinRate) continue;
      if (px % _step == 0 && py % _step == 0) {
        wetSample[(py ~/ _step) * nx + px ~/ _step] = 1;
      }
      if (anySnow && share > 0 && layers[l].snowAsRain) {
        // Snowfall from the reflectivity this rain rate stands for (OPERA
        // and the levels read it as rain): Z = 200 R^1.6 = 2000 S², so
        // S = √0.1 · R^0.8.
        mmh = (1 - share) * mmh + share * _snowOfRain * math.pow(mmh, 0.8);
        if (mmh < kRadarMinRate) continue;
      }
      var k = 0;
      while (k + 1 < bounds.length && mmh >= bounds[k + 1]) {
        k++;
      }
      k *= 4;
      out[o] = colours[k];
      out[o + 1] = colours[k + 1];
      out[o + 2] = colours[k + 2];
      out[o + 3] = colours[k + 3];
    }
  }
  if (precip == null) {
    return RadarRaster(
      out,
      Float32List(0),
      Int32List(0),
      beyondFirst: beyondFirst,
      layersUsed: used,
    );
  }
  // The grid points around each place it rains: the ones its snow share is
  // blended from.
  final wanted = <int>{};
  for (var j = 0; j < ny; j++) {
    for (var i = 0; i < nx; i++) {
      if (wetSample[j * nx + i] == 0) continue;
      for (final p in precipPointsAround(
        lats[j * nx + i],
        lons[j * nx + i],
        precip.step,
      )) {
        wanted.add(p.key);
      }
    }
  }

  // Marks: one place in every _markSpacing-pixel square of the map, jittered
  // by a hash of the square (so the same place every time it's drawn), kept
  // where the picture shows rain with enough snow in it.
  final marks = <double>[];
  if (anySnow) {
    final ps = job.pixelSize;
    final gx0 = (job.left / _markSpacing).floor();
    final gy0 = (job.top / _markSpacing).floor();
    final gx1 = ((job.left + w * ps) / _markSpacing).floor();
    final gy1 = ((job.top + h * ps) / _markSpacing).floor();
    for (var gy = gy0; gy <= gy1; gy++) {
      for (var gx = gx0; gx <= gx1; gx++) {
        final hash = _hash(gx, gy);
        final mx = (gx + 0.15 + 0.7 * (hash & 0xFFFF) / 0xFFFF) * _markSpacing;
        final my =
            (gy + 0.15 + 0.7 * ((hash >> 16) & 0xFFFF) / 0xFFFF) * _markSpacing;
        final fx = (mx - job.left) / ps, fy = (my - job.top) / ps;
        final px = fx.floor(), py = fy.floor();
        if (px < 0 || py < 0 || px >= w || py >= h) continue;
        if (out[(py * w + px) * 4 + 3] != kRadarAlpha) continue; // no rain
        // The snow share there, from the grid it was computed on.
        final u = fx / _step, v = fy / _step;
        final i = u.floor(), j = v.floor(), tu = u - i, tv = v - j;
        final a = j * nx + i;
        final f =
            (shares[a] * (1 - tu) + shares[a + 1] * tu) * (1 - tv) +
            (shares[a + nx] * (1 - tu) + shares[a + nx + 1] * tu) * tv;
        final int kind;
        if (f >= 0.75) {
          kind = kRadarMarkSnow;
        } else if (f >= 0.25) {
          kind = (hash >> 9) & 1 == 0 ? kRadarMarkSnow : kRadarMarkDrop;
        } else {
          continue;
        }
        marks
          ..add(mx - job.left)
          ..add(my - job.top)
          ..add(kind.toDouble());
      }
    }
  }
  return RadarRaster(
    out,
    Float32List.fromList(marks),
    Int32List.fromList(wanted.toList()),
    beyondFirst: beyondFirst,
    layersUsed: used,
  );
}

/// Snowfall per rain rate^0.8 for the same reflectivity: √(200 / 2000).
final double _snowOfRain = math.sqrt(0.1);

/// One snow mark in every square this many map pixels wide (≈ logical
/// pixels), like the stars on DWD's map.
const double _markSpacing = 14;

/// A well-mixed 32-bit hash of a square's position.
int _hash(int x, int y) {
  var h = (x * 0x27D4EB2D) ^ (y * 0x165667B1);
  h = (h ^ (h >> 15)) & 0xFFFFFFFF;
  h = (h * 0x2C1B3C6D) & 0xFFFFFFFF;
  h = (h ^ (h >> 12)) & 0xFFFFFFFF;
  h = (h * 0x297A2D39) & 0xFFFFFFFF;
  return (h ^ (h >> 15)) & 0xFFFFFFFF;
}

const int _kindNoData = 1, _kindCovered = 2;

/// What [_Window.sample] finds besides a rain rate (≥ 0, mm/h): the place
/// is outside the layer's grid, mostly outside its coverage, or its tiles
/// aren't loaded.
const double _outside = -3, _noCoverage = -2, _unloaded = -1;

const int _step = 16;

/// The binomial kernel [radius] pixels each way: 1 4 6 4 1 for 2.
List<double> _binomial(int radius) {
  final k = <double>[1];
  for (var i = 0; i < 2 * radius; i++) {
    k.add(k.last * (2 * radius - i) / (i + 1));
  }
  return k;
}

/// One layer's radar pixels that the picture can touch, unpacked once
/// (zoomed in, one radar pixel is read by thousands of picture pixels) and
/// averaged, read by [sample].
class _Window {
  factory _Window(RadarRasterLayer layer, Float64List cols, Float64List rows) {
    var minCol = double.infinity, maxCol = double.negativeInfinity;
    var minRow = double.infinity, maxRow = double.negativeInfinity;
    for (var i = 0; i < cols.length; i++) {
      minCol = math.min(minCol, cols[i]);
      maxCol = math.max(maxCol, cols[i]);
      minRow = math.min(minRow, rows[i]);
      maxRow = math.max(maxRow, rows[i]);
    }
    // A picture pixel reads the 4 × 4 around (position - 0.5), each of
    // those is averaged over the radius more each way, and one more on each
    // side covers rounding in the interpolation.
    final radius = layer.smoothRadius;
    final before = 2 + radius, after = 3 + radius;
    final gw = layer.gridWidth, gh = layer.gridHeight;
    final c0 = math.max(-before, (minCol - 0.5).floor() - before);
    final r0 = math.max(-before, (minRow - 0.5).floor() - before);
    final c1 = math.min(gw - 1 + after, (maxCol - 0.5).floor() + after);
    final r1 = math.min(gh - 1 + after, (maxRow - 0.5).floor() + after);
    if (c1 < c0 || r1 < r0 || layer.tiles.isEmpty) {
      return _Window._empty(gw, gh);
    }
    final ww = c1 - c0 + 1, wh = r1 - r0 + 1, n = ww * wh;
    // Per radar pixel: what it is (0 = nothing loaded), and its rain rate
    // (sum) and 1 (weight) if covered.
    final kinds = Uint8List(n);
    var sum = Float32List(n), weight = Float32List(n);
    final rateOf = Float32List(256);
    for (var level = 0; level < 256; level++) {
      if (level != kRadarNoEcho && level != kRadarNoData) {
        rateOf[level] = radarRateOfDbz(dbzOfLevel(level));
      }
    }
    final tw = layer.tileWidth, th = layer.tileHeight;
    for (var r = math.max(0, r0); r <= math.min(gh - 1, r1); r++) {
      for (var c = math.max(0, c0); c <= math.min(gw - 1, c1); c++) {
        final tile = layer.tiles[(r ~/ th) * layer.tilesAcross + c ~/ tw];
        if (tile == null) continue;
        final level = tile[(r % th) * tw + c % tw];
        final i = (r - r0) * ww + (c - c0);
        if (level == kRadarNoData) {
          kinds[i] = _kindNoData;
        } else {
          kinds[i] = _kindCovered;
          weight[i] = 1;
          sum[i] = rateOf[level];
        }
      }
    }

    // Averaged across, then down, with the binomial kernel (which leaves
    // nothing of a pattern alternating pixel by pixel). Over covered pixels
    // only: their weights are summed alongside, and the value is the ratio.
    final kernel = _binomial(radius);
    var sum2 = Float32List(n), weight2 = Float32List(n);
    for (final (stride, length, lines, lineStride) in [
      (1, ww, wh, ww),
      (ww, wh, ww, 1),
    ]) {
      final s1 = stride, s2 = 2 * stride;
      for (var line = 0; line < lines; line++) {
        final base = line * lineStride;
        for (var t = 0; t < length; t++) {
          final i = base + t * stride;
          if (radius == 2 && t >= 2 && t < length - 2) {
            // Inside: all five, unrolled (the kernel is symmetric).
            sum2[i] =
                6 * sum[i] +
                4 * (sum[i - s1] + sum[i + s1]) +
                (sum[i - s2] + sum[i + s2]);
            weight2[i] =
                6 * weight[i] +
                4 * (weight[i - s1] + weight[i + s1]) +
                (weight[i - s2] + weight[i + s2]);
            continue;
          }
          var s = 0.0, wt = 0.0;
          final k0 = math.max(-radius, -t);
          final k1 = math.min(radius, length - 1 - t);
          for (var k = k0; k <= k1; k++) {
            final j = i + k * stride;
            final kw = kernel[k + radius];
            s += kw * sum[j];
            wt += kw * weight[j];
          }
          sum2[i] = s;
          weight2[i] = wt;
        }
      }
      (sum, sum2) = (sum2, sum);
      (weight, weight2) = (weight2, weight);
    }
    // The smoothed rate, for every pixel with covered ones near enough —
    // also just outside the coverage or a loaded tile, so the B-spline runs
    // up to there without a seam.
    final rate = sum, has = Uint8List(n), wet = Uint8List(n);
    for (var i = 0; i < n; i++) {
      if (weight[i] > 1e-6) {
        rate[i] = sum[i] / weight[i];
        has[i] = 1;
        if (rate[i] >= kRadarMinRate) wet[i] = 1;
      } else {
        rate[i] = 0;
      }
    }

    // Per 4 × 4 radar pixels around a point (marked at the top-left of the
    // middle four): all have a value (B-spline), any is wet (else nothing
    // to draw: the B-spline is a weighted mean). Rows of four first, then
    // four such rows.
    final cubic = Uint8List(n), nearRain = Uint8List(n);
    final allAcross = Uint8List(n), anyAcross = Uint8List(n);
    for (var r = 0; r < wh; r++) {
      for (var c = 1; c + 2 < ww; c++) {
        final i = r * ww + c;
        allAcross[i] = has[i - 1] & has[i] & has[i + 1] & has[i + 2];
        anyAcross[i] = wet[i - 1] | wet[i] | wet[i + 1] | wet[i + 2];
      }
    }
    for (var r = 1; r + 2 < wh; r++) {
      for (var c = 1; c + 2 < ww; c++) {
        final i = r * ww + c;
        cubic[i] =
            allAcross[i - ww] &
            allAcross[i] &
            allAcross[i + ww] &
            allAcross[i + 2 * ww];
        nearRain[i] =
            anyAcross[i - ww] |
            anyAcross[i] |
            anyAcross[i + ww] |
            anyAcross[i + 2 * ww];
      }
    }
    return _Window._(gw, gh, c0, r0, ww, kinds, rate, has, cubic, nearRain);
  }

  _Window._(
    this.gw,
    this.gh,
    this.c0,
    this.r0,
    this.ww,
    this.kinds,
    this.rate,
    this.has,
    this.cubic,
    this.nearRain,
  );

  /// Nothing loaded anywhere near the picture.
  _Window._empty(this.gw, this.gh)
    : c0 = 0,
      r0 = 0,
      ww = 0,
      kinds = Uint8List(0),
      rate = Float32List(0),
      has = Uint8List(0),
      cubic = Uint8List(0),
      nearRain = Uint8List(0);

  final int gw, gh, c0, r0, ww;
  final Uint8List kinds, has, cubic, nearRain;
  final Float32List rate;

  /// The rain rate (mm/h, 0 if dry) at grid position [col], [row], or
  /// [_outside], [_noCoverage], [_unloaded].
  double sample(double col, double row) {
    if (col < 0 || row < 0 || col >= gw || row >= gh) return _outside;
    if (ww == 0) return _unloaded;
    // The four radar pixels whose centres surround this point (> 0, so
    // truncating is flooring).
    final u = col - 0.5 - c0, v = row - 0.5 - r0;
    final ci = u.toInt(), ri = v.toInt();
    final k00 = ri * ww + ci, k10 = k00 + ww;
    final around = kinds[k00] | kinds[k00 + 1] | kinds[k10] | kinds[k10 + 1];
    if (around == 0) return _unloaded;
    final near = nearRain[k00] != 0;
    if (!near && around & _kindNoData == 0) return 0; // dry
    final fx = u - ci, fy = v - ri;
    final w00 = (1 - fx) * (1 - fy), w01 = fx * (1 - fy);
    final w10 = (1 - fx) * fy, w11 = fx * fy;
    if (around & _kindNoData != 0) {
      double share(int kind) =>
          (kinds[k00] & kind != 0 ? w00 : 0) +
          (kinds[k00 + 1] & kind != 0 ? w01 : 0) +
          (kinds[k10] & kind != 0 ? w10 : 0) +
          (kinds[k10 + 1] & kind != 0 ? w11 : 0);
      final noData = share(_kindNoData);
      if (noData * 2 >= noData + share(_kindCovered)) return _noCoverage;
      if (!near) return 0;
    }
    if (cubic[k00] != 0) {
      // The cubic B-spline: a weighted mean of the 4 × 4 (never above or
      // below them), smooth across the radar pixels' edges.
      final x2 = fx * fx, x3 = x2 * fx, y2 = fy * fy, y3 = y2 * fy;
      final mx = 1 - fx, my = 1 - fy;
      final ax = mx * mx * mx / 6, bx = (3 * x3 - 6 * x2 + 4) / 6;
      final cx = (3 * (x2 + fx - x3) + 1) / 6, dx = x3 / 6;
      final ay = my * my * my / 6, by = (3 * y3 - 6 * y2 + 4) / 6;
      final cy = (3 * (y2 + fy - y3) + 1) / 6, dy = y3 / 6;
      final s0 = k00 - ww - 1, s1 = s0 + ww, s2 = s1 + ww, s3 = s2 + ww;
      return ay *
              (ax * rate[s0] +
                  bx * rate[s0 + 1] +
                  cx * rate[s0 + 2] +
                  dx * rate[s0 + 3]) +
          by *
              (ax * rate[s1] +
                  bx * rate[s1 + 1] +
                  cx * rate[s1 + 2] +
                  dx * rate[s1 + 3]) +
          cy *
              (ax * rate[s2] +
                  bx * rate[s2 + 1] +
                  cx * rate[s2 + 2] +
                  dx * rate[s2 + 3]) +
          dy *
              (ax * rate[s3] +
                  bx * rate[s3 + 1] +
                  cx * rate[s3 + 2] +
                  dx * rate[s3 + 3]);
    }
    // Far from the coverage or a loaded tile: the four around, blended
    // straight over those with a value.
    final h00 = w00 * has[k00], h01 = w01 * has[k00 + 1];
    final h10 = w10 * has[k10], h11 = w11 * has[k10 + 1];
    final total = h00 + h01 + h10 + h11;
    if (total <= 0) return 0;
    return (h00 * rate[k00] +
            h01 * rate[k00 + 1] +
            h10 * rate[k10] +
            h11 * rate[k10 + 1]) /
        total;
  }
}
