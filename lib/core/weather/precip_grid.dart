import 'dart:math' as math;

/// The grid the radar's snow comes from: points every [kPrecipBaseDegrees]
/// (0.05°, ~5 km) of latitude and longitude, or every 2, 4, 8 … of them when
/// the map shows a larger area ([precipStepFor]). A point is named by its
/// indices on the finest grid, so a value fetched zoomed in is used zoomed
/// out too. The points are all that's sent for it: the centre of a ~5 km
/// cell (or coarser), never the rider's position.
const double kPrecipBaseDegrees = 0.05;

/// The radar picture (the screen and half a screen round it) holds at most
/// about this many grid points: ~16 on the screen.
const int kPrecipMaxPicturePoints = 64;

/// A point of the grid, by its indices on the finest grid.
class PrecipPoint {
  const PrecipPoint(this.latIndex, this.lonIndex);

  /// The point named by [key] (see [PrecipPoint.key]).
  factory PrecipPoint.ofKey(int key) =>
      PrecipPoint(key ~/ _lonSpan - _latOffset, key % _lonSpan - _lonOffset);

  final int latIndex;
  final int lonIndex;

  double get latitude => latIndex * kPrecipBaseDegrees;
  double get longitude => lonIndex * kPrecipBaseDegrees;

  /// Latitude and longitude as sent (two decimals: the grid is 0.05°).
  String get latitudeText => latitude.toStringAsFixed(2);
  String get longitudeText => longitude.toStringAsFixed(2);

  /// One int for the point, for maps and to send to an isolate.
  int get key => (latIndex + _latOffset) * _lonSpan + lonIndex + _lonOffset;

  @override
  bool operator ==(Object other) =>
      other is PrecipPoint &&
      other.latIndex == latIndex &&
      other.lonIndex == lonIndex;

  @override
  int get hashCode => key;

  @override
  String toString() => 'PrecipPoint($latitudeText, $longitudeText)';
}

const int _latOffset = 2000, _lonOffset = 4000, _lonSpan = 8000;

/// Every how many finest-grid points the grid runs for an area: a power of
/// two (1-64) that puts at most [kPrecipMaxPicturePoints] in it.
int precipStepFor({
  required double south,
  required double west,
  required double north,
  required double east,
}) {
  for (var step = 1; step < 64; step *= 2) {
    final g = step * kPrecipBaseDegrees;
    final rows = ((north - south) / g).floor() + 1;
    final cols = ((east - west) / g).floor() + 1;
    if (rows * cols <= kPrecipMaxPicturePoints) return step;
  }
  return 64;
}

/// How much of the precipitation is snow (0-1) at the grid's points, for a
/// radar picture — plain data, so it can go to an isolate.
class PrecipField {
  const PrecipField(this.step, this.shares);

  /// No values (yet): the picture is drawn as rain, but still reports
  /// where it rains ([precipPointsAround]).
  const PrecipField.empty(this.step) : shares = const {};

  /// The grid's step, in finest-grid points.
  final int step;

  /// Snow share by [PrecipPoint.key], for points on this step's grid.
  final Map<int, double> shares;

  bool get isEmpty => shares.isEmpty;

  /// The snow share at a place: blended from the four grid points around
  /// it, over those with a value (0 where none has one). Smooth, so the
  /// snow's colours and stars fade in and out instead of following the
  /// grid's lines.
  double shareAt(double latitude, double longitude) {
    if (shares.isEmpty) return 0;
    final g = step * kPrecipBaseDegrees;
    final y = latitude / g, x = longitude / g;
    final i0 = y.floor(), j0 = x.floor();
    final fy = y - i0, fx = x - j0;
    var sum = 0.0, weight = 0.0;
    for (var di = 0; di <= 1; di++) {
      for (var dj = 0; dj <= 1; dj++) {
        final s = shares[PrecipPoint((i0 + di) * step, (j0 + dj) * step).key];
        if (s == null) continue;
        final w = (di == 0 ? 1 - fy : fy) * (dj == 0 ? 1 - fx : fx);
        sum += w * s;
        weight += w;
      }
    }
    return weight > 1e-9 ? sum / weight : 0;
  }
}

/// The grid points whose values [PrecipField.shareAt] blends at a place.
Iterable<PrecipPoint> precipPointsAround(
  double latitude,
  double longitude,
  int step,
) sync* {
  final g = step * kPrecipBaseDegrees;
  final i0 = (latitude / g).floor(), j0 = (longitude / g).floor();
  for (var di = 0; di <= 1; di++) {
    for (var dj = 0; dj <= 1; dj++) {
      yield PrecipPoint((i0 + di) * step, (j0 + dj) * step);
    }
  }
}

/// Squared distance in degrees (longitude shrunk with latitude), to fetch
/// the points nearest the middle of the map first.
double precipDistance2(PrecipPoint p, double latitude, double longitude) {
  final dy = p.latitude - latitude;
  final dx = (p.longitude - longitude) * math.cos(latitude * math.pi / 180);
  return dx * dx + dy * dy;
}
