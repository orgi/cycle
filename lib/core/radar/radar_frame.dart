import 'dart:math' as math;
import 'dart:typed_data';

import 'radar_grid.dart';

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

/// Whose radar pictures they are, and how they come.
enum RadarProvider {
  /// DWD's composite ("RV", precipitation every 5 minutes on a 1 km grid,
  /// out 3-10 minutes after its time): Germany and ~150 km around. Its rates
  /// are what DWD's own map shows, snow included.
  dwd(
    owner: 'DWD',
    interval: Duration(minutes: 5),
    publishDelay: Duration(minutes: 4),
    notYetRetry: Duration(minutes: 1),
    maxAge: Duration(minutes: 30),
    // A frame can be 15 minutes old just before the next arrives (out up to
    // 10 minutes after its time, seen on 15 Dec 2026), so not before 20.
    staleAfter: Duration(minutes: 20),
    snowAsRain: false,
    maxTiles: 6,
    forecastRange: Duration(hours: 2),
  ),

  /// EUMETNET's European composite (OPERA "RATE", 2 km, every 15 minutes,
  /// out ~12 minutes after its time): wherever DWD's doesn't reach. Its rate
  /// is the reflectivity read as rain, also where it snows.
  opera(
    owner: 'EUMETNET',
    interval: Duration(minutes: 15),
    publishDelay: Duration(minutes: 13),
    notYetRetry: Duration(minutes: 2),
    maxAge: Duration(minutes: 45),
    staleAfter: Duration(minutes: 30),
    snowAsRain: true,
    maxTiles: 4,
  );

  const RadarProvider({
    required this.owner,
    required this.interval,
    required this.publishDelay,
    required this.notYetRetry,
    required this.maxAge,
    required this.staleAfter,
    required this.snowAsRain,
    required this.maxTiles,
    this.forecastRange = Duration.zero,
  });

  /// Who the credit names (© …).
  final String owner;

  /// A picture every [interval]; one is reliably out [publishDelay] after
  /// its time, and asked for again every [notYetRetry] while it isn't yet.
  final Duration interval;
  final Duration publishDelay;
  final Duration notYetRetry;

  /// Rain moves 30-60 km/h: a picture older than [maxAge] isn't shown, and
  /// from [staleAfter] (one missed, or more for DWD's) its age is shown
  /// with it.
  final Duration maxAge;
  final Duration staleAfter;

  /// Whether its rate is the reflectivity read as rain wherever it falls —
  /// then snow is converted to snowfall when drawn.
  final bool snowAsRain;

  /// How far its rain is averaged when drawn, in pixels each way, at
  /// [level]: DWD's full 1 km grid 4 (σ 1.4 km, the look the rider chose on
  /// 1 km data), anything ≥ 2 km 2 (σ 2 km on OPERA's grid).
  int smoothRadiusAt(int level) => this == dwd && level == 0 ? 4 : 2;

  /// At most this many tiles for one picture (else a coarser level):
  /// DWD's are 256 pixels (~280 km at 1 km), OPERA's 512 (1024 km at 2 km).
  final int maxTiles;

  /// How far ahead it forecasts, a picture every [interval] (DWD's nowcast:
  /// 2 hours from each analysis; OPERA none).
  final Duration forecastRange;
}

/// One radar picture with the tiles loaded so far, packed as in
/// `radarLevelOf`. Immutable: [withTiles] makes a new frame, so widgets can
/// tell by identity that something changed.
class RadarFrame {
  RadarFrame({
    required this.time,
    required this.image,
    this.provider = RadarProvider.opera,
    this.issued,
    Map<RadarTileKey, Uint8List> tiles = const {},
  }) : tiles = Map.unmodifiable(tiles);

  /// The time it shows (UTC): when it was observed, or for a forecast the
  /// time it's forecast for.
  final DateTime time;
  final RadarGrid image;
  final RadarProvider provider;

  /// For a forecast, the observed picture (its time) it was made from; null
  /// for an observed picture.
  final DateTime? issued;
  final Map<RadarTileKey, Uint8List> tiles;

  bool get isForecast => issued != null;

  /// The level and tiles to load for [area] ([radarTilesFor]).
  ({int level, List<int> tiles}) tilesFor(RadarArea area) =>
      radarTilesFor(image, area, maxTiles: provider.maxTiles);

  RadarFrame withTiles(Map<RadarTileKey, Uint8List> more) => RadarFrame(
    time: time,
    image: image,
    provider: provider,
    issued: issued,
    tiles: {...tiles, ...more},
  );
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
  RadarGrid image,
  RadarArea area, {
  int maxTiles = 4,
}) {
  var level = 0;
  final latitude = (area.north + area.south) / 2;
  for (var l = 1; l < image.levels.length; l++) {
    if (image.pixelMetersOf(l, latitude) <= 2 * area.metersPerPixel) level = l;
  }
  while (true) {
    final tiles = _tilesOf(image, level, area);
    if (tiles.length <= maxTiles || level == image.levels.length - 1) {
      return (level: level, tiles: tiles);
    }
    level++;
  }
}

List<int> _tilesOf(RadarGrid image, int level, RadarArea area) {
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
