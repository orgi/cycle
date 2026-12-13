import 'package:material_ui/material_ui.dart';


/// Strong wind into the face ([kFullWindKmh] or more of it).
const Color kHeadwindColor = Color(0xFFFF6B6B);

/// Light wind into the face (half of [kFullWindKmh]).
const Color kLightHeadwindColor = Color(0xFFFFD54F);

/// Strong wind from behind.
const Color kTailwindColor = Color(0xFF81C784);

/// Light wind from behind.
const Color kLightTailwindColor = Color(0xFFC5E1A5);

/// Only from the side, or no direction of travel.
const Color kCalmWindColor = Colors.white60;

/// This much head- or tailwind (km/h of it along the way) gets the full
/// colour: a fresh breeze (Beaufort 5 starts at 29 km/h, 4 at 20) is hard
/// work into the face and a real push from behind.
const double kFullWindKmh = 20;

/// The colour of a wind with [headwindKmh] of it along the way
/// (`headwindPart`: positive into the face, negative from behind): the more,
/// the deeper — [neutral] → amber → red into the face, [neutral] → light
/// green → green from behind, full at [kFullWindKmh]. A wind straight from
/// the side has none along the way and stays [neutral]; so does a null (no
/// direction of travel).
Color windColor(double? headwindKmh, {Color neutral = kCalmWindColor}) {
  if (headwindKmh == null) return neutral;
  final t = (headwindKmh.abs() / kFullWindKmh).clamp(0.0, 1.0);
  final (light, full) = headwindKmh >= 0
      ? (kLightHeadwindColor, kHeadwindColor)
      : (kLightTailwindColor, kTailwindColor);
  return t <= 0.5
      ? Color.lerp(neutral, light, t * 2)!
      : Color.lerp(light, full, t * 2 - 1)!;
}

/// An arrow where the wind blows, turned [degrees] clockwise from up (the
/// direction of travel), in [color].
class WindArrow extends StatelessWidget {
  const WindArrow({
    super.key,
    required this.degrees,
    required this.color,
    this.size = 22,
    this.shadows,
  });

  final double degrees;
  final Color color;
  final double size;

  /// Around the arrow, e.g. a dark glow so it reads over the map.
  final List<Shadow>? shadows;

  @override
  Widget build(BuildContext context) => Transform.rotate(
    angle: degrees * 3.141592653589793 / 180,
    child: Icon(Icons.navigation, size: size, color: color, shadows: shadows),
  );
}
