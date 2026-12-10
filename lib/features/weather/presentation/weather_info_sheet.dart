import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/services/external_url.dart';
import '../../../core/utils/format.dart';
import '../../settings/application/settings_providers.dart';
import '../application/weather_providers.dart';

/// Open-Meteo, which the weather's CC BY licence asks to link next to the
/// data.
final Uri openMeteoUri = Uri.parse('https://open-meteo.com/');

/// The licence of Open-Meteo's data.
final Uri openMeteoLicenceUri = Uri.parse(
  'https://creativecommons.org/licenses/by/4.0/',
);

Future<void> openOpenMeteo() => openExternalUrl(openMeteoUri);

/// What the TEMP tile shows, how old it is, where it's from (with the
/// credit and links the licence asks for) and what Radl sends for it.
Future<void> showWeatherInfo(BuildContext context) =>
    showModalBottomSheet<void>(
      context: context,
      builder: (_) => const WeatherInfoSheet(),
    );

class WeatherInfoSheet extends ConsumerWidget {
  const WeatherInfoSheet({
    super.key,
    this.openSource = openOpenMeteo,
    this.openLicence = _openLicence,
  });

  /// Called by the source's link. Injectable for tests.
  final Future<void> Function() openSource;

  /// Called by the licence link. Injectable for tests.
  final Future<void> Function() openLicence;

  static Future<void> _openLicence() => openExternalUrl(openMeteoLicenceUri);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final weather = ref.watch(currentWeatherProvider);
    final units = ref.watch(settingsProvider.select((s) => s.units));
    final current = weather.current;
    final String headline;
    if (current != null) {
      final value = temperatureInUnits(current.temperatureC, units);
      headline =
          '${value.toStringAsFixed(1)} ${units.temperatureLabel} '
          'at ${formatClock(current.time)}'
          '${weather.status == WeatherStatus.offline ? ' (no connection now)' : ''}';
    } else {
      headline = switch (weather.status) {
        WeatherStatus.waiting => 'Waiting for a GPS position',
        WeatherStatus.offline =>
          'No connection to Open-Meteo — trying again '
              'every ${WeatherController.retryAfter.inMinutes} minutes',
        _ => 'Loading…',
      };
    }
    return SafeArea(
      child: Padding(
        key: const Key('weatherInfoSheet'),
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Temperature', style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 8),
            Text(
              headline,
              key: const Key('weatherHeadline'),
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 8),
            Text(
              'The air temperature of a weather model for your area (about '
              '2 km), at your height. Updated every '
              '${WeatherController.refreshEvery.inMinutes} minutes while the '
              'TEMP tile is on the screen and Radl is open. Only your '
              'position rounded to that area, and your height rounded to '
              '10 m, are sent.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 4),
            ListTile(
              key: const Key('openMeteoLink'),
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.thermostat),
              title: const Text('Weather data by Open-Meteo.com'),
              trailing: const Icon(Icons.open_in_new),
              onTap: () => unawaited(openSource()),
            ),
            ListTile(
              key: const Key('openMeteoLicenceLink'),
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.copyright),
              title: const Text('Licence: CC BY 4.0'),
              trailing: const Icon(Icons.open_in_new),
              onTap: () => unawaited(openLicence()),
            ),
          ],
        ),
      ),
    );
  }
}
