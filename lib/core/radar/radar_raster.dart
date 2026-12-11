import 'dart:math' as math;
import 'dart:typed_data';

import '../weather/precip_grid.dart';
import 'laea_projection.dart';
import 'radar_frame.dart';
import 'radar_palette.dart';

/// Everything needed to draw one radar picture in the map's Web-Mercator
/// pixels — plain data, so it can be sent to an isolate.
class RadarRasterJob {
  RadarRasterJob({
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
    required this.mapSize,
    required this.left,
    required this.top,
    required this.pixelSize,
    required this.width,
    required this.height,
    this.precip,
  });

  /// The radar's grid at the chosen level.
  final LaeaProjection projection;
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
  }) {
    final image = frame.image;
    final l = image.levels[level];
    return RadarRasterJob(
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
      mapSize: mapSize,
      left: left,
      top: top,
      pixelSize: pixelSize,
      width: width,
      height: height,
      precip: precip,
    );
  }
}

/// A drawn radar picture.
class RadarRaster {
  RadarRaster(this.rgba, this.marks, this.wanted);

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

  int get markCount => marks.length ~/ 3;
}

const int kRadarMarkSnow = 1, kRadarMarkDrop = 2;

/// Draws [job]: the picture, and where snow falls ([RadarRaster]).
///
/// Like the DWD app's map: flat class colours ([kRadarClasses]) with sharp
/// edges, over a rain field smoothed across a few km, so the bands follow
/// broad curves rather than the radar's 1 km pixels. The radar pixels'
/// rain rates (mm/h; no echo is 0) are averaged with a binomial kernel
/// [_smoothRadius] pixels each way (σ ≈ 1.4 radar pixels), over covered
/// pixels only — so rain neither fades towards the coverage's edge nor
/// spills into a tile that isn't loaded — and a cubic B-spline over the
/// 4 × 4 radar pixels around a picture pixel gives a curve with no kink at
/// their edges. Averaged in mm/h, not dBZ: a dry pixel lowers its wet
/// neighbours' rain as it does on the ground, and light rain's band at the
/// edge is a few km wide, as on DWD's map. Where a picture pixel has no
/// value for all 16 (a few km from any coverage), the four around it are
/// blended straight. Outside the coverage is grey where those four are
/// mostly outside it.
///
/// History: 0.18.0 drew the radar pixel under each picture pixel
/// (squares); 0.19.1 blended the four around in dBZ with a colour gradient
/// ("smoothed but chunky" — the outlines bent at every pixel's edge — and
/// blurred); classes over a Catmull-Rom field still showed every 1 km
/// pixel's blob. The rider chose this from renders beside the DWD app.
///
/// Snow ([RadarRasterJob.precip]): radar sees snow brighter than rain for
/// the same water, so where it snows the rate is read as snowfall
/// (Z = 2000 S², Gunn-Marshall, melted mm/h) — 1-2 classes lower, as on
/// DWD's map — blended by the snow share, which runs smoothly between the
/// weather grid's points. Stars mark snow and stars with drops sleet, on a
/// jittered grid fixed to the map, so they stay put when the map moves.
///
/// Projecting each pixel exactly (Mercator → latitude/longitude → Lambert)
/// would be ~1 µs a pixel; the projection is smooth, so it's done exactly
/// on a grid every [_step] pixels and interpolated in between — off by far
/// less than a radar pixel. The snow share is computed on the same grid.
RadarRaster rasterizeRadar(RadarRasterJob job) {
  final w = job.width, h = job.height;
  final out = Uint8List(w * h * 4);
  final none = RadarRaster(out, Float32List(0), Int32List(0));
  if (w <= 0 || h <= 0 || job.tiles.isEmpty) return none;

  final nx = (w + _step - 1) ~/ _step + 1;
  final ny = (h + _step - 1) ~/ _step + 1;
  final cols = Float64List(nx * ny), rows = Float64List(nx * ny);
  final precip = job.precip;
  final shares = Float64List(nx * ny);
  final lats = Float64List(nx * ny), lons = Float64List(nx * ny);
  var anySnow = false;
  var minCol = double.infinity, maxCol = double.negativeInfinity;
  var minRow = double.infinity, maxRow = double.negativeInfinity;
  for (var j = 0; j < ny; j++) {
    for (var i = 0; i < nx; i++) {
      final mx = job.left + (i * _step + 0.5) * job.pixelSize;
      final my = job.top + (j * _step + 0.5) * job.pixelSize;
      final lon = mx / job.mapSize * 360 - 180;
      final yy = 0.5 - my / job.mapSize;
      final lat = 90 - 360 / math.pi * math.atan(math.exp(-yy * 2 * math.pi));
      final (x, y) = job.projection.forward(lat, lon);
      final col = (x - job.originX) / job.pixelSizeX;
      final row = (job.originY - y) / job.pixelSizeY;
      cols[j * nx + i] = col;
      rows[j * nx + i] = row;
      lats[j * nx + i] = lat;
      lons[j * nx + i] = lon;
      if (precip != null) {
        final f = precip.shareAt(lat, lon);
        shares[j * nx + i] = f;
        if (f > 0) anySnow = true;
      }
      if (col < minCol) minCol = col;
      if (col > maxCol) maxCol = col;
      if (row < minRow) minRow = row;
      if (row > maxRow) maxRow = row;
    }
  }

  // The radar pixels the picture can touch, unpacked once into a window
  // (zoomed in, one radar pixel is read by thousands of picture pixels). A
  // picture pixel reads the 4 × 4 around (position - 0.5), each of those is
  // averaged over _smoothRadius more each way, and one more on each side
  // covers rounding in the interpolation.
  const before = 2 + _smoothRadius, after = 3 + _smoothRadius;
  final gw = job.gridWidth, gh = job.gridHeight;
  final c0 = math.max(-before, (minCol - 0.5).floor() - before);
  final r0 = math.max(-before, (minRow - 0.5).floor() - before);
  final c1 = math.min(gw - 1 + after, (maxCol - 0.5).floor() + after);
  final r1 = math.min(gh - 1 + after, (maxRow - 0.5).floor() + after);
  if (c1 < c0 || r1 < r0) return none;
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
  final tw = job.tileWidth, th = job.tileHeight;
  for (var r = math.max(0, r0); r <= math.min(gh - 1, r1); r++) {
    for (var c = math.max(0, c0); c <= math.min(gw - 1, c1); c++) {
      final tile = job.tiles[(r ~/ th) * job.tilesAcross + c ~/ tw];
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

  // Averaged across, then down: the binomial kernel 1 8 28 56 70 56 28 8 1
  // (four passes of 1 2 1), which leaves nothing of a pattern alternating
  // pixel by pixel. Over covered pixels only: their weights are summed
  // alongside, and the value is the ratio.
  var sum2 = Float32List(n), weight2 = Float32List(n);
  for (final (stride, length, lines, lineStride) in [
    (1, ww, wh, ww),
    (ww, wh, ww, 1),
  ]) {
    final s1 = stride, s2 = 2 * stride, s3 = 3 * stride, s4 = 4 * stride;
    for (var line = 0; line < lines; line++) {
      final base = line * lineStride;
      for (var t = 0; t < length; t++) {
        final i = base + t * stride;
        if (t >= _smoothRadius && t < length - _smoothRadius) {
          // Inside: all nine, unrolled (the kernel is symmetric).
          sum2[i] = 70 * sum[i] +
              56 * (sum[i - s1] + sum[i + s1]) +
              28 * (sum[i - s2] + sum[i + s2]) +
              8 * (sum[i - s3] + sum[i + s3]) +
              (sum[i - s4] + sum[i + s4]);
          weight2[i] = 70 * weight[i] +
              56 * (weight[i - s1] + weight[i + s1]) +
              28 * (weight[i - s2] + weight[i + s2]) +
              8 * (weight[i - s3] + weight[i + s3]) +
              (weight[i - s4] + weight[i + s4]);
          continue;
        }
        var s = 0.0, wt = 0.0;
        final k0 = math.max(-_smoothRadius, -t);
        final k1 = math.min(_smoothRadius, length - 1 - t);
        for (var k = k0; k <= k1; k++) {
          final j = i + k * stride;
          final kw = _kernel[k + _smoothRadius];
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
      cubic[i] = allAcross[i - ww] &
          allAcross[i] &
          allAcross[i + ww] &
          allAcross[i + 2 * ww];
      nearRain[i] = anyAcross[i - ww] |
          anyAcross[i] |
          anyAcross[i + ww] |
          anyAcross[i + 2 * ww];
    }
  }

  final colours = radarClassRgba();
  final bounds = Float64List.fromList([for (final (r, _) in kRadarClasses) r]);
  final grey = radarRgbaTable().sublist(kRadarNoData * 4, kRadarNoData * 4 + 4);
  // Grid points where it rains (before reading snow as snow, so a light
  // snow that ends up below the threshold still keeps its values fresh).
  final wetSample = Uint8List(nx * ny);
  var col = 0.0, colStep = 0.0, row = 0.0, rowStep = 0.0;
  var share = 0.0, shareStep = 0.0;
  for (var py = 0; py < h; py++) {
    final j = py ~/ _step;
    final gy = (py - j * _step) / _step;
    for (var px = 0; px < w; px++) {
      if (px % _step == 0) {
        // Along a row of the block, the position moves linearly.
        final a = j * nx + px ~/ _step, b = a + 1, c = a + nx, d = c + 1;
        col = cols[a] * (1 - gy) + cols[c] * gy;
        colStep =
            ((cols[b] - cols[a]) * (1 - gy) + (cols[d] - cols[c]) * gy) / _step;
        row = rows[a] * (1 - gy) + rows[c] * gy;
        rowStep =
            ((rows[b] - rows[a]) * (1 - gy) + (rows[d] - rows[c]) * gy) / _step;
        if (anySnow) {
          share = shares[a] * (1 - gy) + shares[c] * gy;
          shareStep = ((shares[b] - shares[a]) * (1 - gy) +
                  (shares[d] - shares[c]) * gy) /
              _step;
        }
      } else {
        col += colStep;
        row += rowStep;
        share += shareStep;
      }
      if (col < 0 || row < 0 || col >= gw || row >= gh) continue;
      // The four radar pixels whose centres surround this point (> 0, so
      // truncating is flooring).
      final u = col - 0.5 - c0, v = row - 0.5 - r0;
      final ci = u.toInt(), ri = v.toInt();
      final k00 = ri * ww + ci, k10 = k00 + ww;
      final around = kinds[k00] | kinds[k00 + 1] | kinds[k10] | kinds[k10 + 1];
      if (around == 0) continue; // nothing loaded around
      final near = nearRain[k00] != 0;
      if (!near && around & _kindNoData == 0) continue; // dry
      final fx = u - ci, fy = v - ri;
      final w00 = (1 - fx) * (1 - fy), w01 = fx * (1 - fy);
      final w10 = (1 - fx) * fy, w11 = fx * fy;
      final o = (py * w + px) * 4;
      if (around & _kindNoData != 0) {
        double share(int kind) =>
            (kinds[k00] & kind != 0 ? w00 : 0) +
            (kinds[k00 + 1] & kind != 0 ? w01 : 0) +
            (kinds[k10] & kind != 0 ? w10 : 0) +
            (kinds[k10 + 1] & kind != 0 ? w11 : 0);
        final noData = share(_kindNoData);
        if (noData * 2 >= noData + share(_kindCovered)) {
          out[o] = grey[0];
          out[o + 1] = grey[1];
          out[o + 2] = grey[2];
          out[o + 3] = grey[3];
          continue;
        }
        if (!near) continue;
      }
      double mmh;
      if (cubic[k00] != 0) {
        // The cubic B-spline: a weighted mean of the 4 × 4 (never above
        // or below them), smooth across the radar pixels' edges.
        final x2 = fx * fx, x3 = x2 * fx, y2 = fy * fy, y3 = y2 * fy;
        final mx = 1 - fx, my = 1 - fy;
        final ax = mx * mx * mx / 6, bx = (3 * x3 - 6 * x2 + 4) / 6;
        final cx = (3 * (x2 + fx - x3) + 1) / 6, dx = x3 / 6;
        final ay = my * my * my / 6, by = (3 * y3 - 6 * y2 + 4) / 6;
        final cy = (3 * (y2 + fy - y3) + 1) / 6, dy = y3 / 6;
        final s0 = k00 - ww - 1, s1 = s0 + ww, s2 = s1 + ww, s3 = s2 + ww;
        mmh = ay *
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
      } else {
        // Far from the coverage or a loaded tile: the four around, blended
        // straight over those with a value.
        final h00 = w00 * has[k00], h01 = w01 * has[k00 + 1];
        final h10 = w10 * has[k10], h11 = w11 * has[k10 + 1];
        final total = h00 + h01 + h10 + h11;
        if (total <= 0) continue;
        mmh = (h00 * rate[k00] +
                h01 * rate[k00 + 1] +
                h10 * rate[k10] +
                h11 * rate[k10 + 1]) /
            total;
      }
      if (mmh < kRadarMinRate) continue;
      if (px % _step == 0 && py % _step == 0) {
        wetSample[(py ~/ _step) * nx + px ~/ _step] = 1;
      }
      if (anySnow && share > 0) {
        // Snowfall from the reflectivity rain would have: Z = 200 R^1.6 =
        // 2000 S², so S = √0.1 · R^0.8.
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
  if (precip == null) return none;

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
        final f = (shares[a] * (1 - tu) + shares[a + 1] * tu) * (1 - tv) +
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

/// How far rain is averaged, in radar pixels each way, and the weights.
const int _smoothRadius = 4;
const List<double> _kernel = [1, 8, 28, 56, 70, 56, 28, 8, 1];

const int _step = 16;
