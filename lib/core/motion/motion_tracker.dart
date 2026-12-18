import 'dart:collection';
import 'dart:math' as math;

import '../metrics/power_estimate.dart' show kGravity;
import 'motion_sample.dart';
import 'mount_calibration.dart';
import 'offset_fit.dart';

/// What the motion sensors say now.
class MotionReading {
  const MotionReading({
    required this.gradePercent,
    required this.shownGradePercent,
    required this.forwardMps2,
    required this.offset,
    required this.offsetSigma,
  });

  /// The road's gradient (percent, uphill positive), filtered.
  final double gradePercent;

  /// [gradePercent] in whole percent, changed only once it is 0.6 % away
  /// (no flicker between two values).
  final int shownGradePercent;

  /// The bike's "speeding up + g × slope" (m/s²) over the last second, the
  /// zero error taken off: what climbing and speeding up cost together,
  /// per kg and per m/s.
  final double forwardMps2;

  /// The zero error in use (sine) and how well it's known.
  final double offset;
  final double offsetSigma;
}

/// The live motion-sensor gradient for a bike whose mount is calibrated.
///
/// Fed with the phone's motion each second ([addMotion], with the speed
/// then) and the GPS heights ([addHeight]), it
///  * checks the phone is in its mount (gravity close to the bike's up, not
///    much sideways) — a phone taken out says nothing about the road;
///  * measures the slope from the forward force less the speeding up (the
///    speed's change over the last 4 s), and with a gyroscope follows the
///    bike's pitch in between (a complementary filter that also learns the
///    gyro's drift) — the rotation about the bike's left axis, corrected for
///    the lean in a turn (else turning while leaning reads as pitching);
///  * fits the zero error against the GPS heights over the ride
///    ([OffsetFit]) and uses it together with the bike's learned one
///    ([prior]).
class MotionTracker {
  MotionTracker(this.calibration, {({double offset, double sigma})? prior})
    : prior =
          prior ?? (offset: calibration.offset, sigma: calibration.offsetSigma);

  final MountCalibration calibration;

  /// The zero error known before this ride.
  final ({double offset, double sigma}) prior;

  /// The filter's pull towards the measured slope (per s) with a gyroscope:
  /// the measurement over ~4 s, the gyro in between.
  static const double gyroGain = 0.25;

  /// …and the gyro drift's (per s²): critically damped with [gyroGain].
  static const double driftGain = gyroGain * gyroGain / 4;

  /// Without a gyroscope: a plain low-pass over ~3 s.
  static const double plainGain = 1 / 3;

  /// The slope is measured over this many seconds (speed's change vs. the
  /// forward force's mean).
  static const int measureOver = 4;

  final OffsetFit _fit = OffsetFit();
  final Queue<({DateTime time, double forward, double speed})> _recent =
      Queue();
  final List<double> _sinceTake = [];

  DateTime? _lastTime;
  double? _sine; // the filter's slope (sine of the angle)
  double _drift = 0; // the gyro's drift about the pitch axis (rad/s)
  int? _shown;
  bool _mounted = true;
  int _offCount = 0, _onCount = 0;

  // The motion sensors' own height along the run.
  double _distance = 0; // m
  double _work = 0; // ∫ forward force · v dt (m²/s²)
  double? _runStartSpeed;
  double _lastSpeed = 0;
  double _lastForward = 0;

  /// Whether the phone looks mounted (as calibrated).
  bool get mounted => _mounted;

  /// The ride's own measurement of the zero error so far (null: too little
  /// distance yet).
  ({double offset, double sigma})? get rideFit => _fit.result;

  /// The zero error in use: [prior] with the ride's fit.
  ({double offset, double sigma}) get offset {
    final fit = _fit.result;
    return fit == null ? prior : combineOffsets(prior, fit);
  }

  MotionReading? get reading {
    final sine = _sine;
    if (sine == null || !_mounted) return null;
    final o = offset;
    final grade = math.tan(math.asin(sine.clamp(-0.5, 0.5))) * 100;
    return MotionReading(
      gradePercent: grade,
      shownGradePercent: _shown ?? grade.round(),
      forwardMps2: _lastForward - kGravity * o.offset,
      offset: o.offset,
      offsetSigma: o.sigma,
    );
  }

