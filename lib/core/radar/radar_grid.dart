import 'dart:math' as math;

/// Latitude/longitude (degrees) → a radar grid's projected coordinates.
abstract interface class RadarProjection {
  (double, double) forward(double latitude, double longitude);
}

/// A grid in plain latitude/longitude ("EPSG:4326"): x is the longitude, y
/// the latitude, both in degrees.
class LatLonProjection implements RadarProjection {
  const LatLonProjection();

  @override
  (double, double) forward(double latitude, double longitude) =>
      (longitude, latitude);
}

/// One resolution of a radar grid, cut into tiles.
abstract interface class RadarGridLevel {
  int get width;
  int get height;
  int get tileWidth;
  int get tileHeight;
  int get tilesAcross;
  int get tilesDown;
}

/// Where a radar's pixels are: its projection, the top-left corner of the
/// full-resolution grid in projected coordinates, and its levels (the full
/// resolution first, coarser ones after), each cut into tiles that are
/// downloaded on their own.
abstract interface class RadarGrid {
  RadarProjection get projection;
  double get originX;
  double get originY;
  List<RadarGridLevel> get levels;

  /// Pixel size of [level] in projected units (y grows downwards from
  /// [originY]).
  double pixelSizeXOf(int level);
  double pixelSizeYOf(int level);

  /// How many metres a pixel of [level] spans east-west at [latitude].
  double pixelMetersOf(int level, double latitude);
}

/// A tile level of a [LatLonGrid].
class LatLonGridLevel implements RadarGridLevel {
  const LatLonGridLevel(
    this.width,
    this.height,
    this.tileWidth,
    this.tileHeight,
  );

  @override
  final int width;
  @override
  final int height;
  @override
  final int tileWidth;
  @override
  final int tileHeight;

  @override
  int get tilesAcross => (width + tileWidth - 1) ~/ tileWidth;
  @override
  int get tilesDown => (height + tileHeight - 1) ~/ tileHeight;
}

/// A latitude/longitude grid with [levelCount] levels, each half the
/// previous one's pixels each way (rounded up), all cut into tiles of
/// [tileSize] pixels.
class LatLonGrid implements RadarGrid {
  LatLonGrid({
    required this.west,
    required this.north,
    required this.lonStep,
    required this.latStep,
    required int width,
    required int height,
    required int tileSize,
    required int levelCount,
  }) : levels = List.unmodifiable([
         for (var k = 0; k < levelCount; k++)
           LatLonGridLevel(
             (width + (1 << k) - 1) >> k,
             (height + (1 << k) - 1) >> k,
             tileSize,
             tileSize,
           ),
       ]);

  /// The grid's top-left corner and its full-resolution pixel size, degrees.
  final double west;
  final double north;
  final double lonStep;
  final double latStep;

  @override
  final List<LatLonGridLevel> levels;

  @override
  RadarProjection get projection => const LatLonProjection();
  @override
  double get originX => west;
  @override
  double get originY => north;

  @override
  double pixelSizeXOf(int level) =>
      lonStep * levels[0].width / levels[level].width;
  @override
  double pixelSizeYOf(int level) =>
      latStep * levels[0].height / levels[level].height;

  @override
  double pixelMetersOf(int level, double latitude) =>
      pixelSizeXOf(level) * 111320 * math.cos(latitude * math.pi / 180);

  /// The latitude/longitude box of a tile of [level] (`index` row by row),
  /// cut off at the grid's edge, and its size in pixels.
  ({
    double west,
    double east,
    double south,
    double north,
    int width,
    int height,
  })
  tileBox(int level, int index) {
    final l = levels[level];
    final c0 = (index % l.tilesAcross) * l.tileWidth;
    final r0 = (index ~/ l.tilesAcross) * l.tileHeight;
    final c1 = math.min(l.width, c0 + l.tileWidth);
    final r1 = math.min(l.height, r0 + l.tileHeight);
    final dx = pixelSizeXOf(level), dy = pixelSizeYOf(level);
    return (
      west: west + c0 * dx,
      east: west + c1 * dx,
      north: north - r0 * dy,
      south: north - r1 * dy,
      width: c1 - c0,
      height: r1 - r0,
    );
  }
}
