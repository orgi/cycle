import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../application/radar_providers.dart';
import 'radar_credit.dart';

/// The rain forecast's time line over the home map, while it's open (the
/// layers menu's "Rain forecast", or the radar sheet): play/pause, a slider
/// from DWD's picture to 2 hours ahead in 5-minute steps, the time shown,
/// and close. The map shows DWD's forecast for that time
/// ([RadarController.showForecast]).
///
/// Playing steps every [playStep], but waits (up to a few steps) for the
/// next forecast's tiles, so it doesn't run ahead into blank pictures; it
/// loads all of them in order first ([RadarController.preloadForecast]).
/// At 2 hours it holds a moment, then starts again from the picture.
class RadarForecastBar extends ConsumerStatefulWidget {
  const RadarForecastBar({
    super.key,
    this.playStep = const Duration(milliseconds: 700),
  });

  final Duration playStep;

  @override
  ConsumerState<RadarForecastBar> createState() => _RadarForecastBarState();
}

class _RadarForecastBarState extends ConsumerState<RadarForecastBar> {
  Timer? _timer;
  int _waited = 0;

  /// Steps waited for the next forecast's tiles before going on anyway, and
  /// at the end before starting again.
  static const _maxWait = 6, _holdAtEnd = 2;

  bool get _playing => _timer != null;

  RadarController get _controller =>
      ref.read(radarControllerProvider.notifier);

  void _play() {
    _waited = 0;
    final range = RadarController.forecastRangeMinutes;
    if ((ref.read(radarControllerProvider).forecastMinutes ?? 0) >= range) {
      _controller.showForecast(0);
    }
    unawaited(_controller.preloadForecast());
    _timer = Timer.periodic(widget.playStep, (_) => _tick());
    setState(() {});
  }

  void _pause() {
    _timer?.cancel();
    _timer = null;
    if (mounted) setState(() {});
  }

  void _tick() {
    if (!mounted) return;
    final minutes = ref.read(radarControllerProvider).forecastMinutes ?? 0;
    if (minutes >= RadarController.forecastRangeMinutes) {
      if (++_waited < _holdAtEnd) return;
      _waited = 0;
      _controller.showForecast(0);
      return;
    }
    final next = minutes + RadarController.forecastStepMinutes;
    if (!_controller.forecastReady(next) && ++_waited < _maxWait) return;
    _waited = 0;
    _controller.showForecast(next);
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final radar = ref.watch(radarControllerProvider);
    final minutes = radar.forecastMinutes ?? 0;
    final base = radar.frame;
    final range = RadarController.forecastRangeMinutes;
    String hhmm(DateTime t) {
      final l = t.toLocal();
      return '${l.hour.toString().padLeft(2, '0')}:'
          '${l.minute.toString().padLeft(2, '0')}';
    }

    final (top, bottom) = base == null
        ? ('No forecast', 'no DWD radar')
        : minutes == 0
        ? ('Radar', hhmm(base.time))
        : ('+$minutes min', hhmm(base.time.add(Duration(minutes: minutes))));
    final colour = minutes == 0 ? Colors.white : kRadarForecastColor;
    return Material(
      key: const Key('radarForecastBar'),
      color: Colors.black.withValues(alpha: 0.8),
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
        child: Row(
          children: [
            IconButton(
              key: const Key('radarForecastPlay'),
              tooltip: _playing ? 'Pause' : 'Play the forecast',
              color: Colors.white,
              icon: Icon(_playing ? Icons.pause : Icons.play_arrow),
              onPressed: base == null ? null : (_playing ? _pause : _play),
            ),
            Expanded(
              child: Slider(
                key: const Key('radarForecastSlider'),
                value: minutes.clamp(0, range).toDouble(),
                max: range.toDouble(),
                divisions: range ~/ RadarController.forecastStepMinutes,
                activeColor: kRadarForecastColor,
                inactiveColor: Colors.white24,
                onChanged: base == null
                    ? null
                    : (v) {
                        _pause();
                        _controller.showForecast(v.round());
                      },
              ),
            ),
            SizedBox(
              width: 64,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Text(
                      top,
                      key: const Key('radarForecastOffset'),
                      maxLines: 1,
                      style: TextStyle(
                        color: colour,
                        fontWeight: FontWeight.w600,
                        fontSize: 13,
                      ),
                    ),
                  ),
                  FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Text(
                      bottom,
                      key: const Key('radarForecastTime'),
                      maxLines: 1,
                      style: const TextStyle(
                        color: Colors.white70,
                        fontSize: 12,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            IconButton(
              key: const Key('radarForecastClose'),
              tooltip: 'Close the forecast',
              color: Colors.white70,
              icon: const Icon(Icons.close),
              onPressed: () {
                _pause();
                _controller.closeForecast();
              },
            ),
          ],
        ),
      ),
    );
  }
}
