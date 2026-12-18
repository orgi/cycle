import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/motion/motion_sample.dart';
import '../../../core/motion/mount_calibration.dart';
import '../../../core/utils/format.dart';
import '../../settings/application/bike_profile_providers.dart';
import '../application/motion_providers.dart';

/// The bike settings' row for the mount calibration: whether the phone's
/// motion sensors give this bike's gradient, opening the calibration.
class MountCalibrationTile extends ConsumerWidget {
  const MountCalibrationTile({super.key, required this.bikeId});

  final String bikeId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = ref.watch(mountCalibrationsProvider.select((m) => m[bikeId]));
    return ListTile(
      title: const Text('Gradient from the phone'),
      subtitle: Text(
        c == null
            ? 'Not set up: the gradient comes from the GPS heights (or a '
                  'followed route). Two readings in the mount make it more exact.'
            : 'Set up: the phone\'s motion sensors give the gradient '
                  '(${mountZeroText(c)})',
      ),
      trailing: const Icon(Icons.chevron_right),
      onTap: () => context.push('/bike-profiles/$bikeId/mount'),
    );
  }
}

/// "zero +0.6 % ± 0.3 %, learned on rides" / "zero not learned yet".
String mountZeroText(MountCalibration c) {
  String pc(double sine) => (sine * 100).abs().toStringAsFixed(1);
  if (c.offsetSigma >= kMountOffsetSigma && c.offset == 0) {
    return 'its zero is checked against the GPS heights on rides';
  }
  final sign = c.offset < 0 ? '−' : '+';
  return 'zero $sign${pc(c.offset)} % ± ${pc(c.offsetSigma)} %, '
      'learned on rides';
}

enum _Step { start, turn, done }

/// Calibrates how the phone sits in [bikeId]'s mount: a still reading, the
/// bike turned round, another (`MountCalibration.fromReadings`). Turning it
/// cancels the floor's slope, so any floor will do.
/// `/bike-profiles/:id/mount`.
class MountCalibrationScreen extends ConsumerStatefulWidget {
  const MountCalibrationScreen({super.key, required this.bikeId});

  final String bikeId;

  /// How long to wait for the sensors' first sample before saying there
  /// are none.
  static Duration noSensorsAfter = const Duration(seconds: 5);

  @override
  ConsumerState<MountCalibrationScreen> createState() =>
      _MountCalibrationScreenState();
}

