import 'package:cycle/core/radar/laea_projection.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test("matches EPSG's worked example (ETRS89-LAEA, Guidance Note 7-2)", () {
    // EPSG method 9820, example "ETRS89 / ETRS-LAEA": GRS 1980, origin
    // 52° N 10° E, FE 4321000, FN 3210000. 50° N 5° E → E 3962799.45,
    // N 2999718.85. An independent check of the formulas.
    final etrs = LaeaProjection(
      centerLatitude: 52,
      centerLongitude: 10,
      falseEasting: 4321000,
      falseNorthing: 3210000,
      inverseFlattening: 298.257222101,
    );
    final (x, y) = etrs.forward(50, 5);
    expect(x, closeTo(3962799.45, 0.01));
    expect(y, closeTo(2999718.85, 0.01));
    final (lat, lon) = etrs.inverse(3962799.45, 2999718.85);
    expect(lat, closeTo(50, 1e-7));
    expect(lon, closeTo(5, 1e-7));
  });

  group('OPERA grid (55° N 10° E, WGS 84)', () {
    final opera = LaeaProjection(
      centerLatitude: 55,
      centerLongitude: 10,
      falseEasting: 1950000,
      falseNorthing: -2100000,
    );

    test('the centre maps to the false easting/northing', () {
      final (x, y) = opera.forward(55, 10);
      expect(x, closeTo(1950000, 1e-6));
      expect(y, closeTo(-2100000, 1e-6));
    });

    test('Munich and Vienna land where the radar composite has them', () {
      // Checked against DWD's own radar for the same 5 minutes (the echoes
      // overlap best with no shift).
      final (mx, my) = opera.forward(48.14, 11.58);
      expect(mx, closeTo(2067774.20, 0.01));
      expect(my, closeTo(-2861529.04, 0.01));
      final (vx, vy) = opera.forward(48.21, 16.37);
      expect(vx, closeTo(2423509.66, 0.01));
      expect(vy, closeTo(-2833971.51, 0.01));
    });

    test('inverse undoes forward across Europe', () {
      for (final (lat, lon) in [
        (38.72, -9.14), // Lisbon
        (60.17, 24.94), // Helsinki
        (64.15, -21.94), // Reykjavik
        (47.07, 15.44), // Graz
        (55.0, 10.0),
      ]) {
        final (x, y) = opera.forward(lat, lon);
        final (lat2, lon2) = opera.inverse(x, y);
        expect(lat2, closeTo(lat, 1e-7), reason: '$lat,$lon');
        expect(lon2, closeTo(lon, 1e-7), reason: '$lat,$lon');
      }
    });
  });
}
