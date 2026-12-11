import 'dart:math' as math;
import 'dart:typed_data';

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
    );
  }
}

/// Draws [job] into premultiplied RGBA bytes (`width × height × 4`).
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
/// Projecting each pixel exactly (Mercator → latitude/longitude → Lambert)
/// would be ~1 µs a pixel; the projection is smooth, so it's done exactly
/// on a grid every [_step] pixels and interpolated in between — off by far
/// less than a radar pixel.
Uint8List rasterizeRadar(RadarRasterJob job) {
  final w = job.width, h = job.height;
  final out = Uint8List(w * h * 4);
  if (w <= 0 || h <= 0 || job.tiles.isEmpty) return out;

  final nx = (w + _step - 1) ~/ _step + 1;
  final ny = (h + _step - 1) ~/ _step + 1;
  final cols = Float64List(nx * ny), rows = Float64List(nx * ny);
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
  if (c1 < c0 || r1 < r0) return out;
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
  var col = 0.0, colStep = 0.0, row = 0.0, rowStep = 0.0;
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
      } else {
        col += colStep;
        row += rowStep;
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
  return out;
}

const int _kindNoData = 1, _kindCovered = 2;

/// How far rain is averaged, in radar pixels each way, and the weights.
const int _smoothRadius = 4;
const List<double> _kernel = [1, 8, 28, 56, 70, 56, 28, 8, 1];

const int _step = 16;
