import 'package:cycle/features/map/presentation/wind_spot.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mapsforge_flutter_core/model.dart';

void main() {
  // The dot's extent and a "18 km/h" label at 12 px bold, roughly.
  final spot = WindSpot(dotRadius: 10, labelWidth: 46, labelHeight: 15);

  // A road through the dot, north–south (screen up–down), 300 px each way:
  // the track behind a rider going north and the route ahead.
  const northSouth = [(0.0, 300.0, 0.0, 0.0), (0.0, 0.0, 0.0, -300.0)];
  const eastWest = [(-300.0, 0.0, 0.0, 0.0), (0.0, 0.0, 300.0, 0.0)];

  group('where the wind arrow goes beside the dot', () {
    test('no lines: right of the direction of travel; standing, right of '
        'the dot', () {
      expect(spot.choose(const [], headingDegrees: 0), 90);
      expect(spot.choose(const [], headingDegrees: 90), 180);
      expect(spot.choose(const [], headingDegrees: 180), 270);
      expect(spot.choose(const [], headingDegrees: 270), 0);
      expect(spot.choose(const []), 90);
      // Between the eight places: the nearest to the right side.
      expect(spot.choose(const [], headingDegrees: 30), 135);
    });

    test('beside the road, never on it — whichever way the wind blows', () {
      // Riding north: off the track behind and the route ahead.
      expect(spot.choose(northSouth, headingDegrees: 0), 90);
      expect(spot.clearance(0, northSouth), lessThan(0));
      expect(spot.clearance(180, northSouth), lessThan(0));
      expect(spot.clearance(90, northSouth), greaterThan(10));
      // Riding east on an east–west road.
      expect(spot.choose(eastWest, headingDegrees: 90), 180);
      expect(spot.clearance(90, eastWest), lessThan(0));
      expect(spot.clearance(270, eastWest), lessThan(0));
      // Standing on that road: not on it either.
      final standing = spot.choose(eastWest);
      expect(
        spot.clearance(standing, eastWest),
        greaterThanOrEqualTo(WindSpot.clearEnough),
      );
      expect([90, 270], isNot(contains(standing)));
    });

    test('a turn just ahead to the right: the left side', () {
      // Riding north; 10 px ahead the route turns east.
      const turn = [
        (0.0, 300.0, 0.0, 0.0),
        (0.0, 0.0, 0.0, -10.0),
        (0.0, -10.0, 300.0, -10.0),
      ];
      expect(spot.clearance(90, turn), lessThan(WindSpot.clearEnough));
      expect(spot.choose(turn, headingDegrees: 0), 270);
    });

    test('riding, never ahead, route or not: it\'s the road to come', () {
      // Placed while standing (right of the dot), then riding east.
      expect(spot.choose(const []), 90);
      expect(spot.choose(const [], headingDegrees: 90, current: 90), 180);
      expect(spot.choose(const [], headingDegrees: 0, current: 0), 90);
      // Behind or beside is fine to stay.
      expect(spot.choose(const [], headingDegrees: 0, current: 180), 180);
      expect(spot.choose(const [], headingDegrees: 0, current: 270), 270);
    });

    test('stays where it is while that is clear (no hopping about)', () {
      expect(spot.choose(northSouth, headingDegrees: 0, current: 270), 270);
      expect(spot.choose(northSouth, headingDegrees: 0, current: 225), 225);
      // Not once the road runs through it: turned east, the place right of
      // the way north is on the road ahead — right of the new way instead.
      expect(spot.choose(eastWest, headingDegrees: 90, current: 90), 180);
    });

    test('the speed counts too: a line clear of the arrow but through the '
        'speed', () {
      // At 90 the arrow's room ends ~43 px right of the dot; the speed is
      // beyond. A north–south line 60 px right only crosses the speed.
      const throughLabel = [(60.0, 300.0, 60.0, -300.0)];
      final (sx, _) = spot.arrowAt(90);
      expect(60 - sx, greaterThan(WindSpot.arrowRadius));
      expect(spot.clearance(90, throughLabel), lessThan(0));
      expect(spot.choose(throughLabel), 270);
    });

    test('no place clear (a tangle of roads): the clearest one', () {
      final tangle = [
        for (var b = 0; b < 360; b += 45)
          if (b != 135) ...[
            (0.0, 0.0, spot.labelAt(b).$1 * 1.5, spot.labelAt(b).$2 * 1.5),
          ],
      ];
      expect(spot.choose(tangle, headingDegrees: 0), 135);
    });

    test('tried beside the way first (right, then left), then the diagonals '
        '— behind before ahead', () {
      expect(WindSpot.preferred(0), [90, 270, 135, 45, 225, 315, 180, 0]);
      expect(WindSpot.preferred(90).take(2), [180, 0]);
      expect(WindSpot.preferred(null).first, 90);
      expect(WindSpot.preferred(0).toSet(), {
        0,
        45,
        90,
        135,
        180,
        225,
        270,
        315,
      });
    });
  });

  test('segments near a point, relative to it', () {
    final found = <(double, double, double, double)>[];
    visitSegmentsNear(
      [
        Mappoint(1000, 1000),
        Mappoint(1010, 1000),
        Mappoint(2000, 1000),
        Mappoint(2000, 2000),
      ],
      1005,
      1003,
      50,
      (ax, ay, bx, by) => found.add((ax, ay, bx, by)),
    );
    expect(found, [(-5.0, -3.0, 5.0, -3.0), (5.0, -3.0, 995.0, -3.0)]);
  });
}
