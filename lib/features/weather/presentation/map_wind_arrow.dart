import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/utils/format.dart';
import '../../../core/weather/wind.dart';
import '../../settings/application/settings_providers.dart';
import '../application/weather_providers.dart';
import '../application/wind_providers.dart';
import 'wind_arrow.dart';

/// The home map's wind arrow: where the wind blows, north up (the map
/// doesn't rotate), see-through over the map with no box, the wind speed
/// under it. While riding it's coloured like the WIND tile by the side the
/// wind hits the rider from; standing (no direction of travel) it's white.
/// Nothing until there's wind data. The same Open-Meteo request as the
/// TEMP/WIND tiles; its credit is on the map's credit line (`WeatherCredit`).
class MapWindArrow extends ConsumerWidget {
  const MapWindArrow({super.key, this.onTap});

  /// Tap: the weather sheet (speed, gusts, from where, the source).
  final VoidCallback? onTap;

  static const double arrowSize = 56;

  /// How much of the map shows through the arrow.
  static const double alpha = 0.75;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final wind = ref.watch(
      currentWeatherProvider.select((w) {
        final c = w.current;
        return c?.windKmh == null || c?.windFromDegrees == null
            ? null
            : (c!.windKmh!, c.windFromDegrees!);
      }),
    );
    if (wind == null) return const SizedBox.shrink();
    final units = ref.watch(settingsProvider.select((s) => s.units));
    final heading = ref.watch(travelHeadingProvider);
    final (kmh, from) = wind;
    final color = heading == null
        ? Colors.white
        : windSideColor(windSideOf(kmh, from, heading));
    // A dark glow, so it reads over light and dark map styles alike.
    const shadows = [
      Shadow(color: Colors.black87, blurRadius: 6),
      Shadow(color: Colors.black54, blurRadius: 2),
    ];
    return GestureDetector(
      key: const Key('mapWindArrow'),
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          WindArrow(
            key: const Key('mapWindArrowIcon'),
            degrees: windArrowDegrees(from, 0), // north up
            color: color.withValues(alpha: alpha),
            size: arrowSize,
            shadows: shadows,
          ),
          Text(
            '${speedInUnits(kmh, units).round()} ${units.speedLabel}',
            key: const Key('mapWindSpeed'),
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w600,
              color: color,
              shadows: shadows,
            ),
          ),
        ],
      ),
    );
  }
}
