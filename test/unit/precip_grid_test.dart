import 'package:cycle/core/weather/precip_grid.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a point: its key, its place, how it is sent', () {
    for (final p in const [
      PrecipPoint(957, 234),
      PrecipPoint(-1, -3599),
      PrecipPoint(1800, 3600),
      PrecipPoint(-1800, 0),
    ]) {
      expect(PrecipPoint.ofKey(p.key), p);
    }
    const p = PrecipPoint(957, 234);
    expect(p.latitude, closeTo(47.85, 1e-9));
    expect(p.latitudeText, '47.85');
    expect(p.longitudeText, '11.70');
    expect(const PrecipPoint(-1, -3).latitudeText, '-0.05');
    expect(p, const PrecipPoint(957, 234));
    expect(p == const PrecipPoint(957, 235), isFalse);
  });

  test('the step: as fine as possible, ~64 points in the picture', () {
    // The radar picture at zoom 12 round Munich: ~0.27° × 0.4°.
    int step(double dLat, double dLon) => precipStepFor(
      south: 48.0,
      west: 11.4,
      north: 48.0 + dLat,
      east: 11.4 + dLon,
    );
    expect(step(0.4, 0.27), 1); // 9 × 6
    expect(step(0.8, 0.54), 2); // zoom 11
    expect(step(1.6, 1.08), 4);
    expect(step(3.2, 2.16), 8);
    expect(step(60, 60), 64);
    for (final d in [0.1, 0.3, 0.7, 1.5, 5.0]) {
      final s = step(d, d) * kPrecipBaseDegrees;
      final points = ((d / s).floor() + 1) * ((d / s).floor() + 1);
      expect(points, lessThanOrEqualTo(kPrecipMaxPicturePoints));
    }
  });

  test('the snow share between grid points: blended, smooth', () {
    // Snow at the north-west point, rain at the others (step 2: 0.1°).
    final field = PrecipField(2, {
      const PrecipPoint(480, 116).key: 1,
      const PrecipPoint(480, 118).key: 0,
      const PrecipPoint(478, 116).key: 0,
      const PrecipPoint(478, 118).key: 0,
    });
    expect(field.shareAt(24.0, 5.8), closeTo(1, 1e-9)); // on the point
    expect(field.shareAt(23.9, 5.9), closeTo(0, 1e-9));
    expect(field.shareAt(23.95, 5.85), closeTo(0.25, 1e-9)); // middle
    expect(field.shareAt(24.0, 5.85), closeTo(0.5, 1e-9));
    // Points of another step's grid aren't used (478 isn't on step 4's).
    expect(
      PrecipField(4, {const PrecipPoint(478, 118).key: 1}).shareAt(23.9, 5.9),
      0,
    );
  });

  test('only points with a value count; none = rain', () {
    final one = PrecipField(1, {const PrecipPoint(957, 234).key: 1});
    // Anywhere in the four cells round it: its value, not faded by the
    // points no one asked for (dry there).
    expect(one.shareAt(47.86, 11.71), closeTo(1, 1e-9));
    expect(one.shareAt(47.82, 11.68), closeTo(1, 1e-9));
    expect(one.shareAt(47.95, 11.70), 0); // two cells away
    expect(const PrecipField.empty(1).shareAt(47.85, 11.7), 0);
    expect(const PrecipField.empty(1).isEmpty, isTrue);
  });

  test('the points a place blends from', () {
    expect(precipPointsAround(47.87, 11.72, 1).toSet(), {
      const PrecipPoint(957, 234),
      const PrecipPoint(957, 235),
      const PrecipPoint(958, 234),
      const PrecipPoint(958, 235),
    });
    expect(precipPointsAround(47.87, 11.72, 4).toSet(), {
      const PrecipPoint(956, 232),
      const PrecipPoint(956, 236),
      const PrecipPoint(960, 232),
      const PrecipPoint(960, 236),
    });
  });

  test('nearest first: distance with longitude shrunk by latitude', () {
    // 0.1° of longitude at 60° N is half as far as 0.1° of latitude.
    final east = precipDistance2(const PrecipPoint(1200, 2), 60, 0);
    final north = precipDistance2(const PrecipPoint(1202, 0), 60, 0);
    expect(east, closeTo(north / 4, 1e-6));
  });
}
