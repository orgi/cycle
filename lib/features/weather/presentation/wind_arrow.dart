import 'package:material_ui/material_ui.dart';

import '../../../core/weather/wind.dart';

/// Wind into the face.
const Color kHeadwindColor = Color(0xFFFF6B6B);

/// Wind from the side.
const Color kSidewindColor = Color(0xFFFFD54F);

/// Wind from behind.
const Color kTailwindColor = Color(0xFF81C784);

/// Too little to tell, or no direction of travel.
const Color kCalmWindColor = Colors.white60;

Color windSideColor(WindSide? side) => switch (side) {
  WindSide.head => kHeadwindColor,
  WindSide.side => kSidewindColor,
  WindSide.tail => kTailwindColor,
  WindSide.calm || null => kCalmWindColor,
};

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
