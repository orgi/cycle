import 'dart:math' as math;

import '../metrics/power_estimate.dart' show kGravity;
import 'motion_sample.dart';

/// How the phone sits on a bike's mount: the bike's up, forward and left in
/// the phone's axes, found from two still readings with the bike turned
/// round between them ([MountCalibration.fromReadings]), plus the zero
/// error learned against the heights on rides ([offset]).
///
/// Per bike and per phone (each phone's sensor sits a little differently),
/// so it isn't synced.
class MountCalibration {
  const MountCalibration({
    required this.up,
    required this.forward,
    required this.left,
    required this.at,
    this.floorSlopePercent = 0,
    this.offset = 0,
    this.offsetSigma = kMountOffsetSigma,
  });

  /// The bike's axes in the phone's (unit vectors, right-handed: forward =
  /// left × up).
  final Vec3 up, forward, left;

  /// When it was calibrated.
  final DateTime at;

  /// The slope of the floor it was calibrated on (half the readings'
  /// difference), for the rider to check.
  final double floorSlopePercent;

  /// The zero's remaining error as the sine of an angle (≈ a gradient /
  /// 100): what the forward reading shows on flat road beyond the
  /// calibration — the tyres and a suspension fork squashing under the
  /// rider, the phone a little off in its mount. Learned against the heights
  /// on every ride ([combineOffsets]); 0 right after calibrating.
  final double offset;

  /// How well [offset] is known (the same unit).
  final double offsetSigma;

  /// How far the phone leans back from upright, in degrees (0 = upright
  /// facing the rider, 90 = lying flat): for the settings row.
  double get tiltDegrees => math.asin(up.z.clamp(-1.0, 1.0)) * 180 / math.pi;

  /// The forward reading (m/s²) with the zero error taken off: the bike's
  /// "speeding up + g × slope".
  double forwardOf(Vec3 force, {double? offset}) =>
      force.dot(forward) - kGravity * (offset ?? this.offset);

  MountCalibration withOffset(double offset, double sigma) => MountCalibration(
    up: up,
    forward: forward,
    left: left,
    at: at,
    floorSlopePercent: floorSlopePercent,
    offset: offset,
    offsetSigma: sigma,
  );

  Map<String, Object?> toJson() => {
    'up': up.toJson(),
    'forward': forward.toJson(),
    'left': left.toJson(),
    'at': at.toUtc().millisecondsSinceEpoch,
    'floor': floorSlopePercent,
    'offset': offset,
    'offset_sigma': offsetSigma,
  };

  static MountCalibration fromJson(Map<String, Object?> j) => MountCalibration(
    up: Vec3.fromJson(j['up']),
    forward: Vec3.fromJson(j['forward']),
    left: Vec3.fromJson(j['left']),
    at: DateTime.fromMillisecondsSinceEpoch(
      (j['at'] as num).toInt(),
      isUtc: true,
    ),
    floorSlopePercent: (j['floor'] as num?)?.toDouble() ?? 0,
    offset: (j['offset'] as num?)?.toDouble() ?? 0,
    offsetSigma: (j['offset_sigma'] as num?)?.toDouble() ?? kMountOffsetSigma,
  );

  /// The calibration from two still readings of the accelerometer ([first],
  /// then [turned] with the bike turned round so each wheel stands where the
  /// other did). Turning swaps the sign of the floor's slope but not the
  /// phone's tilt on the mount, so their mean is the bike's up and half their
  /// difference the floor's slope — no flat floor needed. Forward is taken
  /// square to up in the plane of the phone's long axis (the phone upright
  /// on the bars, its top away from the rider, as the app is portrait only).
  ///
  /// Throws a [MountCalibrationError] for readings that can't be one.
  static MountCalibration fromReadings(
    Vec3 first,
    Vec3 turned, {
    required DateTime at,
  }) {
    for (final r in [first, turned]) {
      if ((r.length - kGravity).abs() > 0.15 * kGravity) {
        throw const MountCalibrationError(
          'The phone wasn\'t still: hold the bike steady while it measures.',
        );
      }
    }
    final sum = first + turned;
    if (sum.length < kGravity) {
      throw const MountCalibrationError(
        'The two readings point too far apart: was the phone moved in its '
        'mount?',
      );
    }
    final up = sum.unit;
    const right = Vec3(1, 0, 0);
    final across = up.dot(right);
    if (across.abs() > 0.7) {
      throw const MountCalibrationError(
        'The phone lies on its side: mount it upright (portrait).',
      );
    }
    // The bike's left: the phone's left edge, square to up.
    final left = (up * across - right).unit;
    final forward = left.cross(up);
    final sine = (first.dot(forward) / first.length).clamp(-1.0, 1.0);
    final slope = math.tan(math.asin(sine)) * 100;
    if (slope.abs() > 20) {
      throw const MountCalibrationError(
        'The two readings are too far apart: was the phone moved in its '
        'mount between them?',
      );
    }
    return MountCalibration(
      up: up,
      forward: forward,
      left: left,
      at: at,
      floorSlopePercent: slope,
    );
  }
}

/// How well a fresh calibration's zero is known (sine): the readings
/// themselves are good to a tenth of a degree, but the rider squashes the
/// tyres (and a suspension fork) — up to about a degree.
const double kMountOffsetSigma = 0.012;

/// The learned zero is never held surer than this, so it keeps adapting
/// (tyre pressure, a mount knocked a little).
const double kMountOffsetMinSigma = 0.002;

class MountCalibrationError implements Exception {
  const MountCalibrationError(this.message);
  final String message;

  @override
  String toString() => message;
}

/// [prior] combined with a new measurement of the zero ([measured]), each
/// weighted by how well it's known.
({double offset, double sigma}) combineOffsets(
  ({double offset, double sigma}) prior,
  ({double offset, double sigma}) measured,
) {
  final wp = 1 / (prior.sigma * prior.sigma);
  final wm = 1 / (measured.sigma * measured.sigma);
  return (
    offset: (prior.offset * wp + measured.offset * wm) / (wp + wm),
    sigma: math.max(kMountOffsetMinSigma, 1 / math.sqrt(wp + wm)),
  );
}

/// Waits for the phone to be still and averages it: [add] each sample until
/// it returns the reading (the mean of [needed] still seconds in a row).
class StillReading {
  StillReading({this.needed = 3});

  final int needed;
  final List<Vec3> _still = [];

  /// Seconds of stillness so far (for a progress hint).
  int get progress => _still.length;

  /// The reading once [needed] still samples came in a row, else null.
  Vec3? add(MotionSample s) {
    final f = s.force;
    final rotation = s.rotation?.length ?? 0;
    if ((f.length - kGravity).abs() > 0.08 * kGravity || rotation > 0.06) {
      _still.clear();
      return null;
    }
    // Still again, but at another angle: the count starts with this one.
    if (_still.isNotEmpty && (f - _still.last).length > 0.25) _still.clear();
    _still.add(f);
    if (_still.length < needed) return null;
    var sum = Vec3.zero;
    for (final v in _still) {
      sum = sum + v;
    }
    return sum * (1 / _still.length);
  }

  void reset() => _still.clear();
}
