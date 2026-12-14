import 'dart:math' as math;

import '../weather/ride_weather.dart';
import '../weather/wind.dart';
import 'power_estimate.dart';

/// The gradient window for a saved ride: 150 m like the live `GradeMeter`'s
/// (chosen against the A33's rides), but centred, since the whole ride is
/// known.
const double kRideGradeWindowMeters = 150;

/// The gradient (percent, uphill positive) at every sample: the
/// least-squares slope of the heights over [windowMeters] of distance centred
/// on it (cut short at the ride's ends). Null where the heights there are
/// too few (< 3) or span less than 60 % of the window.
List<double?> rideGrades(
  List<RideSample> samples,
  List<double> distances, {
  double windowMeters = kRideGradeWindowMeters,
}) {
  final n = samples.length;
  final out = List<double?>.filled(n, null);
  final half = windowMeters / 2;
  var lo = 0, hi = 0;
  for (var i = 0; i < n; i++) {
    final d = distances[i];
    while (distances[lo] < d - half) {
      lo++;
    }
    while (hi + 1 < n && distances[hi + 1] <= d + half) {
      hi++;
    }
    // Relative to this sample: small numbers, no float trouble.
    var count = 0;
    var sx = 0.0, sy = 0.0;
    double? y0, first, last;
    for (var j = lo; j <= hi; j++) {
      final h = samples[j].altitude;
      if (h == null) continue;
      y0 ??= h;
      final x = distances[j] - d;
      first ??= x;
      last = x;
      sx += x;
      sy += h - y0;
      count++;
    }
    if (count < 3 || last! - first! < windowMeters * 0.6) continue;
    final mx = sx / count, my = sy / count;
    var sxx = 0.0, sxy = 0.0;
    for (var j = lo; j <= hi; j++) {
      final h = samples[j].altitude;
      if (h == null) continue;
      final dx = distances[j] - d - mx;
      sxx += dx * dx;
      sxy += dx * (h - y0! - my);
    }
    if (sxx > 0) out[i] = sxy / sxx * 100;
  }
  return out;
}

/// A ride's estimated power.
class RidePower {
  const RidePower({
    required this.workJoules,
    required this.movingSeconds,
    required this.into,
    required this.withWind,
    required this.withGrade,
    this.tooFastSeconds = 0,
    this.distanceMeters = 0,
  });

  /// What the rider put into the pedals over the whole ride.
  final double workJoules;

  /// The time spent moving (≥ [kPowerMovingMps]); coasting counts, standing
  /// doesn't.
  final double movingSeconds;

  /// What the pedalling went into (J, each ≥ 0): the parts that needed power
  /// at the moments the rider pedalled. They add up to more than
  /// [workJoules] where a descent or a tailwind helped.
  final PowerParts into;

  /// The ride's weather gave the wind (else: still air).
  final bool withWind;

  /// The ride had heights for a gradient (else: flat).
  final bool withGrade;

  /// Time that would have taken more than [kMaxHumanWatts] (a car, a train,
  /// a GPS glitch): left out of [workJoules] and [movingSeconds].
  final double tooFastSeconds;

  /// The distance covered over [movingSeconds] and [tooFastSeconds].
  final double distanceMeters;

  /// Whether it was a ride someone pedalled: on average no faster than
  /// [kMaxRideAvgMps], and at most a fifth of it too fast. Else the estimate
  /// says nothing useful. (On the A33's ~400 rides over 5 km: a car ride at
  /// 80 km/h with 12 % too fast; the bike rides at most 2.6 %, and 9 % for
  /// one with fixes a few seconds apart and a 128 km/h glitch.)
  bool get plausible {
    final total = movingSeconds + tooFastSeconds;
    return total > 0 &&
        tooFastSeconds <= 0.2 * total &&
        distanceMeters / total <= kMaxRideAvgMps;
  }

  /// Average over the moving time, coasting counted as 0 W.
  double get avgWatts => movingSeconds <= 0 ? 0 : workJoules / movingSeconds;

  double get workKj => workJoules / 1000;

  /// Food energy burnt for it: muscles turn ~24 % of theirs into work, and
  /// 1 kcal = 4.184 kJ — so kcal ≈ kJ of work.
  double get kcal => workJoules / 0.24 / 4184;

  /// The shares of [into] (0…1, adding up to 1), or null with nothing in it.
  ({double climb, double rolling, double air, double acceleration})? get shares {
    final total = into.climbW + into.rollingW + into.airW + into.accelerationW;
    if (total <= 0) return null;
    return (
      climb: into.climbW / total,
      rolling: into.rollingW / total,
      air: into.airW / total,
      acceleration: into.accelerationW / total,
    );
  }
}

/// A gap in the fixes longer than this (s): the speed between is the
/// distance over the time, the acceleration unknown (0).
const double _gapSeconds = 10;

/// More than this (W) isn't anyone pedalling — only track sprinters top it,
/// for seconds: a car, a train, or a GPS glitch. (A car at 75 km/h needs
/// about this in the model; at 80 km/h the A33's one car ride needed more
/// than 2000 W for only 12 % of its time.)
const double kMaxHumanWatts = 1500;

/// A ride averaging more than this (m/s, 45 km/h) wasn't pedalled: even fast
/// e-bikes stop helping at 45 km/h.
const double kMaxRideAvgMps = 12.5;

