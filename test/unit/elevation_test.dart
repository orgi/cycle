import 'dart:math' as math;

import 'package:cycle/core/metrics/elevation.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('AltitudeSmoother', () {
    test('averages the last few altitudes', () {
      final s = AltitudeSmoother(window: 3);
      expect(s.value, isNull);
      expect(s.add(100), 100);
      expect(s.add(103), 101.5);
      expect(s.add(106), 103);
      expect(s.add(109), 106); // 100 has dropped out
      s.reset();
      expect(s.value, isNull);
    });
  });

  group('ClimbCounter', () {
    double climb(List<double> altitudes, {double threshold = 5}) {
      final c = ClimbCounter(thresholdMeters: threshold);
      altitudes.forEach(c.add);
      return c.climbMeters;
    }

    test('a steady climb counts in full', () {
      expect(climb([for (var a = 500.0; a <= 600; a += 1) a]), 100);
    });

    test('noise smaller than the threshold never adds up', () {
      expect(
          climb([for (var i = 0; i < 600; i++) i.isEven ? 500.0 : 504.0]), 0);
    });

    test('a dip smaller than the threshold does not end a climb', () {
      expect(climb([500, 510, 506, 520]), 20);
    });

    test('climbs separated by real descents each count', () {
      expect(climb([500, 550, 520, 580, 400, 450]), 50 + 60 + 50);
    });

    test(
        'a descent counts nothing, and the climb after it starts at the '
        'bottom', () {
      expect(climb([600, 590, 570, 520, 523, 530]), 10);
    });

    test(
        'a start that wobbles below the first height still counts from the '
        'low point', () {
      expect(climb([100, 98, 96, 103]), 7);
    });
  });

  group('ElevationProfileBuilder', () {
    test('keeps a point every spacing, plus the newest fix', () {
      final b = ElevationProfileBuilder(spacingMeters: 10);
      for (var d = 0.0; d <= 25; d += 5) {
        b.add(d, 500 + d);
      }
      expect(b.profile.points, const [
        ProfilePoint(0, 500),
        ProfilePoint(10, 510),
        ProfilePoint(20, 520),
        ProfilePoint(25, 525),
      ]);
    });

    test('a long ride stays a bounded number of points, start and end kept',
        () {
      final b = ElevationProfileBuilder(maxPoints: 100, spacingMeters: 10);
      for (var d = 0.0; d <= 100000; d += 5) {
        b.add(d, 500 + 100 * math.sin(d / 5000));
      }
      final points = b.profile.points;
      expect(points.length, lessThanOrEqualTo(101));
      expect(points.length, greaterThan(40));
      expect(points.first.distanceMeters, 0);
      expect(points.last.distanceMeters, 100000);
      for (var i = 1; i < points.length; i++) {
        expect(points[i].distanceMeters,
            greaterThan(points[i - 1].distanceMeters));
      }
    });

    test('each point carries the mean speed since the point before', () {
      final b = ElevationProfileBuilder(spacingMeters: 10)
        ..add(0, 500, speedMps: 2)
        ..add(5, 500, speedMps: 4)
        ..add(10, 500, speedMps: 6) // kept: the fixes at 5 and 10 m
        ..add(15, 500, speedMps: 9); // the newest fix, not kept yet
      expect([for (final p in b.profile.points) p.speedMps], [2, 5, 9]);
      b.add(17, 500); // no speed: the head keeps the mean of those with one
      expect(b.profile.points.last.speedMps, 9);
      // Without any speeds (a route's heights), none.
      final none = ElevationProfileBuilder()..add(0, 1)..add(20, 2);
      expect(none.profile.points.map((p) => p.speedMps), [null, null]);
    });

    test('halving merges the speeds, weighted by their fixes', () {
      final b = ElevationProfileBuilder(maxPoints: 4, spacingMeters: 10)
        ..add(0, 0, speedMps: 1)
        ..add(10, 0, speedMps: 2) // one fix
        ..add(15, 0, speedMps: 3)
        ..add(20, 0, speedMps: 3) // two fixes
        ..add(30, 0, speedMps: 6)
        ..add(40, 0, speedMps: 8); // a fifth point: halved
      final points = b.profile.points;
      expect([for (final p in points) p.distanceMeters], [0, 20, 40]);
      expect(points[0].speedMps, 1);
      expect(points[1].speedMps, closeTo((2 + 3 + 3) / 3, 1e-9));
      expect(points[2].speedMps, 7);
      // The next point comes 20 m on, its speed only its own fixes'.
      b
        ..add(50, 0, speedMps: 10)
        ..add(60, 0, speedMps: 12);
      expect(b.profile.points.last.speedMps, 11);
    });

    test('the same profile object until something is added', () {
      final b = ElevationProfileBuilder()..add(0, 1);
      expect(identical(b.profile, b.profile), isTrue);
      final before = b.profile;
      b.add(3, 2);
      expect(identical(before, b.profile), isFalse);
    });
  });

  group('ElevationProfile', () {
    test('min, max and thinning', () {
      final p = ElevationProfile([
        for (var i = 0; i < 1000; i++) ProfilePoint(i * 10.0, 500.0 + i % 7),
      ]);
      expect(p.minElevation, 500);
      expect(p.maxElevation, 506);
      final t = p.thinned(100);
      expect(t.points.length, inInclusiveRange(100, 101));
      expect(t.points.first, p.points.first);
      expect(t.points.last, p.points.last);
      expect(identical(p.thinned(5000), p), isTrue);
    });
  });

  group('GradeMeter', () {
    test('the slope over the last 150 m, once 90 m are ridden', () {
      final g = GradeMeter();
      for (var d = 0.0; d < 90; d += 5) {
        g.add(d, 500 + d * 0.06);
      }
      expect(g.percent, isNull);
      g.add(90, 500 + 90 * 0.06);
      expect(g.percent, 6);
    });

    test('downhill is negative; only the last 150 m count', () {
      final g = GradeMeter();
      var d = 0.0, h = 500.0;
      for (var i = 0; i < 200; i++) {
        g.add(d += 5, h += 0.4); // 8 % for a kilometre
      }
      expect(g.percent, 8);
      for (var i = 0; i < 30; i++) {
        g.add(d += 5, h -= 0.15); // then 150 m at -3 %
      }
      expect(g.percent, -3);
    });

    test('standing still adds nothing: the value stays', () {
      final g = GradeMeter();
      for (var d = 0.0; d <= 300; d += 5) {
        g.add(d, 500 + d * 0.05);
      }
      expect(g.percent, 5);
      for (var i = 0; i < 100; i++) {
        g.add(300, 515 + 10 * math.sin(i / 10)); // the height wanders
      }
      expect(g.percent, 5);
      expect(g.rawPercent, closeTo(5, 1e-9));
    });

    test('GPS noise: about right, and it changes seldom', () {
      // 4 % with ±2 m of noise on every fix, a fix every 5 m (18 km/h).
      int changes(GradeMeter g, List<int?> shown) {
        final rnd = math.Random(3);
        var n = 0;
        int? last;
        for (var i = 0; i < 2000; i++) {
          final d = i * 5.0;
          g.add(d, 500 + d * 0.04 + (rnd.nextDouble() - 0.5) * 4);
          if (g.percent != null) shown.add(g.percent);
          if (last != null && g.percent != last) n++;
          last = g.percent;
        }
        return n;
      }

      final shown = <int?>[];
      final withHysteresis = changes(GradeMeter(), shown);
      expect(shown.every((p) => p! >= 3 && p <= 5), isTrue);
      final plain = changes(GradeMeter(hysteresisPercent: 0), []);
      // The hysteresis is what keeps it from flipping on every few fixes.
      expect(withHysteresis, lessThan(plain / 3));
      expect(withHysteresis, lessThan(100)); // < one change per 100 m
    });

    test('a gap in the fixes (a tunnel): none until 90 m are ridden again',
        () {
      final g = GradeMeter();
      for (var d = 0.0; d <= 300; d += 5) {
        g.add(d, 500 + d * 0.05);
      }
      expect(g.percent, 5);
      g.add(800, 500); // the next fix, 500 m on
      expect(g.percent, isNull);
      for (var d = 805.0; d < 890; d += 5) {
        g.add(d, 500 - (d - 800) * 0.02);
      }
      expect(g.percent, isNull);
      g.add(890, 500 - 90 * 0.02);
      expect(g.percent, -2);
    });

    test('reset forgets the road', () {
      final g = GradeMeter();
      for (var d = 0.0; d <= 200; d += 5) {
        g.add(d, d * 0.1);
      }
      expect(g.percent, 10);
      g.reset();
      expect(g.percent, isNull);
      g.add(0, 0); // distances start over
      expect(g.percent, isNull);
    });
  });

  group('RideElevation', () {
    test('smoothed height, climb and profile from the same fixes', () {
      final e = RideElevation();
      expect(e.elevationMeters, isNull);
      expect(e.profile.isEmpty, isTrue);
      final points = <({double? altitude, double? speedMps})>[];
      for (var i = 0; i <= 300; i++) {
        // 300 m of climb with ±3 m of GPS jitter, and a few fixes without
        // a height.
        final a = i % 50 == 7 ? null : 400 + i + (i.isEven ? 3.0 : -3.0);
        points.add((altitude: a, speedMps: 2));
        e.add(a, i * 5.0, 2);
      }
      expect(e.climbMeters, closeTo(300, 6));
      expect(e.elevationMeters, closeTo(700, 3));
      expect(e.profile.points.last.distanceMeters, 1500);
      // The saved ride's points give the same climb.
      expect(rideClimbMeters(points), e.climbMeters);
    });

    test('jitter along a flat road adds next to no climb', () {
      final rnd = math.Random(7);
      final points = [
        for (var i = 0; i < 3600; i++)
          (altitude: 520 + (rnd.nextDouble() - 0.5) * 6, speedMps: 6.0),
      ];
      expect(rideClimbMeters(points), lessThan(10));
    });

    test('standing still adds no climb, however the height wanders', () {
      final e = RideElevation();
      for (var i = 0; i < 1800; i++) {
        // A slow 20 m wander over half an hour at a café.
        e.add(520 + 10 * math.sin(i / 200), 1000, 0.1);
      }
      expect(e.climbMeters, 0);
      expect(e.elevationMeters, isNotNull); // the height still shows
      for (var i = 1; i <= 30; i++) {
        e.add(524 + i * 2.0, 1000 + i * 4.0, 3); // riding on, 60 m up
      }
      expect(e.climbMeters, closeTo(60, 6));
    });

    test('the gradient from moving fixes only; their speeds on the profile',
        () {
      final e = RideElevation();
      expect(e.gradePercent, isNull);
      var d = 0.0;
      for (var i = 0; i < 60; i++) {
        e.add(400 + (d += 5) * 0.07, d, 3); // 300 m at 7 %
      }
      expect(e.gradePercent, 7);
      // Creeping (GPS speed under 0.3 m/s) while the height jumps: no
      // gradient from that, as no climb.
      for (var i = 0; i < 20; i++) {
        e.add(500 + i * 3.0, d += 1, 0.1);
      }
      expect(e.gradePercent, 7);
      expect(e.profile.points.first.speedMps, 3);
      expect(e.profile.points.last.speedMps, closeTo(0.1, 1e-9));
    });

    test('reset starts a new ride', () {
      final e = RideElevation()
        ..add(500, 0, 3)
        ..add(520, 100, 3);
      for (var i = 1; i <= 40; i++) {
        e.add(520 + i * 0.5, 100 + i * 5.0, 3);
      }
      expect(e.gradePercent, 10);
      e.reset();
      expect(e.climbMeters, 0);
      expect(e.elevationMeters, isNull);
      expect(e.gradePercent, isNull);
      expect(e.profile.points, isEmpty);
    });
  });
}
