import 'dart:math' as math;

import '../motion/mount_calibration.dart';
import '../motion/offset_fit.dart';
import '../weather/ride_weather.dart';
import '../weather/wind.dart';
import 'power_estimate.dart';

/// The gradient window for a saved ride: 150 m like the live `GradeMeter`'s
/// (chosen against the A33's rides), but centred, since the whole ride is
/// known.
const double kRideGradeWindowMeters = 150;

/// A saved ride's gradient takes at least this many fixes, however far
/// apart: with a fix every 3 s at 45 km/h (the A33's rides in July 2026),
/// 150 m held 3-4 heights jumping 10-30 m between fixes, and the fit read
/// +5 % on a road falling 6 % — a descent became a 1000 W climb. At a fix a
/// second, 150 m at riding pace has more than this anyway.
const int kRideGradeMinFixes = 15;

/// Each height as the median of the five around it (those with one): a
/// lone jump of the GPS height is gone, a real slope stays.
List<double?> _medianHeights(List<RideSample> samples) {
  final n = samples.length;
  final out = List<double?>.filled(n, null);
  final near = <double>[];
  for (var i = 0; i < n; i++) {
    if (samples[i].altitude == null) continue;
    near.clear();
    for (var j = math.max(0, i - 2); j <= math.min(n - 1, i + 2); j++) {
      final h = samples[j].altitude;
      if (h != null) near.add(h);
    }
    near.sort();
    out[i] = near.length.isOdd
        ? near[near.length ~/ 2]
        : (near[near.length ~/ 2 - 1] + near[near.length ~/ 2]) / 2;
  }
  return out;
}

