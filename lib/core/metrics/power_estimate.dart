import 'dart:collection';
import 'dart:math' as math;

/// A rough estimate of the power a rider puts into the pedals, from what the
/// phone knows: speed, gradient, the weather model's wind, the weights and
/// the kind of bike. The usual model (Martin et al. 1998, as in most power
/// calculators): the power goes into lifting rider and bike, rolling the
/// tyres, pushing the air and speeding up, plus the drivetrain's losses.
/// Rough: the gradient from the GPS is off by a percent or so (~60 W at
/// 25 km/h), the wind near the road is a guess from the 10 m wind, and drag
/// area and rolling resistance are typical values, not measured ones.

const double kGravity = 9.80665;

/// Chain and gears: ~3 % of the rider's power is lost on the way to the
/// wheel.
const double kDrivetrainEfficiency = 0.97;

/// The weather model's wind is at 10 m. At a rider's height (~1.2 m) over
/// farmland with hedges (roughness ~0.1 m) the log wind profile leaves about
/// 55 % of it: ln(1.2/0.1) / ln(10/0.1) = 0.54.
const double kWindAtRider = 0.55;

/// Below this speed (m/s, ~3.6 km/h) the rider counts as standing: no power,
/// no moving time.
const double kPowerMovingMps = 1.0;

/// Air density (kg/m³) at [altitudeMeters] and [temperatureC]: the standard
/// atmosphere's pressure at that height, at the actual temperature. Without
/// values: sea level, 15 °C (1.225).
double airDensity({double? temperatureC, double? altitudeMeters}) {
  final h = (altitudeMeters ?? 0).clamp(-500.0, 9000.0);
  final t = (temperatureC ?? 15).clamp(-60.0, 60.0) + 273.15;
  final p = 101325 * math.pow(1 - 2.25577e-5 * h, 5.25588);
  return p / (287.05 * t);
}

/// Where the power goes (W at the wheel), each part signed: downhill the
/// climb part is negative (gravity helps), with a tailwind faster than the
/// rider the air part is, slowing down the acceleration part is.
class PowerParts {
  const PowerParts({
    required this.climbW,
    required this.rollingW,
    required this.airW,
    required this.accelerationW,
  });

  static const zero =
      PowerParts(climbW: 0, rollingW: 0, airW: 0, accelerationW: 0);

  final double climbW;
  final double rollingW;
  final double airW;
  final double accelerationW;

  double get wheelW => climbW + rollingW + airW + accelerationW;

  /// What the legs put in: the wheel's need plus the drivetrain's losses,
  /// never below 0 — coasting and braking aren't negative power.
  double get pedalW => math.max(0, wheelW) / kDrivetrainEfficiency;

  PowerParts operator +(PowerParts o) => PowerParts(
        climbW: climbW + o.climbW,
        rollingW: rollingW + o.rollingW,
        airW: airW + o.airW,
        accelerationW: accelerationW + o.accelerationW,
      );

  PowerParts scale(double f) => PowerParts(
        climbW: climbW * f,
        rollingW: rollingW * f,
        airW: airW * f,
        accelerationW: accelerationW * f,
      );

  @override
  String toString() => 'PowerParts(climb ${climbW.toStringAsFixed(1)}, '
      'rolling ${rollingW.toStringAsFixed(1)}, air ${airW.toStringAsFixed(1)}, '
      'acceleration ${accelerationW.toStringAsFixed(1)})';
}

/// The forces on a rider of total [massKg] (rider + bike) at [speedMps] up a
/// [gradePercent] slope (rise over run, downhill negative) against
/// [headwindMps] (the wind along the way at the rider's height, + into the
/// face), speeding up at [accelerationMps2], as watts at the wheel.
PowerParts powerParts({
  required double speedMps,
  required double massKg,
  required double cdaM2,
  required double crr,
  double gradePercent = 0,
  double headwindMps = 0,
  double accelerationMps2 = 0,
  double densityKgM3 = 1.225,
}) {
  final v = math.max(0.0, speedMps);
  if (v == 0) return PowerParts.zero;
  final theta = math.atan(gradePercent / 100);
  final air = v + headwindMps; // the air's speed against the rider
  return PowerParts(
    climbW: massKg * kGravity * math.sin(theta) * v,
    rollingW: crr * massKg * kGravity * math.cos(theta) * v,
    airW: 0.5 * densityKgM3 * cdaM2 * air * air.abs() * v,
    accelerationW: massKg * accelerationMps2 * v,
  );
}