class _MountCalibrationScreenState
    extends ConsumerState<MountCalibrationScreen> {
  StreamSubscription<MotionSample>? _subscription;
  Timer? _noSensors;
  final _reading = StillReading();
  _Step _step = _Step.start;
  bool _measuring = false;
  bool _gotSample = false;
  Vec3? _first;
  String? _error;

  @override
  void dispose() {
    _subscription?.cancel();
    _noSensors?.cancel();
    super.dispose();
  }

  void _measure() {
    _reading.reset();
    setState(() {
      _measuring = true;
      _error = null;
    });
    _subscription ??= ref
        .read(motionServiceProvider)
        .samples()
        .listen(
          _onSample,
          onError: (Object _) => _fail(
            'This phone\'s motion sensors give no readings, so the '
            'gradient stays the GPS\'s.',
          ),
        );
    if (!_gotSample) {
      _noSensors?.cancel();
      _noSensors = Timer(MountCalibrationScreen.noSensorsAfter, () {
        if (!_gotSample) {
          _fail(
            'No readings from the phone\'s motion sensors: the gradient '
            'stays the GPS\'s.',
          );
        }
      });
    }
  }

  void _fail(String message) {
    if (!mounted) return;
    setState(() {
      _measuring = false;
      _error = message;
    });
  }

  Future<void> _onSample(MotionSample s) async {
    _gotSample = true;
    _noSensors?.cancel();
    if (!_measuring || !mounted) return;
    final r = _reading.add(s);
    if (r == null) {
      setState(() {}); // the progress
      return;
    }
    if (_step == _Step.start) {
      setState(() {
        _first = r;
        _step = _Step.turn;
        _measuring = false;
      });
      return;
    }
    try {
      final c = MountCalibration.fromReadings(_first!, r, at: DateTime.now());
      await ref
          .read(mountCalibrationsProvider.notifier)
          .calibrate(widget.bikeId, c);
      if (!mounted) return;
      setState(() {
        _step = _Step.done;
        _measuring = false;
      });
    } on MountCalibrationError catch (e) {
      setState(() {
        _measuring = false;
        _step = _Step.start;
        _first = null;
        _error = '${e.message} Start again.';
      });
    }
  }

  void _startAgain() {
    _reading.reset();
    setState(() {
      _step = _Step.start;
      _first = null;
      _measuring = false;
      _error = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final bike = ref.watch(
      bikeProfilesProvider.select(
        (b) => b.profiles.where((p) => p.id == widget.bikeId).firstOrNull?.name,
      ),
    );
    final current = ref.watch(
      mountCalibrationsProvider.select((m) => m[widget.bikeId]),
    );
    final turning = _step == _Step.turn;
    final instruction = switch (_step) {
      _Step.done => null,
      _ when turning =>
        '2. Now turn the bike round, so the front wheel stands where the '
            'rear one stood and the rear where the front was. Upright again, '
            'handlebars straight, the phone untouched in its mount — then '
            'measure again.',
      _ =>
        '1. Put the phone in its mount as you ride with it. Stand the bike '
            'on its wheels, upright, handlebars straight; hold it by the saddle '
            'or the stem, not the phone. Then measure: it takes 3 seconds of '
            'standing still. The floor needn\'t be level — turning the bike '
            'round cancels its slope.',
    };
    return Scaffold(
      appBar: AppBar(
        title: Text(
          'Gradient from the phone${bike == null ? '' : ' · $bike'}',
          overflow: TextOverflow.ellipsis,
        ),
      ),
      body: ListView(
        key: const Key('mountCalibrationScreen'),
        padding: const EdgeInsets.all(16),
        children: [
          Text(
            'The phone\'s motion sensors feel the slope directly, like a '
            'spirit level: the gradient (GRADE, POWER, the ride\'s power) '
            'then follows the road at once, without the GPS heights\' noise. '
            'They need to know how the phone sits in its mount on this bike.',
            style: theme.textTheme.bodyMedium,
          ),
          const SizedBox(height: 16),
          if (instruction != null)
            Text(
              instruction,
              key: const Key('mountInstruction'),
              style: theme.textTheme.titleMedium,
            ),
          if (_step == _Step.done && current != null)
            Text(
              'Done. The phone leans back '
              '${current.tiltDegrees.round()}°; the floor sloped '
              '${current.floorSlopePercent.abs().toStringAsFixed(1)} %. Its '
              'zero is checked against the GPS heights on every ride and '
              'remembered for this bike.',
              key: const Key('mountResult'),
              style: theme.textTheme.titleMedium,
            ),
          const SizedBox(height: 16),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Text(
                _error!,
                key: const Key('mountError'),
                style: TextStyle(color: theme.colorScheme.error),
              ),
            ),
          if (_step != _Step.done)
            // A Wrap: on a narrow phone the progress goes below the button.
            Wrap(
              spacing: 16,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                FilledButton.icon(
                  key: const Key('mountMeasure'),
                  onPressed: _measuring ? null : _measure,
                  icon: const Icon(Icons.straighten),
                  label: Text(turning ? 'Measure again' : 'Measure'),
                ),
                if (_measuring)
                  Text(
                    'Hold still… ${_reading.progress} of ${_reading.needed} s',
                    key: const Key('mountProgress'),
                  ),
              ],
            ),
          if (turning || _step == _Step.done)
            TextButton(
              key: const Key('mountStartAgain'),
              onPressed: _startAgain,
              child: const Text('Start again'),
            ),
          if (current != null) ...[
            const Divider(height: 32),
            Text(
              'Set up ${formatDate(current.at.toLocal())}: '
              '${mountZeroText(current)}.',
              key: const Key('mountCurrent'),
              style: theme.textTheme.bodySmall,
            ),
            TextButton.icon(
              key: const Key('mountRemove'),
              onPressed: () {
                ref
                    .read(mountCalibrationsProvider.notifier)
                    .remove(widget.bikeId);
                _startAgain();
              },
              icon: const Icon(Icons.delete_outline),
              label: const Text('Remove: the gradient from the GPS again'),
            ),
          ],
          const SizedBox(height: 16),
          Text(
            'Nothing of this leaves the phone. Without a gyroscope (some '
            'older phones) it works from the accelerometer alone, a little '
            'slower to follow. Taken out of the mount, the phone is noticed '
            'and the GPS gradient is used until it\'s back.',
            style: theme.textTheme.bodySmall,
          ),
        ],
      ),
    );
  }
}
