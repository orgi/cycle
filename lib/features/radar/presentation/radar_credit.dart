import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/radar/radar_palette.dart';
import '../../../core/services/external_url.dart';
import '../../settings/application/settings_providers.dart';
import '../application/precip_providers.dart';
import '../../../core/radar/radar_frame.dart';
import '../application/radar_providers.dart';
import 'radar_info_sheet.dart';

/// The colour of a forecast's time, on the credit line and the forecast
/// bar: unlike the pictures' (white, amber when old), it isn't measured.
const Color kRadarForecastColor = Color(0xFF80D8FF);

/// The licence of both radar composites, DWD's and OPERA's (CC BY 4.0),
/// which the credit links to.
final Uri radarLicenceUri = Uri.parse(
  'https://creativecommons.org/licenses/by/4.0/',
);

Future<void> openRadarLicence() => openExternalUrl(radarLicenceUri);

/// DWD's terms for its data: CC BY 4.0 with a source note.
final Uri dwdTermsUri = Uri.parse(
  'https://www.dwd.de/EN/service/legal_notice/legal_notice_node.html',
);

Future<void> openDwdTerms() => openExternalUrl(dwdTermsUri);

/// While the rain radar is on: a small colour scale, the time of the radar
/// picture (amber once it's older than its [RadarProvider.staleAfter]) or
/// why there's none, and the credit the radars' CC BY licences require —
/// DWD's, and EUMETNET's while OPERA's picture is drawn beyond DWD's reach —
/// next to the OpenStreetMap credit, in the same style, plus Open-Meteo's
/// while the snow's data is in use. Tapping it opens [RadarInfoSheet] (legend, sources
/// with their links, what's sent).
class RadarCredit extends ConsumerStatefulWidget {
  const RadarCredit({super.key, this.onOpen = showRadarInfo});

  /// Called on tap. Injectable for tests.
  final Future<void> Function(BuildContext context) onOpen;

  @override
  ConsumerState<RadarCredit> createState() => _RadarCreditState();
}

class _RadarCreditState extends ConsumerState<RadarCredit> {
  Timer? _tick;

  @override
  void initState() {
    super.initState();
    // The picture's age changes while nothing else does.
    _tick = Timer.periodic(const Duration(seconds: 30), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final radar = ref.watch(radarControllerProvider);
    if (radar.status == RadarStatus.off) return const SizedBox.shrink();
    final snowData =
        ref.watch(settingsProvider.select((s) => s.radarSnow)) &&
        ref.watch(precipControllerProvider.select((p) => p.cells.isNotEmpty));
    final frame = radar.shown;
    final credits = radarCredits(radar, snowData: snowData);
    final now = ref.read(radarClockProvider)();
    final String label;
    var color = Colors.white70;
    if (frame != null) {
      final local = frame.time.toLocal();
      final hhmm =
          '${local.hour.toString().padLeft(2, '0')}:'
          '${local.minute.toString().padLeft(2, '0')}';
      final age = now.difference(frame.time);
      if (frame.isForecast) {
        // Not "Radar": it isn't measured.
        label = 'Forecast $hhmm';
        color = kRadarForecastColor;
      } else if (age > frame.provider.staleAfter) {
        label = 'Radar $hhmm (${age.inMinutes} min)';
        color = Colors.amberAccent;
      } else {
        label = 'Radar $hhmm';
      }
    } else {
      label = switch (radar.status) {
        RadarStatus.offline => 'Radar offline',
        RadarStatus.unavailable => 'No radar data',
        _ => 'Radar …',
      };
    }
    return Semantics(
      link: true,
      label:
          '$label. Rain radar ${[
            for (final p in radarOwners(radar))
              p == RadarProvider.dwd ? '© DWD' : '© EUMETNET OPERA',
          ].join(' and ')}, CC BY 4.0.'
          '${snowData ? ' Rain or snow by Open-Meteo, CC BY 4.0.' : ''} '
          'Opens the legend and sources.',
      excludeSemantics: true,
      child: GestureDetector(
        key: const Key('radarCredit'),
        onTap: () => unawaited(widget.onOpen(context)),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: Colors.black.withValues(alpha: 0.55),
            borderRadius: BorderRadius.circular(4),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            child: LayoutBuilder(
              builder: (context, constraints) => Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // On a narrow phone the status is shortened, and the scale
                  // left out: the credits are what the licences ask for.
                  if (frame != null &&
                      constraints.maxWidth >=
                          _creditWidth(context, credits) + _scaleRoom)
                    const Padding(
                      padding: EdgeInsets.only(right: 5),
                      child: RadarScale(),
                    ),
                  Flexible(
                    child: Text(
                      label,
                      key: const Key('radarCreditText'),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 10, color: color),
                    ),
                  ),
                  // Never cut: smaller type if even the whole line is too
                  // narrow for them.
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: constraints.maxWidth.isFinite
                          ? constraints.maxWidth
                          : double.infinity,
                    ),
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          for (final (key, text) in credits)
                            Text(
                              text,
                              key: Key(key),
                              maxLines: 1,
                              softWrap: false,
                              style: const TextStyle(
                                fontSize: 10,
                                color: Colors.white70,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The scale and its gap, and a little room for the status beside them.
const double _scaleRoom = 30 + 5 + 24;

/// The credits on the radar's line, keyed for tests: the radars whose
/// pictures are drawn (DWD's while there's none — it's the radar's source),
/// then Open-Meteo's while the snow's data is in use.
List<(String, String)> radarCredits(
  RadarState radar, {
  required bool snowData,
}) => [
  for (final p in radarOwners(radar))
    (
      p == RadarProvider.dwd ? 'radarCreditOwner' : 'radarCreditOpera',
      ' · © ${p.owner}',
    ),
  if (snowData) ('radarCreditWeather', ' · Open-Meteo'),
];

/// The radars whose pictures are drawn, DWD's first; DWD alone while
/// there's none.
List<RadarProvider> radarOwners(RadarState radar) {
  final drawn = {for (final f in radar.drawn) f.provider};
  return [
    for (final p in RadarProvider.values)
      if (drawn.contains(p) || (drawn.isEmpty && p == RadarProvider.dwd)) p,
  ];
}

/// How wide the credits are drawn.
double _creditWidth(BuildContext context, List<(String, String)> credits) {
  final painter = TextPainter(
    text: TextSpan(
      text: credits.map((c) => c.$2).join(),
      style: DefaultTextStyle.of(context).style.merge(
        const TextStyle(fontSize: 10),
      ),
    ),
    textDirection: TextDirection.ltr,
    textScaler: MediaQuery.textScalerOf(context),
    maxLines: 1,
  )..layout();
  final width = painter.width;
  painter.dispose();
  return width;
}

/// The radar's classes from light to heavy rain, as a small bar of flat
/// bands (like the radar, no blending between them).
class RadarScale extends StatelessWidget {
  const RadarScale({super.key});

  @override
  Widget build(BuildContext context) {
    final n = kRadarClasses.length;
    return Container(
      width: 30,
      height: 6,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(2),
        gradient: LinearGradient(
          colors: [
            for (final (_, rgb) in kRadarClasses) ...[
              Color(rgb | 0xFF000000),
              Color(rgb | 0xFF000000),
            ],
          ],
          stops: [
            for (var i = 0; i < n; i++) ...[i / n, (i + 1) / n],
          ],
        ),
      ),
    );
  }
}
