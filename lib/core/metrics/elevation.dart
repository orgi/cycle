import 'dart:collection';

/// Moving average over the last [window] altitudes. A phone's GPS height
/// jitters by several metres from fix to fix; averaging a few seconds keeps
/// the displayed elevation calm and the climb from counting that jitter.
class AltitudeSmoother {
  AltitudeSmoother({this.window = 5}) : assert(window >= 1);

  final int window;
  final Queue<double> _recent = Queue<double>();
  double _sum = 0;

  /// The smoothed altitude, or null before the first one.
  double? get value => _recent.isEmpty ? null : _sum / _recent.length;

  /// Adds one altitude and returns the smoothed value.
  double add(double altitude) {
    _recent.addLast(altitude);
    _sum += altitude;
    if (_recent.length > window) _sum -= _recent.removeFirst();
    return _sum / _recent.length;
  }

  void reset() {
    _recent.clear();
    _sum = 0;
  }
}

/// Total climb with a hysteresis of [thresholdMeters]: a rise counts once the
/// height has gone up that far from the last low point, and then all of it
/// counts, up to the top; a dip smaller than the threshold doesn't end the
/// climb. So noise smaller than the threshold never adds up, while a real
/// climb is counted in full (not just its steps above the threshold).
class ClimbCounter {
  ClimbCounter({this.thresholdMeters = 5});

  final double thresholdMeters;

  double _climb = 0;
  double? _ref; // the lowest point since the last climb, or the climb's top
  bool _rising = false;

  double get climbMeters => _climb;

  void add(double altitude) {
    final ref = _ref;
    if (ref == null) {
      _ref = altitude;
    } else if (_rising) {
      if (altitude > ref) {
        _climb += altitude - ref;
        _ref = altitude;
      } else if (altitude < ref - thresholdMeters) {
        _rising = false;
        _ref = altitude;
      }
    } else if (altitude < ref) {
      _ref = altitude;
    } else if (altitude > ref + thresholdMeters) {
      _rising = true;
      _climb += altitude - ref;
      _ref = altitude;
    }
  }

  void reset() {
    _climb = 0;
    _ref = null;
    _rising = false;
  }
}

/// One point of an elevation profile: the height at a distance from the start,
/// and (a ride's) the mean speed over the stretch since the point before —
/// for colouring the profile by speed, as the ride's map and details do.
class ProfilePoint {
  const ProfilePoint(this.distanceMeters, this.elevationMeters, {this.speedMps});

  final double distanceMeters;
  final double elevationMeters;

  /// Null where nothing is known (a route's heights, a ride without speeds).
  final double? speedMps;

  @override
  bool operator ==(Object other) =>
      other is ProfilePoint &&
      other.distanceMeters == distanceMeters &&
      other.elevationMeters == elevationMeters &&
      other.speedMps == speedMps;

  @override
  int get hashCode => Object.hash(distanceMeters, elevationMeters, speedMps);

  @override
  String toString() =>
      'ProfilePoint($distanceMeters, $elevationMeters, $speedMps)';
}

/// Height over distance, for the elevation profile charts. Immutable; equal
/// only to itself, so a new one means "redraw".
class ElevationProfile {
  ElevationProfile(List<ProfilePoint> points)
      : points = List.unmodifiable(points);

  const ElevationProfile.empty() : points = const [];

  final List<ProfilePoint> points;

  bool get isEmpty => points.length < 2;

  double get minElevation => points
      .map((p) => p.elevationMeters)
      .fold(double.infinity, (a, b) => b < a ? b : a);

  double get maxElevation => points
      .map((p) => p.elevationMeters)
      .fold(double.negativeInfinity, (a, b) => b > a ? b : a);

  /// The profile thinned to at most about [maxPoints] (enough for a chart a
  /// phone's width wide), keeping the first and last point.
  ElevationProfile thinned(int maxPoints) {
    if (points.length <= maxPoints) return this;
    final step = points.length / maxPoints;
    return ElevationProfile([
      for (var i = 0.0; i < points.length - 1; i += step) points[i.floor()],
      points.last,
    ]);
  }
}

