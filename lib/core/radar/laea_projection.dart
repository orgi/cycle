import 'dart:math' as math;

import 'radar_grid.dart';

/// Lambert azimuthal equal-area projection on an ellipsoid — the projection of
/// the OPERA European radar composite (centre 55° N 10° E on WGS 84).
///
/// Formulas from Snyder, *Map Projections — A Working Manual* (USGS
/// Professional Paper 1395, 1987), pp. 187–190, the oblique aspect. Projected
/// coordinates include the false easting/northing, the way a GeoTIFF's model
/// space does.
class LaeaProjection implements RadarProjection {
  LaeaProjection({
    required this.centerLatitude,
    required this.centerLongitude,
    this.falseEasting = 0,
    this.falseNorthing = 0,
    this.semiMajorAxis = 6378137.0,
    this.inverseFlattening = 298.257223563,
  }) {
    final f = 1 / inverseFlattening;
    _e2 = 2 * f - f * f;
    _e = math.sqrt(_e2);
    _qp = _q(math.pi / 2);
    _rq = semiMajorAxis * math.sqrt(_qp / 2);
    final phi1 = _rad(centerLatitude);
    _beta1 = math.asin(_q(phi1) / _qp);
    _sinB1 = math.sin(_beta1);
    _cosB1 = math.cos(_beta1);
    _d = semiMajorAxis *
        (math.cos(phi1) / math.sqrt(1 - _e2 * math.pow(math.sin(phi1), 2))) /
        (_rq * _cosB1);
    _lambda0 = _rad(centerLongitude);
  }

  final double centerLatitude;
  final double centerLongitude;
  final double falseEasting;
  final double falseNorthing;
  final double semiMajorAxis;
  final double inverseFlattening;

  late final double _e2;
  late final double _e;
  late final double _qp;
  late final double _rq;
  late final double _beta1;
  late final double _sinB1;
  late final double _cosB1;
  late final double _d;
  late final double _lambda0;

  static double _rad(double deg) => deg * math.pi / 180;
  static double _deg(double rad) => rad * 180 / math.pi;

  /// Snyder's q (eq. 3-12).
  double _q(double phi) {
    final s = math.sin(phi);
    return (1 - _e2) *
        (s / (1 - _e2 * s * s) -
            (1 / (2 * _e)) * math.log((1 - _e * s) / (1 + _e * s)));
  }

  /// Projected (x, y) in metres of [latitude]/[longitude] (degrees).
  @override
  (double, double) forward(double latitude, double longitude) {
    final beta = math.asin((_q(_rad(latitude)) / _qp).clamp(-1.0, 1.0));
    final sinB = math.sin(beta), cosB = math.cos(beta);
    final dl = _rad(longitude) - _lambda0;
    final cosDl = math.cos(dl);
    final b = _rq * math.sqrt(2 / (1 + _sinB1 * sinB + _cosB1 * cosB * cosDl));
    final x = b * _d * cosB * math.sin(dl);
    final y = (b / _d) * (_cosB1 * sinB - _sinB1 * cosB * cosDl);
    return (x + falseEasting, y + falseNorthing);
  }

  /// (latitude, longitude) in degrees of projected [x]/[y] (metres).
  (double, double) inverse(double x, double y) {
    final px = x - falseEasting, py = y - falseNorthing;
    final rho = math.sqrt(math.pow(px / _d, 2) + math.pow(_d * py, 2));
    if (rho < 1e-9) return (centerLatitude, centerLongitude);
    final ce = 2 * math.asin((rho / (2 * _rq)).clamp(-1.0, 1.0));
    final sinCe = math.sin(ce), cosCe = math.cos(ce);
    final q = _qp * (cosCe * _sinB1 + _d * py * sinCe * _cosB1 / rho);
    final beta = math.asin((q / _qp).clamp(-1.0, 1.0));
    // Latitude from the authalic latitude (Snyder eq. 3-18).
    final e4 = _e2 * _e2, e6 = e4 * _e2;
    final phi = beta +
        (_e2 / 3 + 31 * e4 / 180 + 517 * e6 / 5040) * math.sin(2 * beta) +
        (23 * e4 / 360 + 251 * e6 / 3780) * math.sin(4 * beta) +
        (761 * e6 / 45360) * math.sin(6 * beta);
    final lambda = _lambda0 +
        math.atan2(px * sinCe,
            _d * rho * _cosB1 * cosCe - _d * _d * py * _sinB1 * sinCe);
    return (_deg(phi), _deg(lambda));
  }
}
