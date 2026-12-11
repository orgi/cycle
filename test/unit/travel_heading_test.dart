import 'dart:math' as math;

import 'package:cycle/core/metrics/travel_heading.dart';
import 'package:cycle/core/models/geo_sample.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final t0 = DateTime.utc(2026, 12, 11, 10);
  const lat0 = 48.0, lon0 = 11.0;
  final mLon = 111320 * math.cos(lat0 * math.pi / 180);

  /// A fix [east]/[north] metres from the start, [s] seconds in.
  GeoSample at(
    double east,
    double north,
    int s, {
    double? speed = 7,
    double accuracy = 4,
  }) => GeoSample(
    latitude: lat0 + north / 111320,
    longitude: lon0 + east / mLon,
    time: t0.add(Duration(seconds: s)),
    speedMps: speed,
    accuracyMeters: accuracy,
  );

  test('going east: 90°, once 25 m are behind', () {
    final h = TravelHeading();
    expect(h.add(at(0, 0, 0)), isNull);
    expect(h.add(at(7, 0, 1)), isNull);
    expect(h.add(at(14, 0, 2)), isNull);
    expect(h.add(at(21, 0, 3)), isNull);
    expect(h.add(at(28, 0, 4)), closeTo(90, 0.5));
  });

  test('a turn shows within a few seconds; GPS noise stays small', () {
    final h = TravelHeading();
    for (var s = 0; s <= 10; s++) {
      // ±3 m of noise across the road.
      h.add(at(s * 7.0, s.isEven ? 3 : -3, s));
    }
    expect(h.heading!, closeTo(90, 15));
    // Turned left, north.
    for (var s = 1; s <= 5; s++) {
      h.add(at(70, s * 7.0, 10 + s));
    }
    expect(h.heading!, closeTo(0, 10));
  });

  test('standing still: kept for a minute (a traffic light), then none', () {
    final h = TravelHeading();
    for (var s = 0; s <= 5; s++) {
      h.add(at(s * 7.0, 0, s));
    }
    expect(h.heading, closeTo(90, 0.5));
    // Stopped, the GPS wandering: no new direction from that.
    expect(h.add(at(36, 4, 20, speed: 0.3)), closeTo(90, 0.5));
    expect(h.add(at(33, -3, 65, speed: 0.2)), closeTo(90, 0.5));
    expect(h.add(at(35, 2, 66, speed: 0.2)), isNull);
    // Moving again (north): a new direction after 25 m, not the old one.
    expect(h.add(at(35, 10, 67)), isNull);
    expect(h.add(at(35, 40, 71)), closeTo(0, 0.5));
  });

  test('bad fixes are left out', () {
    final h = TravelHeading();
    for (var s = 0; s <= 5; s++) {
      h.add(at(s * 7.0, 0, s));
    }
    // A 30 m-accuracy fix far to the north changes nothing.
    expect(h.add(at(42, 60, 6, accuracy: 30)), closeTo(90, 0.5));
  });

  test('fixes without a speed: from the distance between them', () {
    final h = TravelHeading();
    for (var s = 0; s <= 5; s++) {
      h.add(at(0, s * -7.0, s, speed: null));
    }
    expect(h.heading, closeTo(180, 0.5));
    // Walking pace between fixes: standing.
    final slow = TravelHeading(hold: Duration.zero);
    for (var s = 0; s <= 30; s++) {
      slow.add(at(s * 1.0, 0, s, speed: null));
    }
    expect(slow.heading, isNull);
  });
}
