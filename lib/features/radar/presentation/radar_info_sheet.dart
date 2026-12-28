import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/radar/radar_palette.dart';
import '../../../core/radar/radar_raster.dart';
import '../../../core/services/external_url.dart';
import '../../../core/utils/format.dart';
import '../../settings/application/settings_providers.dart';
import '../../weather/presentation/weather_info_sheet.dart';
import '../application/precip_providers.dart';
import '../application/radar_providers.dart';
import 'radar_credit.dart';

/// What the rain radar shows — its colours, the snow marks — where it comes
/// from (with the credits and links both CC BY licences ask for) and what
/// Radl sends for it. Opened from the radar's credit on the map.
Future<void> showRadarInfo(BuildContext context) => showModalBottomSheet<void>(
  context: context,
  builder: (_) => const RadarInfoSheet(),
);

class RadarInfoSheet extends ConsumerWidget {
  const RadarInfoSheet({
    super.key,
    this.openDwdSource = openDwdTerms,
    this.openRadarSource = openRadarLicence,
    this.openWeatherSource = openOpenMeteo,
  });

  /// Called by the links. Injectable for tests.
  final Future<void> Function() openDwdSource;
  final Future<void> Function() openRadarSource;
  final Future<void> Function() openWeatherSource;

  static Future<void> _openWeatherLicence() =>
      openExternalUrl(openMeteoLicenceUri);

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final radar = ref.watch(radarControllerProvider);
    final snow = ref.watch(settingsProvider.select((s) => s.radarSnow));
    final precip = snow ? ref.watch(precipControllerProvider) : null;
    final theme = Theme.of(context);
    final frame = radar.shown;
    final headline = frame != null && frame.isForecast
        ? 'Forecast for ${formatClock(frame.time)}, from the picture of '
              '${formatClock(frame.issued!)}'
        : frame != null
        ? 'Picture of ${formatClock(frame.time)}'
              '${radar.status == RadarStatus.offline ? ' (no connection now)' : ''}'
        : switch (radar.status) {
            RadarStatus.offline => 'No connection to the radar server',
            RadarStatus.unavailable => 'No recent radar picture',
            _ => 'Loading…',
          };
    return SafeArea(
      child: SingleChildScrollView(
        key: const Key('radarInfoSheet'),
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Rain radar', style: theme.textTheme.titleLarge),
            const SizedBox(height: 8),
            Text(
              headline,
              key: const Key('radarInfoHeadline'),
              style: theme.textTheme.titleMedium,
            ),
            const SizedBox(height: 12),
            const RadarLegend(),
            if (snow) ...[
              const SizedBox(height: 12),
              Row(
                children: [
                  const RadarMarkGlyph(kRadarMarkSnow),
                  const SizedBox(width: 6),
                  const Text('Snow'),
                  const SizedBox(width: 20),
                  const RadarMarkGlyph(kRadarMarkSnow),
                  const RadarMarkGlyph(kRadarMarkDrop),
                  const SizedBox(width: 6),
                  const Text('Sleet'),
                ],
              ),
              const SizedBox(height: 4),
              Text(
                'Where it snows, the colours are the snow\'s water: 1 mm/h is '
                'roughly 1 cm of fresh snow an hour.',
                style: theme.textTheme.bodySmall,
              ),
            ],
            const SizedBox(height: 12),
            Text(
              'The rain or snow reaching the ground, as DWD\'s radars '
              'measured it: Germany and ~150 km around, new every 5 minutes, '
              '5-10 minutes after the time shown. Beyond that, the '
              'European radars\' picture (EUMETNET OPERA): every 15 minutes, '
              'about 12 minutes after. Only while Radl is open, and only the '
              'radar tiles of the area shown are downloaded (DWD\'s ~250 km, '
              'OPERA\'s ~1000 km across); your position isn\'t sent. '
              'DWD\'s forecast moves its newest picture on for 2 hours, '
              'every 5 minutes (only where DWD\'s radars reach; up to ~3 MB '
              'when played through in widespread rain).'
              '${snow ? ' Rain or snow comes from a weather model for the '
                        '~5 km grid cells where the radar sees precipitation: '
                        'only those cells\' centres are sent, every '
                        '${PrecipController.refreshEvery.inMinutes} minutes at '
                        'most.${precip?.failing ?? false ? ' (No connection to '
                                  'Open-Meteo now.)' : ''}' : ''}',
              style: theme.textTheme.bodySmall,
            ),
            // Only DWD's picture has a forecast.
            if ((radar.frame?.provider.forecastRange ?? Duration.zero) >
                    Duration.zero &&
                radar.forecastMinutes == null)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  key: const Key('radarShowForecast'),
                  icon: const Icon(Icons.update),
                  label: const Text('Show the forecast (2 hours)'),
                  onPressed: () {
                    ref.read(radarControllerProvider.notifier).openForecast();
                    Navigator.of(context).maybePop();
                  },
                ),
              ),
            const SizedBox(height: 4),
            ListTile(
              key: const Key('radarDwdLink'),
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.umbrella_outlined),
              title: const Text('Radar: Deutscher Wetterdienst (DWD)'),
              subtitle: const Text(
                'Licence: CC BY 4.0 — smoothed and recoloured',
              ),
              trailing: const Icon(Icons.open_in_new),
              onTap: () => unawaited(openDwdSource()),
            ),
            ListTile(
              key: const Key('radarLicenceLink'),
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.public),
              title: const Text('Beyond DWD\'s radars: © EUMETNET OPERA'),
              subtitle: const Text(
                'Licence: CC BY 4.0 — reprojected and recoloured',
              ),
              trailing: const Icon(Icons.open_in_new),
              onTap: () => unawaited(openRadarSource()),
            ),
            if (snow) ...[
              ListTile(
                key: const Key('radarOpenMeteoLink'),
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.ac_unit),
                title: const Text(
                  'Rain or snow: weather data by Open-Meteo.com',
                ),
                trailing: const Icon(Icons.open_in_new),
                onTap: () => unawaited(openWeatherSource()),
              ),
              ListTile(
                key: const Key('radarOpenMeteoLicenceLink'),
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.copyright),
                title: const Text('Licence: CC BY 4.0'),
                trailing: const Icon(Icons.open_in_new),
                onTap: () => unawaited(_openWeatherLicence()),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// The radar's classes as a bar, with a few of their rates under it.
