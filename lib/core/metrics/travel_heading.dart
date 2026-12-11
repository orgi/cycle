import '../models/geo_sample.dart';
import '../utils/geo.dart';
import '../utils/gps_accuracy_filter.dart';

/// Which way the rider is going, from the GPS positions: the bearing from
/// where they were [baseMeters] ago to where they are. Over 25 m a few
/// metres of GPS noise turn it by some degrees, not by a side — and a turn
/// shows within a few seconds.
///
/// Only while moving ([minSpeedMps]); standing still, the last direction is
/// kept for [hold] (a traffic light), then there is none.
class TravelHeading {
  TravelHeading({
    this.baseMeters = 25,
    this.minSpeedMps = 2,
    this.hold = const Duration(seconds: 60),
    this.keep = const Duration(seconds: 30),
  });

  final double baseMeters;
  final double minSpeedMps;
  final Duration hold;

  /// How far back positions are kept.
  final Duration keep;

  final List<GeoSample> _trail = [];
  GeoSample? _last;
  DateTime? _movingAt;
  double? _heading;

  /// Degrees clockwise from north; null when not moving (for a while).
  double? get heading => _heading;

  /// Takes the next fix; returns [heading].
  double? add(GeoSample fix) {
    if (!isAccurateEnough(fix)) return _heading;
    final last = _last;
    _last = fix;
    var speed = fix.speedMps;
    if (speed == null && last != null) {
      final seconds = fix.time.difference(last.time).inMilliseconds / 1000;
      if (seconds > 0) {
        speed =
            haversineMeters(
              last.latitude,
              last.longitude,
              fix.latitude,
              fix.longitude,
            ) /
            seconds;
      }
    }
    if (speed == null || speed < minSpeedMps) {
      _trail.clear();
      final movingAt = _movingAt;
      if (movingAt == null || fix.time.difference(movingAt) > hold) {
        _heading = null;
      }
      return _heading;
    }
    _movingAt = fix.time;
    _trail
      ..add(fix)
      ..removeWhere((p) => fix.time.difference(p.time) > keep);
    for (var i = _trail.length - 2; i >= 0; i--) {
      final p = _trail[i];
      if (haversineMeters(
            p.latitude,
            p.longitude,
            fix.latitude,
            fix.longitude,
          ) >=
          baseMeters) {
        _heading = bearingDegrees(
          p.latitude,
          p.longitude,
          fix.latitude,
          fix.longitude,
        );
        break;
      }
    }
    return _heading;
  }
}