/// The gradient (percent, uphill positive) at every sample: the
/// least-squares slope of the heights (each the median of five, against GPS
/// jumps) over [windowMeters] of distance centred on it — or over
/// [kRideGradeMinFixes] fixes where that's further — cut short at the
/// ride's ends. Null where the heights there are too few (< 3) or span less
/// than 60 % of the window.
List<double?> rideGrades(
  List<RideSample> samples,
  List<double> distances, {
  double windowMeters = kRideGradeWindowMeters,
}) {
  final n = samples.length;
  final out = List<double?>.filled(n, null);
  final heights = _medianHeights(samples);
  final half = windowMeters / 2;
  const reach = kRideGradeMinFixes ~/ 2;
  var lo = 0, hi = 0;
  for (var i = 0; i < n; i++) {
    final d = distances[i];
    while (distances[lo] < d - half) {
      lo++;
    }
    while (hi + 1 < n && distances[hi + 1] <= d + half) {
      hi++;
    }
    // At least [kRideGradeMinFixes] fixes, however far apart they are.
    final a = math.max(0, math.min(lo, i - reach));
    final b = math.min(n - 1, math.max(hi, i + reach));
    // Relative to this sample: small numbers, no float trouble.
    var count = 0;
    var sx = 0.0, sy = 0.0;
    double? y0, first, last;
    for (var j = a; j <= b; j++) {
      final h = heights[j];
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
    for (var j = a; j <= b; j++) {
      final h = heights[j];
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
    this.best = const [],
    this.withMotion = false,
    this.motionOffset,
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

  /// The phone's motion sensors gave the climbing and speeding up (where it
  /// was in its calibrated mount), instead of the heights.
  final bool withMotion;

  /// The mount's zero error this ride's heights showed, and how well (null:
  /// too little distance, or no motion).
  final ({double offset, double sigma})? motionOffset;

  /// Time that would have taken more than [kMaxHumanWatts] (a car, a train,
  /// a GPS glitch): left out of [workJoules] and [movingSeconds].
  final double tooFastSeconds;

  /// The distance covered over [movingSeconds] and [tooFastSeconds].
  final double distanceMeters;

  /// The best average over each of [kBestEffortSeconds] that fits into the
  /// moving time, shortest first.
  final List<({int seconds, double watts})> best;

  /// Whether it was a ride someone pedalled: on average no faster than
  /// [kMaxRideAvgMps], and at most a fifth of it too fast. Else the estimate
  /// says nothing useful. (On the A33's ~400 rides over 5 km: a car ride at
  /// 80 km/h with 12 % too fast; the bike rides at most 7 %, a glitch's
  /// neighbours included.)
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

/// The durations a ride's best efforts are given for (s). Not shorter: over
/// a second or a few, the estimate is mostly GPS noise (a jump of the speed
/// reads as a sprint, a bad height as a wall). Over a minute it evens out —
/// the work speeding up is the change of the kinetic energy, which only
/// depends on the speeds at the window's ends, and climbing's is the height
/// gained — and 20 minutes is what riders estimate their FTP from.
const List<int> kBestEffortSeconds = [60, 300, 1200];

/// The highest average of a power that is [watts]\[i] from [times]\[i] to
/// [times]\[i + 1] (s, ascending; [watts] one shorter) over any [seconds],
/// wherever the window starts — not only at a sample. Null if [times] span
/// less than [seconds].
///
/// The energy up to a time is piecewise linear in it, so a window's energy
/// is too, in where it starts; its maximum is where the window's start or
/// end meets a sample's time. Both are tried, with pointers that only move
/// on: O(n).
double? bestAverageWatts(
  List<double> times,
  List<double> watts,
  double seconds,
) {
  final n = times.length;
  if (n < 2 || seconds <= 0 || times[n - 1] - times[0] < seconds) return null;
  final energy = List<double>.filled(n, 0);
  for (var i = 0; i + 1 < n; i++) {
    energy[i + 1] = energy[i] + watts[i] * (times[i + 1] - times[i]);
  }
  // The energy up to [t], given the sample [j] at or before it.
  double energyAt(double t, int j) =>
      j + 1 < n ? energy[j] + watts[j] * (t - times[j]) : energy[j];
  var best = 0.0;
  // Starting at a sample.
  var j = 0;
  for (var k = 0; k < n && times[k] + seconds <= times[n - 1]; k++) {
    final end = times[k] + seconds;
    while (j + 1 < n && times[j + 1] <= end) {
      j++;
    }
    best = math.max(best, energyAt(end, j) - energy[k]);
  }
  // Ending at a sample.
  j = 0;
  for (var k = 0; k < n; k++) {
    final start = times[k] - seconds;
    if (start < times[0]) continue;
    while (j + 1 < n && times[j + 1] <= start) {
      j++;
    }
    best = math.max(best, energy[k] - energyAt(start, j));
  }
  return best / seconds;
}

/// How many samples each way the speeds are averaged for the acceleration.
const int _calmerReach = 4;

/// Each value as the median of the five around it.
List<double> _median5(List<double> raw) {
  final n = raw.length;
  final out = List<double>.filled(n, 0);
  final near = <double>[];
  for (var i = 0; i < n; i++) {
    near.clear();
    for (var j = math.max(0, i - 2); j <= math.min(n - 1, i + 2); j++) {
      near.add(raw[j]);
    }
    near.sort();
    out[i] = near.length.isOdd
        ? near[near.length ~/ 2]
        : (near[near.length ~/ 2 - 1] + near[near.length ~/ 2]) / 2;
  }
  return out;
}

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
/// samples: their speeds (the median of five against a glitch's fix or two,
/// then averaged over five; the acceleration from them averaged over nine —
/// GPS speeds jitter from fix to fix, and over five the A33's rides spent a
/// median 6.5 % of their work "speeding up", over nine ~5 %, the rest being
/// their stops), the gradient from the heights ([rideGrades]) and, with
/// the ride's [weather], the wind along the way at the rider's height and
/// the air's density from the temperature and height. Null for a ride that
/// never moved.
///
/// With [motionForward] (each sample's forward force from a calibrated
/// mount, m/s², over the time since the sample before; null where the
/// phone wasn't in it), those intervals take climbing and speeding up
/// together from it ([rideMotionForces]) — the zero error fitted against
/// the ride's heights, starting from [motionPrior] (the bike's learned
/// one).
RidePower? ridePowerOf(
  List<RideSample> samples, {
  required double massKg,
  required double cdaM2,
  required double crr,
  RideWeather? weather,
  List<double?>? motionForward,
  ({double offset, double sigma})? motionPrior,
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
  // A fix or two of a GPS glitch is dropped by a median of five before the
  // averaging, which would spread it.
  final steady = _median5(raw);
  final speeds = _smoothed(steady, 2);
  final calmer = _smoothed(steady, _calmerReach);
  final motion = motionForward == null
      ? null
      : rideMotionForces(
          samples,
          distances,
          speeds,
          motionForward,
          prior: motionPrior ?? (offset: 0, sigma: kMountOffsetSigma),
        );
  var withMotion = false;

  // Each interval's power first (null: no time, or standing).
  final m = n - 1;
  final dts = List<double>.filled(m, 0);
  final partsAt = List<PowerParts?>.filled(m, null);
  var withWind = false;
  for (var i = 0; i < m; i++) {
    final dt =
        samples[i + 1].time.difference(samples[i].time).inMilliseconds / 1000;
    if (dt <= 0) continue;
    dts[i] = dt;
    final gap = dt > _gapSeconds;
    final v = gap
        ? (distances[i + 1] - distances[i]) / dt
        : (speeds[i] + speeds[i + 1]) / 2;
    if (v < kPowerMovingMps) continue;
    final acceleration = gap ? 0.0 : (calmer[i + 1] - calmer[i]) / dt;
    final g0 = grades[i], g1 = grades[i + 1];
    var grade = g0 != null && g1 != null ? (g0 + g1) / 2 : g0 ?? g1 ?? 0;
    // The motion sensors' force is speeding up and slope together: the
    // slope is what's left after the speeds' change.
    final force = gap ? null : motion?.forces[i + 1];
    if (force != null) {
      final sine = ((force - acceleration) / kGravity).clamp(-0.5, 0.5);
      grade = math.tan(math.asin(sine)) * 100;
      withMotion = true;
    }
    final w = weather?.at(distances[i], samples[i].time);
    final heading = headings[i + 1] ?? headings[i];
    var headwind = 0.0;
    if (w != null && heading != null) {
      headwind =
          headwindPart(w.windKmh, w.windFromDegrees, heading) / 3.6 * kWindAtRider;
      withWind = true;
    }
    partsAt[i] = powerParts(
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
  }
  // Too fast for anyone — and the intervals the averaging carried some of
  // that speed into, or a 3 s glitch at 126 km/h added 20 W to the ride's
  // best minute.
  final tooFastAt = List<bool>.filled(m, false);
  for (var i = 0; i < m; i++) {
    if ((partsAt[i]?.pedalW ?? 0) <= kMaxHumanWatts) continue;
    for (var j = math.max(0, i - _calmerReach);
        j <= math.min(m - 1, i + _calmerReach);
        j++) {
      tooFastAt[j] = true;
    }
  }

  var work = 0.0, moving = 0.0, tooFast = 0.0, covered = 0.0;
  // The power over the moving time, for the best efforts: like the average,
  // a stop doesn't count (a red light doesn't end an effort), coasting does
  // (0 W). A stretch too fast for anyone isn't in it either.
  final effortTimes = <double>[0];
  final effortWatts = <double>[];
  var into = PowerParts.zero;
  for (var i = 0; i < m; i++) {
    final parts = partsAt[i];
    if (parts == null) continue;
    final dt = dts[i];
    covered += distances[i + 1] - distances[i];
    if (tooFastAt[i]) {
      tooFast += dt;
      continue;
    }
    final pedal = parts.pedalW;
    moving += dt;
    effortTimes.add(moving);
    effortWatts.add(math.max(0, pedal));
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
    best: [
      for (final seconds in kBestEffortSeconds)
        if (bestAverageWatts(effortTimes, effortWatts, seconds.toDouble())
            case final watts?)
          (seconds: seconds, watts: watts),
    ],
    tooFastSeconds: tooFast,
    distanceMeters: covered,
    workJoules: work,
    movingSeconds: moving,
    into: into,
    withWind: withWind,
    withGrade: withGrade || withMotion,
    withMotion: withMotion,
    motionOffset: withMotion ? motion?.fit : null,
  );
}

/// The forward forces of a ride's samples (m/s², speeding up + g × slope;
/// null where there's none), smoothed (the median of five against a kerb's
/// knock, then the mean of five) and with the mount's zero error taken off:
/// [prior] with what this ride's heights say ([OffsetFit] — the height the
/// forces add up, ∫ force/g ds less the speed's change, drifts from the
/// GPS's by the zero error per metre). [fit] is the ride's own measurement.
({List<double?> forces, ({double offset, double sigma})? fit})
    rideMotionForces(
  List<RideSample> samples,
  List<double> distances,
  List<double> speeds,
  List<double?> raw, {
  required ({double offset, double sigma}) prior,
}) {
  final n = samples.length;
  final heights = _medianHeights(samples);
  final fit = OffsetFit();
  var own = 0.0;
  var running = false;
  for (var i = 1; i < n; i++) {
    final f = raw[i];
    final dt =
        samples[i].time.difference(samples[i - 1].time).inMilliseconds / 1000;
    if (f == null || dt <= 0 || dt > _gapSeconds) {
      running = false;
      continue;
    }
    if (!running) {
      fit.newRun();
      own = 0;
      running = true;
      final h = heights[i - 1];
      if (h != null && speeds[i - 1] >= 2) fit.add(distances[i - 1], own - h);
    }
    own += f / kGravity * (distances[i] - distances[i - 1]) -
        (speeds[i] * speeds[i] - speeds[i - 1] * speeds[i - 1]) /
            (2 * kGravity);
    final h = heights[i];
    if (h != null && speeds[i] >= 2) fit.add(distances[i], own - h);
  }
  final measured = fit.result;
  final offset =
      measured == null ? prior.offset : combineOffsets(prior, measured).offset;

  // Median of five, then mean of five, over the samples that have one.
  final medians = List<double?>.filled(n, null);
  final near = <double>[];
  for (var i = 0; i < n; i++) {
    if (raw[i] == null) continue;
    near.clear();
    for (var j = math.max(0, i - 2); j <= math.min(n - 1, i + 2); j++) {
      if (raw[j] case final v?) near.add(v);
    }
    near.sort();
    medians[i] = near.length.isOdd
        ? near[near.length ~/ 2]
        : (near[near.length ~/ 2 - 1] + near[near.length ~/ 2]) / 2;
  }
  final forces = List<double?>.filled(n, null);
  for (var i = 0; i < n; i++) {
    if (medians[i] == null) continue;
    var sum = 0.0, count = 0;
    for (var j = math.max(0, i - 2); j <= math.min(n - 1, i + 2); j++) {
      if (medians[j] case final v?) {
        sum += v;
        count++;
      }
    }
    forces[i] = sum / count - kGravity * offset;
  }
  return (forces: forces, fit: measured);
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

/// A power meter's highest reading over a ride's points (null without
/// one). Its readings are real, a second at a time, so unlike the estimate
/// its maximum means something.
int? meteredMaxWatts(Iterable<num?> watts) {
  int? max;
  for (final w in watts) {
    if (w == null) continue;
    final r = w.round();
    if (max == null || r > max) max = r;
  }
  return max;
}
