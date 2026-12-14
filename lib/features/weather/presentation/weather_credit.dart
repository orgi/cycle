import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/models/home_layout.dart';
import '../../map/application/home_layout_providers.dart';
import '../../radar/application/precip_providers.dart';
import '../../settings/application/settings_providers.dart';
import 'weather_info_sheet.dart';

/// Whether the map's credit line names Open-Meteo: for its weather shown
/// without a credit of its own beside it — the wind arrow at the dot, the
/// TEMP/WIND tile, whose label line holds the wind, and the POWER tile's
/// estimate, made with the wind. (TEMP and WIND keep the credit on their own
/// label lines.) Not while the rain radar's credit already
/// names Open-Meteo (the snow's data in use).
final weatherCreditShownProvider = Provider<bool>((ref) {
  final s = ref.watch(settingsProvider);
  final layout = ref.watch(homeLayoutProvider);
  final tempWind = [
    ...layout.top,
    ...layout.bottom,
  ].any((row) => row.contains(HomeTile.tempWind) ||
      row.contains(HomeTile.estPower));
  if (!s.windArrow && !tempWind) return false;
  final radarNamesIt =
      s.radarOverlay &&
      s.radarSnow &&
      ref.watch(precipControllerProvider.select((p) => p.cells.isNotEmpty));
  return !radarNamesIt;
});

/// "Open-Meteo" on the map's credit line, beside the OpenStreetMap credit and
/// in its style (CC BY 4.0: Open-Meteo asks for a credit next to its data).
/// Tap: the weather sheet, with the source's and the licence's links.
class WeatherCredit extends ConsumerWidget {
  const WeatherCredit({super.key, this.onOpen = showWeatherInfo});

  /// Called on tap. Injectable for tests.
  final Future<void> Function(BuildContext context) onOpen;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!ref.watch(weatherCreditShownProvider)) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(left: 8),
      child: Semantics(
        link: true,
        label: 'Weather data by Open-Meteo. Opens the weather details.',
        excludeSemantics: true,
        child: GestureDetector(
          key: const Key('weatherCredit'),
          onTap: () => unawaited(onOpen(context)),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: 0.55),
              borderRadius: BorderRadius.circular(4),
            ),
            child: const Padding(
              padding: EdgeInsets.symmetric(horizontal: 6, vertical: 2),
              child: Text(
                'Open-Meteo',
                style: TextStyle(fontSize: 10, color: Colors.white70),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
