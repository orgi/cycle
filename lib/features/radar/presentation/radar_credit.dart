import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/radar/radar_palette.dart';
import '../../../core/services/external_url.dart';
import '../application/radar_providers.dart';

/// The licence of the OPERA radar composite (CC BY 4.0), which the credit
/// links to.
final Uri radarLicenceUri = Uri.parse(
  'https://creativecommons.org/licenses/by/4.0/',
);

Future<void> openRadarLicence() => openExternalUrl(radarLicenceUri);

/// While the rain radar is on: a small colour scale, the time of the radar
/// picture (amber once it's older than [RadarController.staleAfter]) or why
/// there's none, and the credit the radar's CC BY licence requires — next to
/// the OpenStreetMap credit, in the same style. Tapping it opens the licence.
class RadarCredit extends ConsumerStatefulWidget {
  const RadarCredit({super.key, this.onOpen = openRadarLicence});

  /// Called on tap. Injectable for tests.
  final Future<void> Function() onOpen;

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
    final frame = radar.frame;
    final now = ref.read(radarClockProvider)();
    final String label;
    var color = Colors.white70;
    if (frame != null) {
      final local = frame.time.toLocal();
      final hhmm =
          '${local.hour.toString().padLeft(2, '0')}:'
          '${local.minute.toString().padLeft(2, '0')}';
      final age = now.difference(frame.time);
      if (age > RadarController.staleAfter) {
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
          '$label. Rain radar © EUMETNET OPERA, CC BY 4.0. '
          'Opens the licence page.',
      excludeSemantics: true,
      child: GestureDetector(
        key: const Key('radarCredit'),
        onTap: () => unawaited(widget.onOpen()),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: Colors.black.withValues(alpha: 0.55),
            borderRadius: BorderRadius.circular(4),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (frame != null) ...[
                  const RadarScale(),
                  const SizedBox(width: 5),
                ],
                // On a narrow phone only the status gets shortened: the
                // credit itself is what the licence asks for.
                Flexible(
                  child: Text(
                    label,
                    key: const Key('radarCreditText'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 10, color: color),
                  ),
                ),
                const Text(
                  ' · © EUMETNET',
                  key: Key('radarCreditOwner'),
                  maxLines: 1,
                  softWrap: false,
                  style: TextStyle(fontSize: 10, color: Colors.white70),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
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
