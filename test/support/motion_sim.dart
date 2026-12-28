import 'dart:math' as math;

import 'package:cycle/core/metrics/power_estimate.dart' show kGravity;
import 'package:cycle/core/motion/motion_sample.dart';

/// A phone on a bike's bars, upright facing the rider and leaning back by
/// [tiltDegrees] (its top away from the rider), turned [yawDegrees] on the
/// bars (+ to the left) and rolled [rollDegrees] — expressed as its axes in
/// the bike's (forward, left, up).
class SimPhone {
  SimPhone({
    double tiltDegrees = 60,
    double yawDegrees = 0,
    double rollDegrees = 0,
  }) {
    final a = tiltDegrees * math.pi / 180;
    const fwd = Vec3(1, 0, 0), left = Vec3(0, 1, 0), up = Vec3(0, 0, 1);
    var x = left * -1.0; // the phone's right edge: the bike's right
    var y = up * math.cos(a) + fwd * math.sin(a);
    var z = fwd * -math.cos(a) + up * math.sin(a);
    // Turned on the bars (about up), then rolled (about the way ahead).
    final yaw = yawDegrees * math.pi / 180;
    final roll = rollDegrees * math.pi / 180;
    Vec3 turn(Vec3 v) => Vec3(
      v.x * math.cos(yaw) - v.y * math.sin(yaw),
      v.x * math.sin(yaw) + v.y * math.cos(yaw),
      v.z,
    );
    Vec3 rolled(Vec3 v) => Vec3(
      v.x,
      v.y * math.cos(roll) - v.z * math.sin(roll),
      v.y * math.sin(roll) + v.z * math.cos(roll),
    );
    x = rolled(turn(x));
    y = rolled(turn(y));
    z = rolled(turn(z));
    _x = x;
    _y = y;
    _z = z;
  }

  late final Vec3 _x, _y, _z;

  /// A vector in the bike's axes as the phone measures it.
  Vec3 measure(Vec3 bike) => Vec3(bike.dot(_x), bike.dot(_y), bike.dot(_z));

  /// The accelerometer standing still on a slope of [gradePercent] (nose up
  /// positive): gravity reversed.
  Vec3 still(double gradePercent) {
    final t = math.atan(gradePercent / 100);
    return measure(Vec3(math.sin(t), 0, math.cos(t)) * kGravity);
  }
}

/// A ride for the motion sensors, a second a step: the bike's true state
/// and what the phone measures.
class SimRide {
  SimRide(
    this.phone, {
    this.sagSine = 0,
    this.gyroDrift = 0,
    this.withGyro = true,
    DateTime? start,
  }) : time = start ?? DateTime.utc(2026, 6, 1, 8);

  final SimPhone phone;

  /// The bike pitched by this much more under the rider than calibrated
  /// (sine): the zero error to find.
  final double sagSine;

  /// The gyro's own error about the bike's left axis (rad/s).
  final double gyroDrift;
  final bool withGyro;

  DateTime time;
  double speed = 0;
  double distance = 0;
  double height = 0;
  double _sine = 0;

  /// One second at [gradePercent], speeding up by [acceleration] (m/s²),
  /// turning at [turnRate] (rad/s, + left).
  MotionSample step({
    double gradePercent = 0,
    double acceleration = 0,
    double turnRate = 0,
  }) {
    final sine = math.sin(math.atan(gradePercent / 100));
    final pitchRate = math.asin(sine) - math.asin(_sine); // over this second
    _sine = sine;
    final v0 = speed;
    speed = math.max(0, speed + acceleration);
    final v = (v0 + speed) / 2;
    distance += v;
    height += v * sine;
    time = time.add(const Duration(seconds: 1));
    // Balanced in the turn: the force stays along the bike's up.
    final lean = math.atan(speed * turnRate / kGravity);
    final cos = math.sqrt(1 - sine * sine);
    final along = speed - v0 + kGravity * (sine + sagSine);
    final upward = kGravity * cos / math.cos(lean);
    final force = phone.measure(Vec3(along, 0, upward));
    // The turning: about the world's up and the level axis to the left
    // (nose up = negative), in the leaning bike's axes, plus the drift.
    final up = Vec3(0, -math.sin(lean), math.cos(lean));
    final level = Vec3(0, math.cos(lean), math.sin(lean));
    final rotation = up * turnRate + level * -pitchRate + level * gyroDrift;
    return MotionSample(
      time: time,
      force: force,
      rotation: withGyro ? phone.measure(rotation) : null,
    );
  }
}

/// A repeatable noise in −1…1.
double noise(int i) {
  final x = math.sin(i * 12.9898 + 78.233) * 43758.5453;
  return 2 * (x - x.floorToDouble()) - 1;
}
