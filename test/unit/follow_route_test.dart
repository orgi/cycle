import 'package:cycle/core/utils/geo.dart';
import 'package:cycle/features/routing/domain/follow_route.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('fromCoordinates computes cumulative distances', () {
    final route = FollowRoute.fromCoordinates('r', const [
      (43.7384, 7.4246),
      (43.7394, 7.4246),
      (43.7404, 7.4246),
    ]);

    expect(route.points.length, 3);
    expect(route.points.first.distanceFromStartMeters, 0);

    final leg = haversineMeters(43.7384, 7.4246, 43.7394, 7.4246);
    expect(route.points[1].distanceFromStartMeters, closeTo(leg, 0.01));
    expect(route.points[2].distanceFromStartMeters, closeTo(2 * leg, 0.5));
    expect(route.totalMeters, closeTo(2 * leg, 0.5));
  });

  test('collapses consecutive duplicate points (zero-length legs)', () {
    final route = FollowRoute.fromCoordinates('r', const [
      (43.7384, 7.4246),
      (43.7384, 7.4246), // exact duplicate, dropped
      (43.7394, 7.4246),
    ]);
    expect(route.points.length, 2);
  });

  test('throws when fewer than two distinct points', () {
    expect(
      () => FollowRoute.fromCoordinates('r', const [
        (43.7384, 7.4246),
        (43.7384, 7.4246),
      ]),
      throwsFormatException,
    );
  });

  test('fingerprint: same geometry = same id, whatever the name or times', () {
    final a = FollowRoute.fromCoordinates('A', const [
      (43.7384, 7.4246),
      (43.7394, 7.4246),
    ]);
    final b = FollowRoute.fromGpxPoints('B', [
      (lat: 43.7384, lon: 7.4246, ele: null, time: DateTime.utc(2026)),
      (lat: 43.7384, lon: 7.4246, ele: null, time: DateTime.utc(2026, 1, 1, 0, 0, 1)),
      (lat: 43.7394, lon: 7.4246, ele: null, time: DateTime.utc(2026, 1, 1, 0, 1)),
    ]);
    final moved = FollowRoute.fromCoordinates('A', const [
      (43.7384, 7.4246),
      (43.7395, 7.4246),
    ]);
    final reversed = FollowRoute.fromCoordinates('A', const [
      (43.7394, 7.4246),
      (43.7384, 7.4246),
    ]);
    expect(a.fingerprint, hasLength(32));
    expect(b.fingerprint, a.fingerprint);
    expect(moved.fingerprint, isNot(a.fingerprint));
    expect(reversed.fingerprint, isNot(a.fingerprint));
  });

  group('elevation', () {
    // Points ~111 m apart going north: up 100 m, down 40, up 60.
    FollowRoute route(List<double?> heights) => FollowRoute.fromGpxPoints('E', [
          for (var i = 0; i < heights.length; i++)
            (lat: 47 + i * 0.001, lon: 11.0, ele: heights[i], time: null),
        ]);
    final hilly = route([500, 550, 600, 580, 560, 590, 620]);

    test('profile, total climb and height along the route', () {
      expect(hilly.hasElevation, isTrue);
      expect(hilly.elevationProfile.points.length, 7);
      expect(hilly.totalClimbMeters, 160);
      final d1 = hilly.points[1].distanceFromStartMeters;
      expect(hilly.elevationAt(0), 500);
      expect(hilly.elevationAt(d1 / 2), closeTo(525, 1e-9));
      expect(hilly.elevationAt(hilly.totalMeters + 50), 620);
    });

    test('the climb still ahead shrinks as the rider gets on', () {
      final p = hilly.points;
      expect(hilly.climbRemainingMeters(0), 160);
      // Halfway up the first climb: 25 m of it done.
      expect(
          hilly.climbRemainingMeters(p[1].distanceFromStartMeters / 2),
          closeTo(135, 1e-9));
      // At the first top: only the 60 m after the dip is left.
      expect(hilly.climbRemainingMeters(p[2].distanceFromStartMeters), 60);
      // Going down doesn't change it.
      expect(hilly.climbRemainingMeters(p[4].distanceFromStartMeters), 60);
      expect(hilly.climbRemainingMeters(hilly.totalMeters), 0);
    });

    test('a route without heights has no profile', () {
      final flat = route([null, null, null]);
      expect(flat.hasElevation, isFalse);
      expect(flat.elevationAt(10), isNull);
      expect(flat.totalClimbMeters, 0);
      expect(flat.climbRemainingMeters(0), 0);
    });

    test('the gradient: from the route\'s heights, around a point', () {
      final p = hilly.points;
      final leg = p[1].distanceFromStartMeters; // ~111 m
      // Inside the first climb: 50 m up every leg.
      expect(hilly.gradeAt(leg / 2), closeTo(50 / leg * 100, 1e-9));
      // Down from the top: 20 m every leg.
      expect(hilly.gradeAt(p[3].distanceFromStartMeters),
          closeTo(-20 / leg * 100, 1e-9));
      // At the top it's the mean over the window: half up, half down.
      expect(hilly.gradeAt(p[2].distanceFromStartMeters),
          closeTo((50 - 20) / 2 / leg * 100, 1e-9));
      // A shorter window sees only the climb before it.
      expect(hilly.gradeAt(p[2].distanceFromStartMeters - 30, windowMeters: 40),
          closeTo(50 / leg * 100, 1e-9));
      // At the ends the window is cut short, not padded with flat.
      expect(hilly.gradeAt(0), closeTo(50 / leg * 100, 1e-9));
      expect(hilly.gradeAt(hilly.totalMeters), closeTo(30 / leg * 100, 1e-9));
    });

    test('the gradient the rider meets: turned round riding against the route',
        () {
      final leg = hilly.points[1].distanceFromStartMeters;
      final up = 50 / leg * 100;
      double? meets(double? heading) =>
          hilly.gradeForRider(leg / 2, segmentIndex: 0, headingDegrees: heading);
      expect(meets(null), closeTo(up, 1e-9)); // no direction yet: the route's
      expect(meets(0), closeTo(up, 1e-9)); // north, as the route runs
      expect(meets(350), closeTo(up, 1e-9));
      expect(meets(80), closeTo(up, 1e-9)); // across: still the route's way
      expect(meets(180), closeTo(-up, 1e-9)); // south: it runs down there
      expect(meets(100), closeTo(-up, 1e-9));
      expect(meets(265), closeTo(-up, 1e-9));
    });

    test('an out-and-back: on the way back, matched to the way out, the '
        'road falls', () {
      // 300 m north climbing 30 m, then back south on the same road.
      final route = FollowRoute.fromGpxPoints('O', [
        for (var i = 0; i <= 3; i++)
          (lat: 47 + i * 0.0009, lon: 11.0, ele: 500.0 + i * 10, time: null),
        for (var i = 2; i >= 0; i--)
          (lat: 47 + i * 0.0009, lon: 11.0, ele: 500.0 + i * 10, time: null),
      ]);
      final leg = route.points[1].distanceFromStartMeters;
      // The navigator matches the first of two equally near segments: the way
      // out (segment 1), whichever way the rider goes.
      final out = route.points[1].distanceFromStartMeters + leg / 2;
      expect(route.gradeForRider(out, segmentIndex: 1, headingDegrees: 0),
          closeTo(10 / leg * 100, 1e-9));
      expect(route.gradeForRider(out, segmentIndex: 1, headingDegrees: 180),
          closeTo(-10 / leg * 100, 1e-9));
      // Matched to the way back (segment 4) it's the same: down going south.
      final back = route.points[4].distanceFromStartMeters + leg / 2;
      expect(route.gradeForRider(back, segmentIndex: 4, headingDegrees: 180),
          closeTo(-10 / leg * 100, 1e-9));
      expect(route.gradeForRider(back, segmentIndex: 4, headingDegrees: 0),
          closeTo(10 / leg * 100, 1e-9));
    });

    test('no gradient without heights, or on a route too short', () {
      expect(route([null, null, null]).gradeAt(50), isNull);
      final short = FollowRoute.fromGpxPoints('S', const [
        (lat: 47.0, lon: 11.0, ele: 500.0, time: null),
        (lat: 47.0001, lon: 11.0, ele: 501.0, time: null),
      ]);
      expect(short.gradeAt(5), isNull);
    });

    test('heights don\'t change the route\'s identity', () {
      expect(route([500, 550, 600]).fingerprint,
          route([null, null, null]).fingerprint);
    });
  });
}