/// The speeds' moving average, [half] samples each way.
List<double> _smoothed(List<double> raw, int half) {
  final n = raw.length;
  final out = List<double>.filled(n, 0);
  for (var i = 0; i < n; i++) {
    final a = math.max(0, i - half), b = math.min(n - 1, i + half);
    var sum = 0.0;
    for (var j = a; j <= b; j++) {
      sum += raw[j];
    }
    out[i] = sum / (b - a + 1);
  }
  return out;
}

/// Estimates the power over a saved ride, interval by interval between its
/// samples: their speeds (smoothed over five samples; the acceleration from
/// them smoothed over nine — GPS speeds jitter from fix to fix, and with
/// five the A33's rides spent a median 6.5 % of their work "speeding up",
/// with nine 4.7 %, the rest being their stops), the gradient from the heights ([rideGrades]) and, with
/// the ride's [weather], the wind along the way at the rider's height and
/// the air's density from the temperature and height. Null for a ride that
/// never moved.
RidePower? ridePowerOf(
  List<RideSample> samples, {
  required double massKg,
  required double cdaM2,
  required double crr,
  RideWeather? weather,
}) {
  final n = samples.length;
  if (n < 2) return null;
  final distances = rideDistances(samples);
  final grades = rideGrades(samples, distances);
  final withGrade = grades.any((g) => g != null);
  // Where there's none (the first and last metres, a stretch without
  // heights): the nearest one before, else after.
  double? before;
  for (var i = 0; i < n; i++) {
    grades[i] = before = grades[i] ?? before;
  }
  double? after;
  for (var i = n - 1; i >= 0; i--) {
    grades[i] = after = grades[i] ?? after;
  }
  final headings = rideHeadings(samples, distances);

  // Each sample's speed (its own, else from the distance to its neighbours),
  // then averaged over five.
  final raw = List<double>.filled(n, 0);
  for (var i = 0; i < n; i++) {
    final own = samples[i].speedMps;
    if (own != null) {
      raw[i] = own;
      continue;
    }
    final a = math.max(0, i - 1), b = math.min(n - 1, i + 1);
    final dt = samples[b].time.difference(samples[a].time).inMilliseconds / 1000;
    raw[i] = dt > 0 ? (distances[b] - distances[a]) / dt : 0;
  }
  final speeds = _smoothed(raw, 2);
  final calmer = _smoothed(raw, 4);

  var work = 0.0, moving = 0.0, tooFast = 0.0, covered = 0.0;
  var into = PowerParts.zero;
  var withWind = false;
  for (var i = 0; i + 1 < n; i++) {
    final dt =
        samples[i + 1].time.difference(samples[i].time).inMilliseconds / 1000;
    if (dt <= 0) continue;
    final gap = dt > _gapSeconds;
    final v = gap
        ? (distances[i + 1] - distances[i]) / dt
        : (speeds[i] + speeds[i + 1]) / 2;
    if (v < kPowerMovingMps) continue;
    covered += distances[i + 1] - distances[i];
    final acceleration = gap ? 0.0 : (calmer[i + 1] - calmer[i]) / dt;
    final g0 = grades[i], g1 = grades[i + 1];
    final grade = g0 != null && g1 != null ? (g0 + g1) / 2 : g0 ?? g1 ?? 0;
    final w = weather?.at(distances[i], samples[i].time);
    final heading = headings[i + 1] ?? headings[i];
    var headwind = 0.0;
    if (w != null && heading != null) {
      headwind =
          headwindPart(w.windKmh, w.windFromDegrees, heading) / 3.6 * kWindAtRider;
      withWind = true;
    }
    final parts = powerParts(
      speedMps: v,
      massKg: massKg,
      cdaM2: cdaM2,
      crr: crr,
      gradePercent: grade,
      headwindMps: headwind,
      accelerationMps2: acceleration,
      densityKgM3: airDensity(
          temperatureC: w?.temperatureC, altitudeMeters: samples[i].altitude),
    );
    final pedal = parts.pedalW;
    if (pedal > kMaxHumanWatts) {
      tooFast += dt;
      continue;
    }
    moving += dt;
    if (pedal <= 0) continue;
    work += pedal * dt;
    into = into +
        PowerParts(
          climbW: math.max(0, parts.climbW) * dt,
          rollingW: math.max(0, parts.rollingW) * dt,
          airW: math.max(0, parts.airW) * dt,
          accelerationW: math.max(0, parts.accelerationW) * dt,
        );
  }
  if (moving <= 0 && tooFast <= 0) return null;
  return RidePower(
    tooFastSeconds: tooFast,
    distanceMeters: covered,
    workJoules: work,
    movingSeconds: moving,
    into: into,
    withWind: withWind,
    withGrade: withGrade,
  );
}

/// A power meter's average over the moving time (coasting zeros included),
/// from points' speeds and watts; null unless at least half of the moving
/// points have a reading (a meter that was only on for a bit isn't the
/// ride's).
double? meteredAvgWatts(Iterable<({double? speedMps, num? watts})> points) {
  var moving = 0, metered = 0;
  var sum = 0.0;
  for (final p in points) {
    if ((p.speedMps ?? 0) < kPowerMovingMps) continue;
    moving++;
    final w = p.watts;
    if (w == null) continue;
    metered++;
    sum += w;
  }
  if (metered == 0 || metered * 2 < moving) return null;
  return sum / metered;
}
