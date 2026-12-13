import 'dart:math' as math;

/// Where the wind hits a rider from.
enum WindSide {
  /// Into the face (within 45° of straight ahead).
  head,

  /// From the side.
  side,

  /// From behind (within 45° of straight behind).
  tail,

  /// Too little wind to tell ([kCalmWindKmh]).
  calm,
}

/// Less wind than this has no side worth showing.
const double kCalmWindKmh = 5;

/// The wind's direction relative to a rider heading [headingDegrees]:
/// −180…180, 0 = straight into the face, ±180 = from behind, positive = from
/// the right.
double windAngle(double windFromDegrees, double headingDegrees) {
  final d = (windFromDegrees - headingDegrees) % 360; // 0…360
  return d > 180 ? d - 360 : d;
}

/// The part of [windKmh] from [windFromDegrees] along a rider heading
/// [headingDegrees]: positive into the face, negative from behind, 0 straight
/// from the side. What the rider feels as head- or tailwind.
double headwindPart(
  double windKmh,
  double windFromDegrees,
  double headingDegrees,
) => windKmh * math.cos((windFromDegrees - headingDegrees) * math.pi / 180);

/// The side [windKmh] from [windFromDegrees] hits a rider heading
/// [headingDegrees] from.
WindSide windSideOf(
  double windKmh,
  double windFromDegrees,
  double headingDegrees,
) {
  if (windKmh < kCalmWindKmh) return WindSide.calm;
  final a = windAngle(windFromDegrees, headingDegrees).abs();
  if (a <= 45) return WindSide.head;
  if (a >= 135) return WindSide.tail;
  return WindSide.side;
}

/// How far to turn an upward arrow (degrees clockwise) so it points where
/// the wind blows, with the direction of travel up.
double windArrowDegrees(double windFromDegrees, double headingDegrees) =>
    (windFromDegrees + 180 - headingDegrees) % 360;

/// The 8-point compass name of [degrees] ("N", "NE", … "NW").
String compassName(double degrees) {
  const names = ['N', 'NE', 'E', 'SE', 'S', 'SW', 'W', 'NW'];
  return names[((degrees % 360) / 45).round() % 8];
}
