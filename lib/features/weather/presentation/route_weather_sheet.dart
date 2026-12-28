import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/services/external_url.dart';
import '../../../core/services/settings/app_settings.dart';
import '../../../core/utils/format.dart';
import '../../../core/weather/hourly_forecast.dart';
import '../../settings/application/settings_providers.dart';
import '../application/route_weather_providers.dart';
import '../domain/route_weather.dart';
import 'route_weather_strip.dart';
import 'weather_info_sheet.dart';

/// The forecast along the followed route, stop by stop.
Future<void> showRouteWeather(BuildContext context) =>
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => const RouteWeatherSheet(),
    );

/// The icon for a WMO weather code.
IconData weatherIconOf(int? code) => switch (code ?? -1) {
  0 => Icons.wb_sunny_outlined,
  1 || 2 => Icons.wb_cloudy_outlined,
  3 => Icons.cloud_outlined,
  45 || 48 => Icons.blur_on,
  >= 51 && <= 57 => Icons.grain,
  >= 61 && <= 67 || >= 80 && <= 82 => Icons.umbrella_outlined,
  >= 71 && <= 77 || 85 || 86 => Icons.ac_unit,
  >= 95 => Icons.thunderstorm_outlined,
  _ => Icons.help_outline,
};

/// How the arrival times were made, for the sheet.
String paceText(RouteWeatherView view, UnitSystem units) {
  final mps = view.paceMps;
  final speed = mps == null
      ? ''
      : '${speedInUnits(mps * 3.6, units).round()} ${units.speedLabel}';
  return switch (view.paceSource) {
    RoutePaceSource.ride => 'Times from this ride\'s average ($speed)',
    RoutePaceSource.route => 'Times from the route\'s own plan',
    RoutePaceSource.usual => 'Times from your recent rides ($speed)',
    RoutePaceSource.assumed => 'Times at $speed',
  };
}

class RouteWeatherSheet extends ConsumerWidget {
  const RouteWeatherSheet({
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
    final view = ref.watch(routeWeatherProvider);
    final forecast = ref.watch(routeForecastProvider);
    final units = ref.watch(settingsProvider.select((s) => s.units));
    final departure = ref.watch(routeDepartureProvider);
    final theme = Theme.of(context);
    final small = theme.textTheme.bodySmall;
    final route = forecast.route;
    final caption = view == null ? null : routeWeatherCaption(view, units);
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.85,
        ),
        child: SingleChildScrollView(
          key: const Key('routeWeatherSheet'),
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Weather along the route',
                style: theme.textTheme.titleLarge,
              ),
              if (route != null)
                Text(route.name, style: theme.textTheme.titleSmall),
              const SizedBox(height: 8),
              if (view == null)
                const Text('Follow a route to see its weather.')
              else ...[
                Text(
                  caption ??
                      switch (forecast.status) {
                        RouteForecastStatus.offline =>
                          'No connection to Open-Meteo — trying again every '
                              '${RouteForecastController.retryAfter.inMinutes} '
                              'minutes',
                        _ => 'Loading…',
                      },
                  key: const Key('routeWeatherHeadline'),
                  style: theme.textTheme.titleMedium,
                ),
                if (view.planning) ...[
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: [
                      for (final c in DepartureChoice.values)
                        ChoiceChip(
                          key: Key('routeDeparture_${c.name}'),
                          label: Text(c.label),
                          selected:
                              (departure?.choice ?? DepartureChoice.now) == c,
                          onSelected: (_) => ref
                              .read(routeDepartureProvider.notifier)
                              .choose(c),
                        ),
                    ],
                  ),
                ],
                const SizedBox(height: 6),
                Text(
                  '${view.planning ? 'Leaving ${formatClock(view.start)} from '
                            '${view.fromMeters == 0 ? 'the start' : 'here'}. ' : ''}'
                  '${paceText(view, units)}.',
                  key: const Key('routeWeatherPace'),
                  style: small,
                ),
                const SizedBox(height: 4),
                for (final s in view.ahead) _StopRow(s, units: units),
              ],
              const SizedBox(height: 8),
              Text(
                'The route\'s points every 5 km (rounded to about 2 km) and '
                'their heights are sent to Open-Meteo — not your position. '
                'Updated every hour while the WEATHER tile or this sheet is '
                'on the screen and Radl is open.',
                style: small,
              ),
              ListTile(
                key: const Key('routeWeatherSourceLink'),
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.cloud_outlined),
                title: const Text('Weather data by Open-Meteo.com'),
                trailing: const Icon(Icons.open_in_new),
                onTap: () => unawaited(openSource()),
              ),
              ListTile(
                key: const Key('routeWeatherLicenceLink'),
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.copyright),
                title: const Text('Licence: CC BY 4.0'),
                trailing: const Icon(Icons.open_in_new),
                onTap: () => unawaited(openLicence()),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// One stop: how far and when, the sky, temperature, rain or snow, wind.
class _StopRow extends StatelessWidget {
  const _StopRow(this.s, {required this.units});

  final StopWeather s;
  final UnitSystem units;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final w = s.weather;
    final km = distanceInUnits(s.aheadMeters / 1000, units).round();
    final where = s.aheadMeters == 0 ? 'Here' : '$km ${units.distanceLabel}';
    return Padding(
      key: Key('routeWeatherRow_${s.stop.distanceMeters.round()}'),
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(
        children: [
          SizedBox(
            width: 64,
            child: Text(where, style: theme.textTheme.bodyMedium),
          ),
          SizedBox(
            width: 52,
            child: Text(formatClock(s.eta), style: theme.textTheme.bodySmall),
          ),
          if (w == null)
            Text('—', style: theme.textTheme.bodySmall)
          else ...[
            Icon(weatherIconOf(w.weatherCode), size: 20),
            const SizedBox(width: 8),
            SizedBox(
              width: 44,
              child: Text(
                '${formatTemperature(w.temperatureC, units)}'
                '${units.temperatureLabel}',
              ),
            ),
            Expanded(child: _Precip(w)),
            SizedBox(
              width: 18,
              height: 18,
              child: CustomPaint(
                painter: _ArrowPainter(w, s.stop.bearingDegrees),
              ),
            ),
            const SizedBox(width: 4),
            SizedBox(
              width: 34,
              child: Text(
                speedInUnits(w.windKmh, units).round().toString(),
                textAlign: TextAlign.right,
                style: theme.textTheme.bodySmall,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _Precip extends StatelessWidget {
  const _Precip(this.w);

  final WeatherAt w;

  @override
  Widget build(BuildContext context) {
    final mm = w.precipitationMm;
    final p = w.probabilityPercent;
    final parts = [
      if (mm >= 0.1)
        w.snowy && w.snowfallCm > 0
            ? '${w.snowfallCm.toStringAsFixed(1)} cm'
            : '${mm.toStringAsFixed(1)} mm',
      if (p != null && p >= 10) '$p %',
    ];
    return Text(
      parts.join(' · '),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        fontSize: 12,
        color: w.wet
            ? (w.snowy ? kRouteSnowColor : kRouteRainColor)
            : Colors.white54,
      ),
    );
  }
}

class _ArrowPainter extends CustomPainter {
  _ArrowPainter(this.w, this.bearing);

  final WeatherAt w;
  final double bearing;

  @override
  void paint(Canvas canvas, Size size) => paintWindArrow(
    canvas,
    size.center(Offset.zero),
    w,
    bearing,
    rightIsAhead: false,
  );

  @override
  bool shouldRepaint(_ArrowPainter old) => old.w != w || old.bearing != bearing;
}
