import 'dart:math' as math;

import 'package:cycle/core/db/database.dart';
import 'package:cycle/core/metrics/power_estimate.dart';
import 'package:cycle/core/models/geo_sample.dart';
import 'package:cycle/core/motion/motion_service.dart';
import 'package:cycle/core/motion/mount_calibration.dart';
import 'package:cycle/core/services/recording_foreground_service.dart';
import 'package:cycle/core/services/settings/app_settings.dart';
import 'package:cycle/features/dashboard/application/app_foreground_providers.dart';
import 'package:cycle/features/dashboard/application/ride_providers.dart';
import 'package:cycle/features/motion/application/motion_providers.dart';
import 'package:cycle/features/power/application/power_providers.dart';
import 'package:cycle/features/sensors/application/sensor_providers.dart';
import 'package:cycle/features/settings/application/bike_profile_providers.dart';
import 'package:cycle/features/settings/application/settings_providers.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fakes.dart';
import '../support/motion_sim.dart';

class _Foreground extends AppForeground {
  @override
  bool build() => true;
}

void main() {
  final phone = SimPhone(tiltDegrees: 55);
  final calibratedAt = DateTime.utc(2026, 12, 1);
  final calibration = MountCalibration.fromReadings(
    phone.still(2),
    phone.still(-2),
    at: calibratedAt,
  );

  late ProviderContainer c;
  late FakeMotionService motion;
  late FakeLocationService location;
  late FakeSensorService sensors;
  late MemoryMountCalibrationStore store;
  late AppDatabase db;

  Future<void> make({Map<String, MountCalibration>? calibrations}) async {
    motion = FakeMotionService();
    location = FakeLocationService();
    sensors = FakeSensorService();
    store = MemoryMountCalibrationStore(calibrations);
    db = AppDatabase(NativeDatabase.memory());
    c = ProviderContainer(
      overrides: [
        motionServiceProvider.overrideWithValue(motion),
        mountCalibrationStoreProvider.overrideWithValue(store),
        appForegroundProvider.overrideWith(_Foreground.new),
        locationServiceProvider.overrideWithValue(location),
        sensorServiceProvider.overrideWithValue(sensors),
        appDatabaseProvider.overrideWithValue(db),
        screenWakeServiceProvider.overrideWithValue(
          RecordingScreenWakeService(),
        ),
        locationPowerControlProvider.overrideWithValue(
          RecordingLocationPowerControl(),
        ),
        settingsStoreProvider.overrideWithValue(
          FakeSettingsStore(const AppSettings(continueRideWithinMinutes: 0)),
        ),
        bikeProfilesStoreProvider.overrideWithValue(
          FakeBikeProfilesStore(oneBike()),
        ),
        recordingForegroundServiceProvider.overrideWithValue(
          const NoopRecordingForegroundService(),
        ),
      ],
    );
    addTearDown(() async {
      c.dispose();
      await motion.dispose();
      await location.dispose();
      await sensors.dispose();
      await db.close();
    });
    c.listen(motionTrackingProvider, (_, _) {});
    c.listen(rideControllerProvider, (_, _) {});
    c.read(bikeProfilesProvider);
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }

  /// [seconds] seconds at [speed] up [gradePercent]: a fix (with [height]
  /// growing along the slope) and the motion of each.
  Future<void> ride(
    SimRide r,
    int seconds, {
    double gradePercent = 0,
    double speed = 7,
    bool heights = true,
  }) async {
    r.speed = speed;
    for (var i = 0; i < seconds; i++) {
      final sample = r.step(gradePercent: gradePercent);
      location.emit(
        GeoSample(
          latitude: 47,
          longitude: 11 + r.distance / 76000,
          time: r.time,
          speedMps: speed,
          altitudeMeters: heights ? 500 + r.height : null,
          accuracyMeters: 4,
        ),
      );
      await Future<void>.delayed(Duration.zero);
      motion.emit(sample);
      await Future<void>.delayed(Duration.zero);
    }
  }

  test('no bike set up: the sensors aren\'t asked', () async {
    await make();
    expect(motion.listening, isFalse);
    expect(c.read(motionTrackingProvider), isNull);
  });

  test('a calibrated bike: the sensors run in the foreground and give the '
      'gradient; in the background they stop', () async {
    await make(calibrations: {'bike': calibration});
    expect(motion.listening, isTrue);
    await ride(SimRide(phone), 20, gradePercent: 5);
    final r = c.read(motionTrackingProvider)!;
    expect(r.gradePercent, closeTo(5, 0.1));
    expect(r.shownGradePercent, 5);

    c.read(appForegroundProvider.notifier).set(false);
    await Future<void>.delayed(Duration.zero);
    expect(motion.listening, isFalse);
    expect(c.read(motionTrackingProvider), isNull);
    c.read(appForegroundProvider.notifier).set(true);
    await Future<void>.delayed(Duration.zero);
    expect(motion.listening, isTrue);

    // Removed: off again.
    await c.read(mountCalibrationsProvider.notifier).remove('bike');
    await Future<void>.delayed(Duration.zero);
    expect(motion.listening, isFalse);
    expect(store.calibrations, isEmpty);
  });

  test(
    'the POWER estimate takes the motion\'s gradient and its speeding up',
    () async {
      await make(calibrations: {'bike': calibration});
      c.listen(livePowerProvider, (_, _) {});
      final sim = SimRide(phone);
      await ride(sim, 20, gradePercent: 6, heights: false);
      final e = c.read(livePowerProvider)!;
      expect(e.inputs.gradeSource, GradeSource.motion);
      expect(e.inputs.gradePercent, closeTo(6, 0.1));
      expect(
        e.inputs.forwardMps2,
        closeTo(kGravity * math.sin(math.atan(0.06)), 0.01),
      );
      expect(e.parts.accelerationW.abs(), lessThan(5));
    },
  );

  test('a recorded ride saves each point\'s forward force; afterwards the '
      'bike keeps what its heights said about the zero', () async {
    await make(calibrations: {'bike': calibration});
    // The rider squashes the tyres: 1 % nose-up, unknown to the calibration.
    final sim = SimRide(phone, sagSine: 0.01);
    await ride(sim, 5);
    await c.read(recordingProvider.notifier).start();
    for (var i = 0; i < 6; i++) {
      await ride(sim, 60, gradePercent: 3);
      await ride(sim, 60, gradePercent: -3);
    }
    await c.read(recordingProvider.notifier).stop();
    await Future<void>.delayed(const Duration(milliseconds: 20));

    final track = (await db.allTracks()).single;
    final points = await db.pointsFor(track.id);
    final withForce = points.where((p) => p.motionForward != null).toList();
    expect(withForce.length, greaterThan(points.length - 3));
    // Uphill: g × (3 % + the 1 % squash), as the phone measured it.
    expect(
      withForce[30].motionForward,
      closeTo(kGravity * (math.sin(math.atan(0.03)) + 0.01), 0.01),
    );

    final learned = store.calibrations['bike']!;
    expect(learned.offset, closeTo(0.01, 0.003));
    expect(learned.offsetSigma, lessThan(kMountOffsetSigma));
    expect(learned.at, calibratedAt); // still the same mount
  });

  test(
    'a new calibration keeps the zero learned on rides (less sure)',
    () async {
      await make(calibrations: {'bike': calibration.withOffset(0.006, 0.002)});
      final again = MountCalibration.fromReadings(
        phone.still(1),
        phone.still(-1),
        at: DateTime.utc(2026, 12, 10),
      );
      await c.read(mountCalibrationsProvider.notifier).calibrate('bike', again);
      final now = store.calibrations['bike']!;
      expect(now.at, DateTime.utc(2026, 12, 10));
      expect(now.offset, 0.006);
      expect(now.offsetSigma, 0.004);
      // A ride on the old one teaches the new nothing.
      await c.read(mountCalibrationsProvider.notifier).learn(
        'bike',
        calibration,
        (offset: 0.03, sigma: 0.001),
      );
      expect(store.calibrations['bike']!.offset, 0.006);
    },
  );

  test('the store keeps what it can read', () {
    final raw = encodeMountCalibrations({'a': calibration});
    final broken = raw.replaceFirst('}', '},"b":{"up":"nonsense"}');
    final back = decodeMountCalibrations(broken);
    expect(back.keys, ['a']);
    expect(back['a']!.forward.x, closeTo(calibration.forward.x, 1e-12));
  });
}
