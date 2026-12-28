import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/models/geo_sample.dart';
import '../../../core/motion/motion_sample.dart';
import '../../../core/motion/motion_service.dart';
import '../../../core/motion/motion_tracker.dart';
import '../../../core/motion/mount_calibration.dart';
import '../../../core/utils/gps_accuracy_filter.dart';
import '../../dashboard/application/app_foreground_providers.dart';
import '../../dashboard/application/ride_providers.dart';
import '../../settings/application/bike_profile_providers.dart';

/// The phone's motion sensors. Overridable in tests.
final motionServiceProvider = Provider<MotionService>(
  (ref) => switch (defaultTargetPlatform) {
    TargetPlatform.android ||
    TargetPlatform.iOS when !kIsWeb => NativeMotionService(),
    _ => const NoMotionService(),
  },
);

/// Persists the mount calibrations. Overridable in tests.
final mountCalibrationStoreProvider = Provider<MountCalibrationStore>(
  (_) => SharedPrefsMountCalibrationStore(),
);

/// Each bike's mount calibration on this phone (by bike id), loaded
/// asynchronously (none until then). Not synced.
final mountCalibrationsProvider =
    NotifierProvider<
      MountCalibrationsController,
      Map<String, MountCalibration>
    >(MountCalibrationsController.new);

class MountCalibrationsController
    extends Notifier<Map<String, MountCalibration>> {
  late final Future<void> _loaded;

  @override
  Map<String, MountCalibration> build() {
    _loaded = ref.read(mountCalibrationStoreProvider).load().then((stored) {
      // Anything set meanwhile wins.
      state = {...stored, ...state};
    }, onError: (Object _) {});
    return const {};
  }

  Future<void> _update(
    Map<String, MountCalibration> Function(Map<String, MountCalibration>) edit,
  ) async {
    await _loaded;
    state = edit(state);
    await ref.read(mountCalibrationStoreProvider).save(state);
  }

  /// [bikeId]'s new calibration, keeping the zero error learned before (a
  /// new calibration reads the mount afresh, but the tyres squash the same).
  Future<void> calibrate(String bikeId, MountCalibration c) => _update((m) {
    final before = m[bikeId];
    final kept = before == null
        ? c
        : c.withOffset(
            before.offset,
            // Known a bit less well: the mount may have moved too.
            (before.offsetSigma * 2).clamp(
              kMountOffsetMinSigma,
              kMountOffsetSigma,
            ),
          );
    return {...m, bikeId: kept};
  });

  Future<void> remove(String bikeId) => _update((m) => {...m}..remove(bikeId));

  /// A ride's measurement of [bikeId]'s zero error, combined with what was
  /// known.
  Future<void> learn(
    String bikeId,
    MountCalibration calibratedAs,
    ({double offset, double sigma}) measured,
  ) => _update((m) {
    final c = m[bikeId];
    // Recalibrated or removed during the ride: its axes were others.
    if (c == null || c.at != calibratedAs.at) return m;
    final next = combineOffsets((
      offset: c.offset,
      sigma: c.offsetSigma,
    ), measured);
    return {
      ...m,
      bikeId: c.withOffset(next.offset.clamp(-0.08, 0.08), next.sigma),
    };
  });
}

/// The active bike's mount calibration, or null.
final activeMountCalibrationProvider = Provider<MountCalibration?>((ref) {
  final id = ref.watch(bikeProfilesProvider.select((b) => b.activeId));
  return ref.watch(mountCalibrationsProvider.select((m) => m[id]));
});

/// What the motion sensors say now (null: the active bike's mount isn't
/// calibrated, the app is in the background, the phone isn't in its mount,
/// or not enough yet). Listened from `main()` so it runs whatever screen
/// is open; the native sensors run only while it has a calibrated bike and
/// the app is in the foreground.
final motionTrackingProvider =
    NotifierProvider<MotionTrackingController, MotionReading?>(
      MotionTrackingController.new,
    );

class MotionTrackingController extends Notifier<MotionReading?> {
  MotionTracker? _tracker;
  String? _bikeId;
  StreamSubscription<MotionSample>? _subscription;
  // Listened only while the active bike has a calibration: without one this
  // provider touches nothing (tests, and every bike not set up).
  ProviderSubscription<bool>? _foreground;
  ProviderSubscription<bool>? _recording;

  @override
  MotionReading? build() {
    ref.onDispose(_stop);
    ref.listen(activeMountCalibrationProvider, (_, _) => _apply());
    Future.microtask(() {
      if (ref.mounted) _apply();
    });
    return null;
  }

  void _apply() {
    final calibration = ref.read(activeMountCalibrationProvider);
    if (calibration == null) {
      _stop();
      _tracker = null;
      _bikeId = null;
      state = null;
      return;
    }
    _foreground ??= ref.listen(appForegroundProvider, (_, _) => _apply());
    _recording ??= ref.listen(recordingProvider, (before, recording) {
      if (recording && before != true) _tracker?.startRide();
      if (!recording && before == true) _learn();
    });
    final bikeId = ref.read(bikeProfilesProvider).activeId;
    if (_tracker?.calibration != calibration || _bikeId != bikeId) {
      _tracker = MotionTracker(calibration);
      _bikeId = bikeId;
      if (ref.read(recordingProvider)) _tracker!.startRide();
      state = null;
    }
    if (ref.read(appForegroundProvider)) {
      _subscription ??= ref
          .read(motionServiceProvider)
          .samples()
          .listen(
            _onMotion,
            // No sensors, or the platform refused: no motion gradient.
            onError: (Object _) {},
          );
    } else {
      _subscription?.cancel();
      _subscription = null;
      state = null;
    }
  }

  void _stop() {
    _subscription?.cancel();
    _subscription = null;
    _foreground?.close();
    _foreground = null;
    _recording?.close();
    _recording = null;
  }

  void _onMotion(MotionSample s) {
    final tracker = _tracker;
    if (tracker == null) return;
    tracker.addMotion(
      s,
      speedMps: ref.read(rideMetricsProvider).currentSpeedMps,
    );
    state = tracker.reading;
  }

  /// Every fix (from `RideController`): an accurate one's height is a
  /// point for the zero's fit.
  void addFix(GeoSample fix) {
    final height = fix.altitudeMeters;
    if (height == null || !isAccurateEnough(fix)) return;
    _tracker?.addHeight(height);
  }

  /// The mean forward force since the last recorded point (m/s², no zero
  /// error taken off), for the point being recorded; null without one.
  double? takePointForward() {
    final v = _tracker?.takeForward();
    return v == null ? null : (v * 1000).roundToDouble() / 1000;
  }

  /// After a ride: what its heights said about the zero error is kept for
  /// the bike.
  void _learn() {
    final tracker = _tracker, bikeId = _bikeId;
    final fit = tracker?.rideFit;
    if (tracker == null || bikeId == null || fit == null) return;
    unawaited(
      ref
          .read(mountCalibrationsProvider.notifier)
          .learn(bikeId, tracker.calibration, fit),
    );
  }
}
