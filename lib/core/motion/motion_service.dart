import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'motion_sample.dart';
import 'mount_calibration.dart';

/// The phone's motion sensors, a [MotionSample] a second while listened to.
/// Behind an interface so tests inject a fake.
abstract class MotionService {
  /// Broadcast; the sensors run while anyone listens (and the app is in the
  /// foreground). Errors if the phone has no accelerometer.
  Stream<MotionSample> samples();
}

/// `cycle/motion` (MainActivity.kt, AppDelegate.swift): the accelerometer
/// and the gyroscope sampled ~50 times a second natively and averaged to
/// one sample a second — only while Dart listens and the app is in the
/// foreground. No permission on either platform.
class NativeMotionService implements MotionService {
  static const _channel = EventChannel('cycle/motion');

  // One stream for every listener: a second `receiveBroadcastStream` would
  // replace the first's native sink, and its cancel would stop both.
  late final Stream<MotionSample> _stream = _channel
      .receiveBroadcastStream()
      .map(MotionSample.fromEvent)
      .where((s) => s != null)
      .cast<MotionSample>();

  @override
  Stream<MotionSample> samples() => _stream;
}

/// No motion sensors (desktop, tests).
class NoMotionService implements MotionService {
  const NoMotionService();

  @override
  Stream<MotionSample> samples() => const Stream.empty();
}

/// The bikes' mount calibrations, by bike id. Local to the phone: each
/// phone sits differently in a mount and has its own sensor.
abstract class MountCalibrationStore {
  Future<Map<String, MountCalibration>> load();
  Future<void> save(Map<String, MountCalibration> calibrations);
}

class SharedPrefsMountCalibrationStore implements MountCalibrationStore {
  static const _key = 'motion.calibrations';

  /// Never throws: unreadable is none.
  @override
  Future<Map<String, MountCalibration>> load() async {
    try {
      final raw = (await SharedPreferences.getInstance()).getString(_key);
      if (raw == null) return const {};
      return decodeMountCalibrations(raw);
    } catch (_) {
      return const {};
    }
  }

  @override
  Future<void> save(Map<String, MountCalibration> calibrations) async =>
      (await SharedPreferences.getInstance()).setString(
        _key,
        encodeMountCalibrations(calibrations),
      );
}

class MemoryMountCalibrationStore implements MountCalibrationStore {
  MemoryMountCalibrationStore([Map<String, MountCalibration>? calibrations])
    : calibrations = {...?calibrations};

  Map<String, MountCalibration> calibrations;

  @override
  Future<Map<String, MountCalibration>> load() async => {...calibrations};

  @override
  Future<void> save(Map<String, MountCalibration> c) async =>
      calibrations = {...c};
}

String encodeMountCalibrations(Map<String, MountCalibration> c) =>
    jsonEncode({for (final e in c.entries) e.key: e.value.toJson()});

/// Skips an entry it can't read rather than losing the rest.
Map<String, MountCalibration> decodeMountCalibrations(String raw) {
  final out = <String, MountCalibration>{};
  for (final e in (jsonDecode(raw) as Map<String, dynamic>).entries) {
    try {
      out[e.key] = MountCalibration.fromJson(e.value as Map<String, Object?>);
    } catch (_) {}
  }
  return out;
}
