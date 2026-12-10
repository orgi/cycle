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
/// Every picture pixel takes the radar pixel under its centre (nearest
/// neighbour; the map smooths the picture when it scales it). Projecting each
/// pixel exactly (Mercator → latitude/longitude → Lambert) would be ~1 µs a
/// pixel; the projection is smooth, so it's done exactly on a grid every
/// [_step] pixels and interpolated in between — off by far less than a radar
/// pixel.
Uint8List rasterizeRadar(RadarRasterJob job) {
  final w = job.width, h = job.height;
  final out = Uint8List(w * h * 4);
  if (w <= 0 || h <= 0 || job.tiles.isEmpty) return out;
  final table = radarRgbaTable();

  final nx = (w + _step - 1) ~/ _step + 1;
  final ny = (h + _step - 1) ~/ _step + 1;
  final cols = Float64List(nx * ny), rows = Float64List(nx * ny);
  for (var j = 0; j < ny; j++) {
    for (var i = 0; i < nx; i++) {
      final mx = job.left + (i * _step + 0.5) * job.pixelSize;
      final my = job.top + (j * _step + 0.5) * job.pixelSize;
      final lon = mx / job.mapSize * 360 - 180;
      final yy = 0.5 - my / job.mapSize;
      final lat = 90 - 360 / math.pi * math.atan(math.exp(-yy * 2 * math.pi));
      final (x, y) = job.projection.forward(lat, lon);
      cols[j * nx + i] = (x - job.originX) / job.pixelSizeX;
      rows[j * nx + i] = (job.originY - y) / job.pixelSizeY;
    }
  }

  final tw = job.tileWidth, th = job.tileHeight;
  for (var py = 0; py < h; py++) {
    final j = py ~/ _step;
    final fy = (py - j * _step) / _step;
    for (var px = 0; px < w; px++) {
      final i = px ~/ _step;
      final fx = (px - i * _step) / _step;
      final a = j * nx + i, b = a + 1, c = a + nx, d = c + 1;
      final col = (cols[a] * (1 - fx) + cols[b] * fx) * (1 - fy) +
          (cols[c] * (1 - fx) + cols[d] * fx) * fy;
      final row = (rows[a] * (1 - fx) + rows[b] * fx) * (1 - fy) +
          (rows[c] * (1 - fx) + rows[d] * fx) * fy;
      if (col < 0 || row < 0) continue;
      final ci = col.toInt(), ri = row.toInt();
      if (ci >= job.gridWidth || ri >= job.gridHeight) continue;
      final tile = job.tiles[(ri ~/ th) * job.tilesAcross + ci ~/ tw];
      if (tile == null) continue;
      final level = tile[(ri % th) * tw + ci % tw];
      if (level == kRadarNoEcho) continue;
      final o = (py * w + px) * 4, t = level * 4;
      out[o] = table[t];
      out[o + 1] = table[t + 1];
      out[o + 2] = table[t + 2];
      out[o + 3] = table[t + 3];
    }
  }
  return out;
}

const int _step = 16;