/// Builds a ride's elevation profile as it grows: keeps a point every
/// [spacingMeters] of distance and, past [maxPoints], halves the resolution
/// (doubling the spacing) so a long ride stays a few hundred points. The
/// newest fix is always the profile's last point, so the chart reaches "now".
/// Each point carries the mean speed of the fixes since the point before it
/// (merged on halving, weighted by their fixes), so the profile can be
/// coloured by speed like the ride's map.
class ElevationProfileBuilder {
  ElevationProfileBuilder({this.maxPoints = 400, double spacingMeters = 10})
      : _spacing = spacingMeters,
        _initialSpacing = spacingMeters;

  final int maxPoints;
  final double _initialSpacing;
  double _spacing;
  final List<ProfilePoint> _kept = [];

  /// Per kept point: how many fixes with a speed its mean is made of.
  final List<int> _speedCounts = [];
  ProfilePoint? _head;
  ElevationProfile? _cached;

  /// The fixes since the last kept point: their speeds' sum and count.
  double _speedSum = 0;
  int _speedCount = 0;

  void add(double distanceMeters, double elevationMeters, {double? speedMps}) {
    if (speedMps != null) {
      _speedSum += speedMps;
      _speedCount++;
    }
    final p = ProfilePoint(distanceMeters, elevationMeters,
        speedMps: _speedCount == 0 ? null : _speedSum / _speedCount);
    if (_kept.isEmpty ||
        distanceMeters - _kept.last.distanceMeters >= _spacing) {
      _kept.add(p);
      _speedCounts.add(_speedCount);
      _speedSum = 0;
      _speedCount = 0;
      _head = null;
      if (_kept.length > maxPoints) _halve();
    } else {
      _head = p;
    }
    _cached = null;
  }

  /// Keeps every other point (and the last), each now standing for the
  /// stretches of the points dropped before it.
  void _halve() {
    final points = <ProfilePoint>[], counts = <int>[];
    var sum = 0.0, count = 0;
    for (var i = 0; i < _kept.length; i++) {
      final p = _kept[i];
      final n = _speedCounts[i];
      if (p.speedMps != null) {
        sum += p.speedMps! * n;
        count += n;
      }
      if (i.isEven || i == _kept.length - 1) {
        points.add(ProfilePoint(p.distanceMeters, p.elevationMeters,
            speedMps: count == 0 ? null : sum / count));
        counts.add(count);
        sum = 0;
        count = 0;
      }
    }
    _kept
      ..clear()
      ..addAll(points);
    _speedCounts
      ..clear()
      ..addAll(counts);
    _spacing *= 2;
  }

  ElevationProfile get profile => _cached ??= ElevationProfile([
        ..._kept,
        ?_head,
      ]);

  void reset() {
    _kept.clear();
    _speedCounts.clear();
    _head = null;
    _speedSum = 0;
    _speedCount = 0;
    _spacing = _initialSpacing;
    _cached = null;
  }
}

/// The road's gradient where the rider is, in whole percent, from the GPS
/// heights over the last [windowMeters] ridden: the least-squares slope of
/// height over distance. A phone's GPS height is too noisy for anything
/// shorter. Replayed over the A33's rides (whole-metre heights, summer and
/// autumn 2026) against a reference profile averaged from 54 rides of one
/// commute, the slope over the last 50 m was off by 3.7 % half of the time
/// (12 % one time in ten), over 100 m by 1.8 % (6 %), over 150 m by 1.3 %
/// (4.3 %), over 200 m by 1.0 % (3.3 %). 150 m is the compromise: a climb
/// shows in full after ~20 s at 25 km/h; a short ramp (an underpass) hardly
/// shows at all.
///
/// The shown value changes only once the slope is [hysteresisPercent] away
/// from it: without that, on 80 of the A33's rides the noise changed the
/// shown percent every 2.5 s (median), with it every 5 s.
///
/// Fed only while moving (a stop adds no distance, and the height wanders);
/// a stop keeps the last value. Null until the fixes span [minSpanMeters],
/// and again after a gap in the fixes (a tunnel) until they do.
class GradeMeter {
  GradeMeter({
    this.windowMeters = 150,
    double? minSpanMeters,
    this.hysteresisPercent = 0.8,
  }) : minSpanMeters = minSpanMeters ?? windowMeters * 0.6;

  final double windowMeters;
  final double minSpanMeters;
  final double hysteresisPercent;

  final Queue<ProfilePoint> _window = Queue<ProfilePoint>();
  int? _shown;

  /// The gradient shown, in whole percent (uphill positive), or null.
  int? get percent => _shown;

