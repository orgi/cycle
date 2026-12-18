import 'dart:math' as math;

import 'package:cycle/core/metrics/power_estimate.dart' show kGravity;
import 'package:cycle/core/motion/motion_sample.dart';
import 'package:cycle/core/motion/mount_calibration.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/motion_sim.dart';

void main() {
  final at = DateTime.utc(2026, 12, 18, 9);

  void expectVec(Vec3 got, Vec3 want, {double within = 1e-6}) {
    expect((got - want).length, lessThan(within), reason: '$got vs $want');
  }

  group('MountCalibration.fromReadings', () {
    test('finds the bike\'s axes and the floor\'s slope from a reading and '
        'one with the bike turned round', () {
      final phone = SimPhone(tiltDegrees: 60);
      final c = MountCalibration.fromReadings(
        phone.still(3), // front wheel uphill
        phone.still(-3), // turned round: now downhill
        at: at,
      );
      expectVec(c.up, phone.measure(const Vec3(0, 0, 1)));
      expectVec(c.forward, phone.measure(const Vec3(1, 0, 0)));
      expectVec(c.left, phone.measure(const Vec3(0, 1, 0)));
      expect(c.floorSlopePercent, closeTo(3, 1e-6));
      expect(c.tiltDegrees, closeTo(60, 1e-6));
      expect(c.offset, 0);
      // Standing on the slope again, it reads the slope.
      expect(
        c.forwardOf(phone.still(5)) / kGravity,
        closeTo(math.sin(math.atan(0.05)), 1e-9),
      );
    });

    test('the floor\'s slope doesn\'t matter: same axes on a flat one', () {
      final phone = SimPhone(tiltDegrees: 35);
      final flat = MountCalibration.fromReadings(
        phone.still(0),
        phone.still(0),
        at: at,
      );
      final steep = MountCalibration.fromReadings(
        phone.still(8),
        phone.still(-8),
        at: at,
      );
      expectVec(flat.forward, steep.forward);
      expect(flat.floorSlopePercent, closeTo(0, 1e-9));
      expect(steep.floorSlopePercent, closeTo(8, 1e-6));
    });

    test('a bike held a little to one side, or bars a little turned, leaves '
        'the forward reading right', () {
      final truth = SimPhone(tiltDegrees: 50);
      final c = MountCalibration.fromReadings(
        SimPhone(tiltDegrees: 50, rollDegrees: 4).still(2),
        SimPhone(tiltDegrees: 50, rollDegrees: 4).still(-2),
        at: at,
      );
      // Second order in the roll: well under a tenth of a percent.
      expect(
        c.forwardOf(truth.still(6)) / kGravity,
        closeTo(math.sin(math.atan(0.06)), 0.001),
      );
      final turned = MountCalibration.fromReadings(
        SimPhone(tiltDegrees: 50, yawDegrees: 5).still(2),
        SimPhone(tiltDegrees: 50, yawDegrees: 5).still(-2),
        at: at,
      );
      expect(
        turned.forwardOf(truth.still(6)) / kGravity,
        closeTo(math.sin(math.atan(0.06)), 0.001),
      );
    });

    test('refuses a phone on its side, a moving phone and two readings that '
        'can\'t be the same mount', () {
      final side = SimPhone(tiltDegrees: 60, rollDegrees: 80);
      expect(
        () =>
            MountCalibration.fromReadings(side.still(0), side.still(0), at: at),
        throwsA(
          isA<MountCalibrationError>().having(
            (e) => e.message,
            'message',
            contains('side'),
          ),
        ),
      );
      final phone = SimPhone();
      expect(
        () => MountCalibration.fromReadings(
          phone.still(0) * 1.3,
          phone.still(0),
          at: at,
        ),
        throwsA(
          isA<MountCalibrationError>().having(
            (e) => e.message,
            'message',
            contains('still'),
          ),
        ),
      );
      // The phone moved in the mount between them: far apart.
      expect(
        () => MountCalibration.fromReadings(
          SimPhone(tiltDegrees: 20).still(0),
          SimPhone(tiltDegrees: 70).still(0),
          at: at,
        ),
        throwsA(isA<MountCalibrationError>()),
      );
    });

    test('round-trips through JSON', () {
      final phone = SimPhone(tiltDegrees: 42);
      final c = MountCalibration.fromReadings(
        phone.still(1.5),
        phone.still(-1.5),
        at: at,
      ).withOffset(0.004, 0.003);
      final back = MountCalibration.fromJson(c.toJson());
      expectVec(back.up, c.up, within: 1e-12);
      expectVec(back.forward, c.forward, within: 1e-12);
      expectVec(back.left, c.left, within: 1e-12);
      expect(back.at, at);
      expect(back.floorSlopePercent, c.floorSlopePercent);
      expect(back.offset, 0.004);
      expect(back.offsetSigma, 0.003);
    });
  });

  group('StillReading', () {
    MotionSample sample(Vec3 f, {double turning = 0}) =>
        MotionSample(time: at, force: f, rotation: Vec3(turning, 0, 0));

    test('three still seconds in a row are the reading', () {
      final phone = SimPhone();
      final r = StillReading();
      expect(r.add(sample(phone.still(0))), isNull);
      expect(r.add(sample(phone.still(0))), isNull);
      expect(r.progress, 2);
      final got = r.add(sample(phone.still(0)));
      expect(got, isNotNull);
      expect((got! - phone.still(0)).length, lessThan(1e-9));
    });

    test('a jolt or turning starts the count again', () {
      final phone = SimPhone();
      final r = StillReading();
      r.add(sample(phone.still(0)));
      r.add(sample(phone.still(0)));
      expect(r.add(sample(phone.still(0) * 1.2)), isNull);
      expect(r.progress, 0);
      r.add(sample(phone.still(0)));
      expect(r.add(sample(phone.still(0), turning: 0.2)), isNull);
      expect(r.progress, 0);
      // Moved to another angle between two seconds: not still either.
      r.add(sample(phone.still(0)));
      expect(r.add(sample(SimPhone(tiltDegrees: 70).still(0))), isNull);
      expect(r.progress, 1);
    });
  });

  test('combineOffsets weighs each by how well it is known, never surer '
      'than the floor', () {
    final c = combineOffsets(
      (offset: 0, sigma: 0.012),
      (offset: 0.01, sigma: 0.004),
    );
    expect(c.offset, closeTo(0.009, 1e-9));
    expect(
      c.sigma,
      closeTo(1 / math.sqrt(1 / 0.012 / 0.012 + 1 / 0.004 / 0.004), 1e-9),
    );
    final sure = combineOffsets(
      (offset: 0.003, sigma: 0.001),
      (offset: 0.003, sigma: 0.001),
    );
    expect(sure.sigma, kMountOffsetMinSigma);
  });
}
