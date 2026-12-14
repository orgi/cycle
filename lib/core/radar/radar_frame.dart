import 'dart:math' as math;
import 'dart:typed_data';

import 'cloud_geotiff.dart';

/// A tile of one resolution level of a radar frame.
class RadarTileKey {
  const RadarTileKey(this.level, this.index);
  final int level;

  /// Row-major index into the level's tile table.
  final int index;

  @override
  bool operator ==(Object other) =>
      other is RadarTileKey && other.level == level && other.index == index;

  @override
  int get hashCode => Object.hash(level, index);

  @override
  String toString() => 'RadarTileKey($level, $index)';
}

/// One radar picture (OPERA: every 15 minutes) with the tiles loaded so far,
/// packed as in `radarLevelOf`. Immutable: [withTiles] makes a new frame, so
/// widgets can tell by identity that something changed.
class RadarFrame {
  RadarFrame({
    required this.time,
    required this.image,
    Map<RadarTileKey, Uint8List> tiles = const {},
  }) : tiles = Map.unmodifiable(tiles);

  /// The observation time (UTC).
  final DateTime time;
  final CloudGeoTiff image;
  final Map<RadarTileKey, Uint8List> tiles;

  RadarFrame withTiles(Map<RadarTileKey, Uint8List> more) =>
      RadarFrame(time: time, image: image, tiles: {...tiles, ...more});
}

/// The part of the map the overlay shows: a latitude/longitude box and how
/// many metres one screen pixel covers there.
class RadarArea {
  const RadarArea({
    required this.south,
    required this.west,
    required this.north,
    required this.east,
    required this.metersPerPixel,
  });

  final double south;
  final double west;
  final double north;
  final double east;
  final double metersPerPixel;

  @override
  bool operator ==(Object other) =>
      other is RadarArea &&
      other.south == south &&
      other.west == west &&
      other.north == north &&
      other.east == east &&
      other.metersPerPixel == metersPerPixel;

  @override
  int get hashCode => Object.hash(south, west, north, east, metersPerPixel);
}

/// Which level and which of its tiles to load for [area].
///
/// The level is the coarsest whose pixels still cover at most two screen
/// pixels — zoomed out, a 2 km pixel is smaller than a screen pixel and the
/// overviews save most of the download. If that needs more than [maxTiles]
/// tiles, a coarser one is taken. Empty when the area is outside the image.
({int level, List<int> tiles}) radarTilesFor(
  CloudGeoTiff image,
  RadarArea area, {
  int maxTiles = 4,
}) {
  var level = 0;
  for (var l = 1; l < image.levels.length; l++) {
    if (image.pixelSizeXOf(l) <= 2 * area.metersPerPixel) level = l;
  }
  while (true) {
    final tiles = _tilesOf(image, level, area);
    if (tiles.length <= maxTiles || level == image.levels.length - 1) {
      return (level: level, tiles: tiles);
    }
    level++;
  }
}

List<int> _tilesOf(CloudGeoTiff image, int level, RadarArea area) {
  final l = image.levels[level];
  final psx = image.pixelSizeXOf(level), psy = image.pixelSizeYOf(level);
  var minCol = double.infinity, maxCol = -double.infinity;
  var minRow = double.infinity, maxRow = -double.infinity;
  // The box isn't a rectangle in the radar's projection: sample its edges.
  const steps = 6;
  for (var i = 0; i <= steps; i++) {
    for (var j = 0; j <= steps; j++) {
      if (i != 0 && i != steps && j != 0 && j != steps) continue;
      final lat = area.south + (area.north - area.south) * i / steps;
      final lon = area.west + (area.east - area.west) * j / steps;
      final (x, y) = image.projection.forward(lat, lon);
      final col = (x - image.originX) / psx, row = (image.originY - y) / psy;
      minCol = math.min(minCol, col);
      maxCol = math.max(maxCol, col);
      minRow = math.min(minRow, row);
      maxRow = math.max(maxRow, row);
    }
  }
  if (maxCol < 0 || maxRow < 0 || minCol >= l.width || minRow >= l.height) {
    return const [];
  }
  final c0 = (math.max(0, minCol.floor())) ~/ l.tileWidth;
  final c1 = (math.min(l.width - 1, maxCol.floor())) ~/ l.tileWidth;
  final r0 = (math.max(0, minRow.floor())) ~/ l.tileHeight;
  final r1 = (math.min(l.height - 1, maxRow.floor())) ~/ l.tileHeight;
  return [
    for (var r = r0; r <= r1; r++)
      for (var c = c0; c <= c1; c++) r * l.tilesAcross + c,
  ];
}