  /// The slope over the window, unrounded (percent), or null.
  double? get rawPercent {
    final n = _window.length;
    if (n < 3 ||
        _window.last.distanceMeters - _window.first.distanceMeters <
            minSpanMeters) {
      return null;
    }
    // Relative to the newest point: small numbers, no float trouble.
    final x0 = _window.last.distanceMeters, y0 = _window.last.elevationMeters;
    var sx = 0.0, sy = 0.0;
    for (final p in _window) {
      sx += p.distanceMeters - x0;
      sy += p.elevationMeters - y0;
    }
    final mx = sx / n, my = sy / n;
    var sxx = 0.0, sxy = 0.0;
    for (final p in _window) {
      final dx = p.distanceMeters - x0 - mx;
      sxx += dx * dx;
      sxy += dx * (p.elevationMeters - y0 - my);
    }
    return sxx <= 0 ? null : sxy / sxx * 100;
  }

  /// Adds the height [altitude] at [distanceMeters] from the start. Ignored
  /// unless the distance grew (standing still, or auto-paused).
  void add(double distanceMeters, double altitude) {
    if (_window.isNotEmpty && distanceMeters <= _window.last.distanceMeters) {
      return;
    }
    _window.addLast(ProfilePoint(distanceMeters, altitude));
    while (_window.first.distanceMeters < distanceMeters - windowMeters) {
      _window.removeFirst();
    }
    final raw = rawPercent;
    if (raw == null) {
      _shown = null; // what it showed was the road before the gap
      return;
    }
    final shown = _shown;
    if (shown == null || (raw - shown).abs() >= hysteresisPercent) {
      _shown = raw.round();
    }
  }

  void reset() {
    _window.clear();
    _shown = null;
  }
}

/// Below this speed (m/s, ~1 km/h) a fix adds no climb: standing still, the
/// GPS height wanders by metres over minutes, which no threshold tells apart
/// from a climb. Slow uphill hiking is still above it. A point without a
/// speed (some imported rides) counts as moving.
const double kClimbMinSpeedMps = 0.3;

bool _moving(double? speedMps) =>
    speedMps == null || speedMps >= kClimbMinSpeedMps;

/// A ride's elevation as it records: the smoothed current height, the climb
/// so far, the gradient where the rider is and the profile from the start
/// (with the speeds, to colour it). Fed with the same fixes a ride saves, in
/// the same way [rideClimbMeters] reads them back, so the live CLIMB and the
/// saved ride's ascent agree.
class RideElevation {
  final AltitudeSmoother _smoother = AltitudeSmoother();
  final ClimbCounter _climb = ClimbCounter();
  final GradeMeter _grade = GradeMeter();
  final ElevationProfileBuilder _profile = ElevationProfileBuilder();

  /// The current (smoothed) height, or null before the first one.
  double? get elevationMeters => _smoother.value;
  double get climbMeters => _climb.climbMeters;

  /// The road's gradient here, whole percent, or null (see [GradeMeter]).
  int? get gradePercent => _grade.percent;
  ElevationProfile get profile => _profile.profile;

  /// Adds one fix's altitude (none: nothing to add) at [distanceMeters] from
  /// the ride's start, moving at [speedMps].
  void add(double? altitude, double distanceMeters, double? speedMps) {
    if (altitude == null) return;
    final smoothed = _smoother.add(altitude);
    if (_moving(speedMps)) {
      _climb.add(smoothed);
      // The raw height: the least-squares fit is the smoothing, and the
      // moving average would lag the distance by a few fixes.
      _grade.add(distanceMeters, altitude);
    }
    _profile.add(distanceMeters, smoothed, speedMps: speedMps);
  }

  void reset() {
    _smoother.reset();
    _climb.reset();
    _grade.reset();
    _profile.reset();
  }
}

/// The climb of a saved ride's points (their altitudes and speeds in order;
/// points without a height are skipped), counted the way [RideElevation]
/// counts it live.
double rideClimbMeters(Iterable<({double? altitude, double? speedMps})> points) {
  final smoother = AltitudeSmoother();
  final climb = ClimbCounter();
  for (final p in points) {
    final a = p.altitude;
    if (a == null) continue;
    final smoothed = smoother.add(a);
    if (_moving(p.speedMps)) climb.add(smoothed);
  }
  return climb.climbMeters;
}
