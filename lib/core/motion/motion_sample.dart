import 'dart:math' as math;

/// A vector in the phone's axes: x to the right edge, y to the top, z out of
/// the screen (Android's and iOS's device axes alike).
class Vec3 {
  const Vec3(this.x, this.y, this.z);

  static const zero = Vec3(0, 0, 0);

  final double x, y, z;

  double dot(Vec3 o) => x * o.x + y * o.y + z * o.z;

  Vec3 cross(Vec3 o) =>
      Vec3(y * o.z - z * o.y, z * o.x - x * o.z, x * o.y - y * o.x);

  Vec3 operator +(Vec3 o) => Vec3(x + o.x, y + o.y, z + o.z);
  Vec3 operator -(Vec3 o) => Vec3(x - o.x, y - o.y, z - o.z);
  Vec3 operator *(double f) => Vec3(x * f, y * f, z * f);

  double get length => math.sqrt(dot(this));

  /// This vector at length 1 (zero stays zero).
  Vec3 get unit {
    final l = length;
    return l == 0 ? this : this * (1 / l);
  }

  List<double> toJson() => [x, y, z];

  static Vec3 fromJson(Object? j) {
    final l = j! as List;
    return Vec3(
      (l[0] as num).toDouble(),
      (l[1] as num).toDouble(),
      (l[2] as num).toDouble(),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is Vec3 && other.x == x && other.y == y && other.z == z;

  @override
  int get hashCode => Object.hash(x, y, z);

  @override
  String toString() =>
      'Vec3(${x.toStringAsFixed(3)}, '
      '${y.toStringAsFixed(3)}, ${z.toStringAsFixed(3)})';
}

/// About a second of the phone's motion sensors, averaged on the native side
/// (`cycle/motion`, sampled ~50 times a second).
class MotionSample {
  const MotionSample({required this.time, required this.force, this.rotation});

  final DateTime time;

  /// What the accelerometer measures (m/s², phone axes): gravity's pull
  /// reversed plus the phone's own acceleration — lying still face up it's
  /// (0, 0, +9.81). Along the bike it is "speeding up + g × slope", which is
  /// exactly what the power estimate's climbing and speeding-up parts need.
  final Vec3 force;

  /// How fast the phone turns (rad/s, right-handed about the phone axes);
  /// null without a gyroscope.
  final Vec3? rotation;

  /// From the channel's list `[timeMs, accelCount, ax, ay, az, gyroCount,
  /// gx, gy, gz]`; null for anything else (or no accelerometer samples).
  static MotionSample? fromEvent(Object? event) {
    if (event is! List || event.length < 9) return null;
    num n(int i) => event[i] as num;
    if (n(1) <= 0) return null;
    return MotionSample(
      time: DateTime.fromMillisecondsSinceEpoch(n(0).toInt(), isUtc: true),
      force: Vec3(n(2).toDouble(), n(3).toDouble(), n(4).toDouble()),
      rotation: n(5) > 0
          ? Vec3(n(6).toDouble(), n(7).toDouble(), n(8).toDouble())
          : null,
    );
  }
}
