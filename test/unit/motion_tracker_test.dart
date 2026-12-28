import 'dart:math' as math;

import 'package:cycle/core/metrics/power_estimate.dart' show kGravity;
import 'package:cycle/core/motion/motion_sample.dart';
import 'package:cycle/core/motion/motion_tracker.dart';
import 'package:cycle/core/motion/mount_calibration.dart';
import 'package:cycle/core/motion/offset_fit.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/motion_sim.dart';

void main() {
  final phone = SimPhone(tiltDegrees: 55);
  final calibration = MountCalibration.fromReadings(
    phone.still(2),
    phone.still(-2),
    at: DateTime.utc(2026, 12, 18),
  );

  /// Rides [seconds] through [ride], feeding [tracker] the motion each
  /// second with the speed shown then ([lag] seconds old, like a GPS's) and,
  /// every second, the GPS height ([heightNoise] metres of noise).
  void ride(
    MotionTracker tracker,
    SimRide ride,
    int seconds, {
    double gradePercent = 0,
    double acceleration = 0,
    double turnRate = 0,
    int lag = 0,
    double heightNoise = 0,
    bool heights = true,
    void Function(int second)? each,
  }) {
    final speeds = <double>[];
    for (var i = 0; i < seconds; i++) {
      speeds.add(ride.speed);
      final sample = ride.step(
        gradePercent: gradePercent,
        acceleration: acceleration,
        turnRate: turnRate,
      );
      final shown = lag == 0
          ? ride.speed
          : speeds[math.max(0, speeds.length - lag)];
      tracker.addMotion(sample, speedMps: shown);
      if (heights) {
        tracker.addHeight(
          ride.height + heightNoise * noise(ride.distance.round()),
        );
      }
      each?.call(i);
    }
  }

  SimRide atSpeed(SimRide r, double speed) {
    r.speed = speed;
    return r;
  }

  test('reads a hill\'s gradient, and 0 on the flat', () {
    final t = MotionTracker(calibration);
    final r = atSpeed(SimRide(phone), 7);
    ride(t, r, 30);
    expect(t.reading!.gradePercent, closeTo(0, 0.05));
    expect(t.reading!.shownGradePercent, 0);
    ride(t, r, 30, gradePercent: 6);
    expect(t.reading!.gradePercent, closeTo(6, 0.05));
    expect(t.reading!.shownGradePercent, 6);
    // Forward force = g × the slope's sine when riding steadily.
    expect(
      t.reading!.forwardMps2,
      closeTo(kGravity * math.sin(math.atan(0.06)), 0.01),
    );
    ride(t, r, 30, gradePercent: -4);
    expect(t.reading!.shownGradePercent, -4);
  });

  test('without a gyroscope too', () {
    final t = MotionTracker(calibration);
    final r = atSpeed(SimRide(phone, withGyro: false), 7);
    ride(t, r, 30, gradePercent: 8);
    expect(t.reading!.gradePercent, closeTo(8, 0.1));
  });

  test('speeding up and braking aren\'t a slope, even with the GPS speed a '
      'second late', () {
    final t = MotionTracker(calibration);
    final r = atSpeed(SimRide(phone), 8);
    ride(t, r, 20, gradePercent: 3, lag: 1);
    var worst = 0.0;
    void watch(int _) =>
        worst = math.max(worst, (t.reading!.gradePercent - 3).abs());
    ride(t, r, 4, gradePercent: 3, acceleration: -2, lag: 1, each: watch);
    ride(t, r, 6, gradePercent: 3, lag: 1, each: watch);
    ride(t, r, 5, gradePercent: 3, acceleration: 1.2, lag: 1, each: watch);
    ride(t, r, 20, gradePercent: 3, lag: 1, each: watch);
    // A 2 m/s² stop reads 20 % if taken for a slope; a moment of a few
    // percent is all that shows.
    expect(worst, lessThan(4));
    expect(t.reading!.gradePercent, closeTo(3, 0.2));
    // The force still has the braking in it, for the power.
    final braking = MotionTracker(calibration);
    final b = atSpeed(SimRide(phone), 8);
    ride(braking, b, 10, gradePercent: 3);
    ride(braking, b, 2, gradePercent: 3, acceleration: -2);
    expect(
      braking.reading!.forwardMps2,
      closeTo(-2 + kGravity * math.sin(math.atan(0.03)), 0.01),
    );
  });

  test('a leaning turn isn\'t a pitch', () {
    final t = MotionTracker(calibration);
    final r = atSpeed(SimRide(phone), 8);
    ride(t, r, 20, gradePercent: 2);
    var worst = 0.0;
    // Round a bend at 0.4 rad/s (a 20 m radius, leaning 18°), 8 s.
    ride(
      t,
      r,
      8,
      gradePercent: 2,
      turnRate: 0.4,
      each: (_) => worst = math.max(worst, (t.reading!.gradePercent - 2).abs()),
    );
    expect(worst, lessThan(0.3));
  });

  test('learns the gyro\'s drift', () {
    final t = MotionTracker(calibration);
    final r = atSpeed(SimRide(phone, gyroDrift: 0.01), 7);
    ride(t, r, 120, gradePercent: 4);
    expect(t.reading!.gradePercent, closeTo(4, 0.1));
  });

  test('the zero error (the rider squashing the tyres) is found against '
      'the GPS heights', () {
    // The bike sits 0.8 % nose-up under the rider: unknown at first.
    final t = MotionTracker(calibration);
    final r = atSpeed(SimRide(phone, sagSine: 0.008), 7);
    ride(t, r, 15, heights: false);
    expect(t.reading!.gradePercent, closeTo(0.8, 0.05));
    // Rolling hills with 3 m of noise on the heights, 4 km.
    for (var i = 0; i < 10; i++) {
      ride(t, r, 30, gradePercent: 3, heightNoise: 3);
      ride(t, r, 30, gradePercent: -2, heightNoise: 3);
    }
    final fit = t.rideFit!;
    expect(fit.offset, closeTo(0.008, 0.002));
    expect(fit.sigma, lessThan(0.003));
    expect(t.offset.offset, closeTo(0.008, 0.002));
    ride(t, r, 30, gradePercent: 5);
    expect(t.reading!.gradePercent, closeTo(5, 0.25));
  });

  test('a known zero (the bike\'s learned one) is used from the start', () {
    final t = MotionTracker(calibration.withOffset(0.008, 0.002));
    final r = atSpeed(SimRide(phone, sagSine: 0.008), 7);
    ride(t, r, 20, gradePercent: 4, heights: false);
    expect(t.reading!.gradePercent, closeTo(4, 0.05));
    expect(t.rideFit, isNull);
  });

  test('a phone out of its mount says nothing, and starts again when back', () {
    final t = MotionTracker(calibration);
    final r = atSpeed(SimRide(phone), 7);
    ride(t, r, 10, gradePercent: 3);
    expect(t.mounted, isTrue);
    // In the hand: the screen up, sideways.
    final hand = SimPhone(tiltDegrees: 10, rollDegrees: 60);
    final h = atSpeed(SimRide(hand, start: r.time), 7);
    ride(t, h, 2);
    expect(t.reading, isNotNull); // a moment isn't enough
    ride(t, h, 2);
    expect(t.mounted, isFalse);
    expect(t.reading, isNull);
    expect(t.takeForward(), isNull);
    r.time = h.time;
    ride(t, r, 4, gradePercent: 3);
    expect(t.mounted, isFalse); // a few seconds back in first
    ride(t, r, 6, gradePercent: 3);
    expect(t.mounted, isTrue);
    expect(t.reading!.gradePercent, closeTo(3, 0.3));
  });

  test('a knock (a kerb) is left out', () {
    final t = MotionTracker(calibration);
    final r = atSpeed(SimRide(phone), 7);
    ride(t, r, 10, gradePercent: 2);
    final s = r.step(gradePercent: 2);
    t.addMotion(
      MotionSample(time: s.time, force: s.force * 1.8, rotation: s.rotation),
      speedMps: 7,
    );
    expect(t.reading!.gradePercent, closeTo(2, 0.05));
    expect(t.mounted, isTrue);
  });

  test('takeForward: the mean forward force since the last point', () {
    final t = MotionTracker(calibration);
    final r = atSpeed(SimRide(phone), 7);
    ride(t, r, 3, gradePercent: 5);
    expect(
      t.takeForward(),
      closeTo(kGravity * math.sin(math.atan(0.05)), 1e-6),
    );
    expect(t.takeForward(), isNull);
    ride(t, r, 2, gradePercent: 5, acceleration: 0.5);
    expect(
      t.takeForward(),
      closeTo(0.5 + kGravity * math.sin(math.atan(0.05)), 1e-6),
    );
  });

  test('a gap in the seconds starts the measuring again', () {
    final t = MotionTracker(calibration);
    final r = atSpeed(SimRide(phone), 7);
    ride(t, r, 10, gradePercent: 2);
    r.time = r.time.add(const Duration(minutes: 5));
    ride(t, r, 1, gradePercent: 6);
    expect(t.reading, isNull); // no stale filter
    ride(t, r, 1, gradePercent: 6);
    expect(t.reading!.gradePercent, closeTo(6, 0.05));
  });

  group('OffsetFit', () {
    test('one slope over several runs, each with its own start', () {
      final fit = OffsetFit();
      for (var run = 0; run < 3; run++) {
        fit.newRun();
        for (var s = 0.0; s <= 1000; s += 10) {
          fit.add(500.0 * run + s, 0.01 * s + 100.0 * run);
        }
      }
      expect(fit.result!.offset, closeTo(0.01, 1e-9));
      expect(
        fit.result!.sigma,
        closeTo(kFitHeightSigmaMeters / math.sqrt(3 * 1000 * 1000), 1e-9),
      );
    });

    test('too short says nothing', () {
      final fit = OffsetFit();
      for (var s = 0.0; s <= 150; s += 5) {
        fit.add(s, 0.02 * s);
      }
      expect(fit.result, isNull);
    });
  });
}