class RadarLegend extends StatelessWidget {
  const RadarLegend({super.key});

  /// The classes labelled under the bar.
  static const _labelled = {0, 3, 6, 9, 11, 14};

  @override
  Widget build(BuildContext context) {
    final small = Theme.of(context).textTheme.labelSmall;
    String label(double rate) =>
        rate < 1 ? rate.toString() : rate.toStringAsFixed(0);
    return Column(
      key: const Key('radarLegend'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            for (final (_, rgb) in kRadarClasses)
              Expanded(
                child: Container(height: 12, color: Color(rgb | 0xFF000000)),
              ),
          ],
        ),
        const SizedBox(height: 2),
        Row(
          children: [
            for (var k = 0; k < kRadarClasses.length; k++)
              Expanded(
                child: _labelled.contains(k)
                    ? Text(
                        label(kRadarClasses[k].$1),
                        style: small,
                        softWrap: false,
                        overflow: TextOverflow.visible,
                      )
                    : const SizedBox.shrink(),
              ),
          ],
        ),
        Text('mm/h', style: small),
      ],
    );
  }
}

/// One of the radar's snow marks, drawn like on the map (on a dark ground).
class RadarMarkGlyph extends StatelessWidget {
  const RadarMarkGlyph(this.kind, {super.key});

  final int kind;

  @override
  Widget build(BuildContext context) => Container(
    width: 16,
    height: 16,
    decoration: BoxDecoration(
      color: Color(kRadarClasses[3].$2 | 0xFF000000),
      borderRadius: BorderRadius.circular(3),
    ),
    child: CustomPaint(painter: _GlyphPainter(kind)),
  );
}

class _GlyphPainter extends CustomPainter {
  _GlyphPainter(this.kind);

  final int kind;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    final paint = Paint()
      ..color = Colors.white
      ..strokeWidth = 1.4
      ..strokeCap = StrokeCap.round;
    if (kind == kRadarMarkDrop) {
      canvas.drawCircle(c, 1.8, paint);
      return;
    }
    for (final (dx, dy) in const [(0.0, 4.0), (3.46, 2.0), (3.46, -2.0)]) {
      canvas.drawLine(c - Offset(dx, dy), c + Offset(dx, dy), paint);
    }
  }

  @override
  bool shouldRepaint(_GlyphPainter old) => old.kind != kind;
}
