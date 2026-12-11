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
/// Every picture pixel blends the four radar pixels around it, weighted by
/// how close it is to their centres (bilinear), in dBZ: the rain is a smooth
/// field instead of 1 km squares, and it ends softly ([radarFadeOf]) between
/// a pixel with rain and one without ([kRadarNoEchoDbz]). Taking the radar
/// pixel under each picture pixel (0.18.0) drew the squares. Outside the
/// coverage is grey where those pixels are the majority; a radar pixel whose
/// tile isn't loaded doesn't count. The colour comes from [radarRgbaRamp]. Projecting each pixel exactly (Mercator → latitude/longitude → Lambert) would be ~1 µs a
/// pixel; the projection is smooth, so it's done exactly on a grid every
/// [_step] pixels and interpolated in between — off by far less than a radar
/// pixel.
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

  // The radar pixels the picture can touch, unpacked once into a window:
  // zoomed in, one radar pixel is read by thousands of picture pixels. The
  // interpolated positions stay within the grid points' range, and a
  // picture pixel reads the radar pixels around (position - 0.5); one more
  // on each side covers rounding in the interpolation.
  final gw = job.gridWidth, gh = job.gridHeight;
  final c0 = math.max(-1, (minCol - 0.5).floor() - 1);
  final r0 = math.max(-1, (minRow - 0.5).floor() - 1);
  final c1 = math.min(gw, (maxCol - 0.5).floor() + 2);
  final r1 = math.min(gh, (maxRow - 0.5).floor() + 2);
  if (c1 < c0 || r1 < r0) return out;
  final ww = c1 - c0 + 1, wh = r1 - r0 + 1;
  // Per radar pixel: what it is (_kind*), and four numbers a picture pixel
  // sums weighted — 1 if it counts at all, 1 if outside the coverage, 1 if
  // covered, and its dBZ if covered (kRadarNoEchoDbz for no echo).
  final kinds = Uint8List(ww * wh);
  final cells = Float64List(ww * wh * 4);
  final tw = job.tileWidth, th = job.tileHeight;
  for (var r = r0; r <= r1; r++) {
    for (var c = c0; c <= c1; c++) {
      if (c < 0 || r < 0 || c >= gw || r >= gh) continue;
      final tile = job.tiles[(r ~/ th) * job.tilesAcross + c ~/ tw];
      if (tile == null) continue;
      final level = tile[(r % th) * tw + c % tw];
      final i = (r - r0) * ww + (c - c0), o = i * 4;
      cells[o] = 1;
      if (level == kRadarNoData) {
        kinds[i] = _kindNoData;
        cells[o + 1] = 1;
      } else {
        cells[o + 2] = 1;
        if (level == kRadarNoEcho) {
          kinds[i] = _kindNoEcho;
          cells[o + 3] = kRadarNoEchoDbz;
        } else {
          kinds[i] = _kindEcho;
          cells[o + 3] = dbzOfLevel(level);
        }
      }
    }
  }

  final ramp = radarRgbaRamp();
  final grey = radarRgbaTable().sublist(kRadarNoData * 4, kRadarNoData * 4 + 4);
  final ww4 = ww * 4;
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
      // The four radar pixels whose centres surround this point (≥ 0, so
      // truncating is flooring).
      final u = col - 0.5 - c0, v = row - 0.5 - r0;
      final ci = u.toInt(), ri = v.toInt();
      final k00 = ri * ww + ci, k10 = k00 + ww;
      if ((kinds[k00] | kinds[k00 + 1] | kinds[k10] | kinds[k10 + 1]) &
              (_kindEcho | _kindNoData) ==
          0) {
        continue; // no echo or nothing loaded around: transparent
      }
      final fx = u - ci, fy = v - ri;
      final w00 = (1 - fx) * (1 - fy), w01 = fx * (1 - fy);
      final w10 = (1 - fx) * fy, w11 = fx * fy;
      final e = k00 * 4, f = e + 4, g = e + ww4, hh = g + 4;
      final present =
          w00 * cells[e] + w01 * cells[f] + w10 * cells[g] + w11 * cells[hh];
      final noData =
          w00 * cells[e + 1] +
          w01 * cells[f + 1] +
          w10 * cells[g + 1] +
          w11 * cells[hh + 1];
      final o = (py * w + px) * 4;
      if (noData * 2 >= present) {
        if (present <= 0) continue;
        out[o] = grey[0];
        out[o + 1] = grey[1];
        out[o + 2] = grey[2];
        out[o + 3] = grey[3];
        continue;
      }
      final covered =
          w00 * cells[e + 2] +
          w01 * cells[f + 2] +
          w10 * cells[g + 2] +
          w11 * cells[hh + 2];
      final sum =
          w00 * cells[e + 3] +
          w01 * cells[f + 3] +
          w10 * cells[g + 3] +
          w11 * cells[hh + 3];
      final dbz = sum / covered;
      if (dbz <= kRadarMinDbz) continue;
      var t = ((dbz - kRadarMinDbz) * _rampPerDbz + 0.5).toInt();
      if (t >= kRadarRampLength) t = kRadarRampLength - 1;
      t *= 4;
      out[o] = ramp[t];
      out[o + 1] = ramp[t + 1];
      out[o + 2] = ramp[t + 2];
      out[o + 3] = ramp[t + 3];
    }
  }
  return out;
}

const int _kindNoData = 1, _kindNoEcho = 2, _kindEcho = 4;
const double _rampPerDbz = 1 / kRadarRampStep;

const int _step = 16;