/// Where an estimate's gradient came from.
enum GradeSource {
  /// The phone's motion sensors, in a calibrated mount.
  motion,

  /// The followed route's heights.
  route,

  /// The GPS heights.
  gps,
}

/// What the estimate was made from (for the sheet that explains it).
class PowerInputs {
  const PowerInputs({
    required this.speedMps,
    required this.massKg,
    required this.cdaM2,
    required this.crr,
    this.gradePercent,
    this.gradeSource,
    this.forwardMps2,
    this.headwindMps,
    this.densityKgM3 = 1.225,
  });

  final double speedMps;
  final double massKg;
  final double cdaM2;
  final double crr;

  /// Null = not known (counted as flat).
  final double? gradePercent;

  /// Where [gradePercent] came from (null with none).
  final GradeSource? gradeSource;

  /// The motion sensors' "speeding up + g × slope" along the bike (m/s²),
  /// when they give the gradient: then the speeding up is what's left of it
  /// after the slope — at once, where the GPS speed's change lags.
  final double? forwardMps2;

  /// The wind along the way at the rider's height (+ into the face); null =
  /// not known (counted as still air).
  final double? headwindMps;
  final double densityKgM3;
}

/// The estimate at a moment: the parts averaged over the last few seconds
/// (a GPS speed jumps by ~1 km/h a fix, and the acceleration with it).
class PowerEstimate {
  const PowerEstimate(this.parts, this.inputs);

  final PowerParts parts;

  /// The newest inputs.
  final PowerInputs inputs;

  double get watts => parts.pedalW;
}

/// The live estimate: fed with each new speed and what goes with it, it
/// averages the parts over [window] and takes the acceleration from the
/// speed [accelerationOver] ago.
class LivePowerEstimator {
  LivePowerEstimator({
    this.window = const Duration(seconds: 5),
    this.accelerationOver = const Duration(seconds: 3),
  });

  final Duration window;
  final Duration accelerationOver;

  final Queue<({DateTime time, double speedMps})> _speeds = Queue();
  final Queue<({DateTime time, PowerParts parts})> _parts = Queue();
  PowerEstimate? _current;

  /// Null until the first [add].
  PowerEstimate? get current => _current;

  void add(DateTime time, PowerInputs inputs) {
    if (_speeds.isNotEmpty && time.isBefore(_speeds.last.time)) reset();
    final v = inputs.speedMps;
    // The speed a few seconds back: the oldest one kept.
    while (_speeds.length > 1 &&
        time.difference(_speeds.elementAt(1).time) >= accelerationOver) {
      _speeds.removeFirst();
    }
    var acceleration = 0.0;
    final forward = inputs.forwardMps2;
    if (forward != null) {
      final grade = inputs.gradePercent ?? 0;
      acceleration = forward - kGravity * math.sin(math.atan(grade / 100));
    } else if (_speeds.isNotEmpty) {
      final back = _speeds.first;
      final dt = time.difference(back.time).inMilliseconds / 1000;
      // A gap (a tunnel, a stop with no fixes) says nothing about now.
      if (dt >= 0.5 && dt <= accelerationOver.inSeconds * 3) {
        acceleration = (v - back.speedMps) / dt;
      }
    }
    _speeds.addLast((time: time, speedMps: v));

    final parts = v < kPowerMovingMps
        ? PowerParts.zero
        : powerParts(
            speedMps: v,
            massKg: inputs.massKg,
            cdaM2: inputs.cdaM2,
            crr: inputs.crr,
            gradePercent: inputs.gradePercent ?? 0,
            headwindMps: inputs.headwindMps ?? 0,
            accelerationMps2: acceleration,
            densityKgM3: inputs.densityKgM3,
          );
    _parts.addLast((time: time, parts: parts));
    while (time.difference(_parts.first.time) >= window) {
      _parts.removeFirst();
    }
    var sum = PowerParts.zero;
    for (final p in _parts) {
      sum = sum + p.parts;
    }
    _current = PowerEstimate(sum.scale(1 / _parts.length), inputs);
  }

  void reset() {
    _speeds.clear();
    _parts.clear();
    _current = null;
  }
}