  /// One second of motion at [speedMps] (the shown speed then).
  void addMotion(MotionSample s, {required double speedMps}) {
    final last = _lastTime;
    final dt = last == null
        ? 0.0
        : s.time.difference(last).inMilliseconds / 1000;
    if (last != null && dt <= 0) return; // the same second again
    _lastTime = s.time;
    if (last == null || dt > 3) {
      // The first, or after a gap (paused, backgrounded): start again.
      _recent.clear();
      _sine = null;
      _startRun(speedMps);
    }

    final f = s.force;
    final length = f.length;
    final upward = length == 0 ? 0.0 : f.dot(calibration.up) / length;
    // Out of the mount: gravity far from the bike's up for a few seconds;
    // back in: close to it for a few more.
    if (upward < _offMount) {
      _onCount = 0;
      if (_mounted && ++_offCount >= 3) _unmount();
    } else {
      _offCount = 0;
      if (!_mounted && upward > _onMount && ++_onCount >= 5) {
        _mounted = true;
        _startRun(speedMps);
      }
    }
    // A knock, a kerb, a hand: this second says nothing.
    final usable =
        length > 0.6 * kGravity &&
        length < 1.4 * kGravity &&
        f.dot(calibration.left).abs() < 0.3 * kGravity;
    if (!_mounted || !usable) return;

    final forward = calibration.forwardOf(f, offset: 0);
    final step = _recent.isEmpty ? 0.0 : dt;
    _lastForward = forward;
    _sinceTake.add(forward);
    if (_sinceTake.length > 5) _sinceTake.removeAt(0);
    _work += forward * speedMps * step;
    _distance += speedMps * step;
    _lastSpeed = speedMps;

    _recent.addLast((time: s.time, forward: forward, speed: speedMps));
    while (_recent.length > measureOver + 1) {
      _recent.removeFirst();
    }
    // The slope measured: the forward force's mean over the last seconds,
    // less the speed's change over the same time, less the zero error.
    double? measured;
    final first = _recent.first;
    final span = s.time.difference(first.time).inMilliseconds / 1000;
    if (_recent.length >= 2 && span > 0) {
      var sum = 0.0;
      for (final r in _recent.skip(1)) {
        sum += r.forward;
      }
      final mean = sum / (_recent.length - 1);
      final speedingUp = (speedMps - first.speed) / span;
      measured = ((mean - speedingUp) / kGravity - offset.offset).clamp(
        -0.5,
        0.5,
      );
    }
    final sine = _sine;
    if (sine == null) {
      if (measured == null) return;
      _sine = measured;
    } else {
      final rotation = s.rotation;
      var next = sine;
      if (rotation != null) {
        next += (_pitchRate(rotation, speedMps, sine) - _drift) * step;
        if (measured != null) {
          final error = measured - next;
          next += gyroGain * error * step;
          _drift = (_drift - driftGain * error * step).clamp(-0.02, 0.02);
        }
      } else if (measured != null) {
        next += plainGain * (measured - next) * step;
      }
      _sine = next.clamp(-0.5, 0.5);
    }
    final grade = math.tan(math.asin(_sine!)) * 100;
    final shown = _shown;
    if (shown == null || (grade - shown).abs() >= 0.6) _shown = grade.round();
  }

  static final double _offMount = math.cos(35 * math.pi / 180);
  static final double _onMount = math.cos(20 * math.pi / 180);

  /// How fast the bike pitches nose up (rad/s): the turn about the
  /// horizontal axis square to the way ahead. In a turn the bike leans
  /// (balanced: tan(lean) = speed × turn rate / g), and its left axis tips
  /// with it, so part of the turning shows on it — that part is taken off.
  double _pitchRate(Vec3 rotation, double speedMps, double sine) {
    final aboutLeft = rotation.dot(calibration.left);
    final aboutUp = rotation.dot(calibration.up);
    // The lean and the turn rate (about the world's up) together: each
    // gives the other; a few rounds settle it.
    var lean = 0.0;
    for (var i = 0; i < 3; i++) {
      final turn = aboutUp * math.cos(lean) - aboutLeft * math.sin(lean);
      lean = math.atan(speedMps * turn / kGravity);
    }
    // World up in the bike's axes: tilted towards the bike's right when it
    // leans left (turning left).
    final upLeft = -math.sin(lean), upUp = math.cos(lean);
    final cos = math.sqrt(math.max(0.25, 1 - sine * sine));
    return -(aboutLeft * upUp - aboutUp * upLeft) / cos;
  }

  /// A GPS height ([meters]) at an accurate fix: a point for the zero's fit.
  void addHeight(double meters) {
    if (!_mounted || _lastTime == null || _lastSpeed < 2) return;
    final start = _runStartSpeed ?? _lastSpeed;
    final own =
        _work / kGravity -
        (_lastSpeed * _lastSpeed - start * start) / (2 * kGravity);
    _fit.add(_distance, own - meters);
  }

  /// A ride starts: its own fit of the zero.
  void startRide() {
    _fit.reset();
    _startRun(_lastSpeed);
  }

  /// The mean forward force (m/s², no zero taken off) of the seconds since
  /// the last call (at most 5), for a recorded point; null if none counted.
  double? takeForward() {
    if (_sinceTake.isEmpty) return null;
    var sum = 0.0;
    for (final v in _sinceTake) {
      sum += v;
    }
    final mean = sum / _sinceTake.length;
    _sinceTake.clear();
    return mean;
  }

  void _unmount() {
    _mounted = false;
    _sine = null;
    _shown = null;
    _recent.clear();
    _sinceTake.clear();
  }

  void _startRun(double speedMps) {
    _fit.newRun();
    _distance = 0;
    _work = 0;
    _runStartSpeed = speedMps;
  }
}
