import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/metrics/power_estimate.dart';
import '../../../core/utils/format.dart';
import '../../dashboard/application/ride_providers.dart';
import '../../sensors/application/sensor_providers.dart';
import '../../settings/application/bike_profile_providers.dart';
import '../../settings/application/settings_providers.dart';
import '../../weather/application/weather_providers.dart';
import '../../weather/presentation/weather_info_sheet.dart';
import '../../wheels/application/wheel_providers.dart';
import '../application/power_providers.dart';
import 'power_dialogs.dart';

/// What the POWER tile's estimate is made of: where the watts go, what it
/// was worked out from (with the weights to change), and how rough it is.
Future<void> showPowerInfo(BuildContext context) => showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) => const PowerInfoSheet(),
    );

class PowerInfoSheet extends ConsumerWidget {
  const PowerInfoSheet({super.key, this.openSource = openOpenMeteo});

  /// Called by the weather's credit. Injectable for tests.
  final Future<void> Function() openSource;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final e = ref.watch(livePowerProvider);
    final metered = ref.watch(
        sensorSnapshotProvider.select((s) => s.value?.power?.round()));
    final settings = ref.watch(settingsProvider);
    final units = settings.units;
    final bike = ref.watch(activeBikeSetupProvider);
    final bikeId = ref.watch(bikeProfilesProvider.select((b) => b.activeId));
    final recording = ref.watch(recordingProvider);
    final wind = ref.watch(currentWeatherProvider.select((w) => w.current?.windKmh));

    String speed(double kmh) =>
        '${speedInUnits(kmh, units).round()} ${units.speedLabel}';
    String watts(double w) => '${w < -0.5 ? '−' : ''}${w.abs().round()} W';

    final moving = e != null && e.inputs.speedMps >= kPowerMovingMps;
    final headline = e == null
        ? 'Waiting for a speed'
        : moving
            ? '~${(e.watts / 5).round() * 5} W'
            : 'Standing: 0 W';

    final inputs = e?.inputs;
    final grade = inputs?.gradePercent;
    final headwind = inputs?.headwindMps;
    final gradeText = grade == null
        ? 'gradient not known (counted as flat${recording ? '' : ' — the GPS '
            'gradient needs a ride'})'
        : 'gradient ${grade.round()} % '
            '(${switch (inputs?.gradeSource) {
              GradeSource.motion => 'from the phone\'s motion sensors',
              GradeSource.route => 'the route\'s',
              _ => 'from the GPS',
            }})';
    final windText = headwind == null
        ? (wind == null
            ? 'Still air (no wind data)'
            : 'Still air (the wind counts once you ride)')
        : headwind.abs() < 0.5
            ? 'The wind is across: hardly any of it along the way'
            : headwind > 0
                ? '${speed(headwind * 3.6)} of wind against you at your '
                    'height'
                : '${speed(-headwind * 3.6)} of wind behind you at your '
                    'height';

    return SafeArea(
      child: SingleChildScrollView(
        child: Padding(
          key: const Key('powerInfoSheet'),
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Power (estimated)', style: theme.textTheme.titleLarge),
              const SizedBox(height: 8),
              Text(headline,
                  key: const Key('powerHeadline'),
                  style: theme.textTheme.headlineSmall),
              if (metered != null)
                Text('Your power meter: $metered W',
                    key: const Key('powerMetered'),
                    style: theme.textTheme.titleMedium),
              if (moving) ...[
                const SizedBox(height: 8),
                _Part('Climbing', watts(e.parts.climbW),
                    key: const Key('powerPart_climb')),
                _Part('Air', watts(e.parts.airW),
                    key: const Key('powerPart_air')),
                _Part('Rolling', watts(e.parts.rollingW),
                    key: const Key('powerPart_rolling')),
                _Part('Speeding up', watts(e.parts.accelerationW),
                    key: const Key('powerPart_acceleration')),
                _Part('Chain and gears',
                    watts(e.watts - e.parts.wheelW.clamp(0, double.infinity)),
                    key: const Key('powerPart_drivetrain')),
              ],
              const SizedBox(height: 8),
              if (inputs != null)
                Text(
                  '${speed(inputs.speedMps * 3.6)}, $gradeText. $windText.',
                  key: const Key('powerInputs'),
                  style: theme.textTheme.bodyMedium,
                ),
              const SizedBox(height: 4),
              ListTile(
                key: const Key('powerRiderWeight'),
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.person_outline),
                title: Text(
                    'You: ${formatWeight(settings.riderWeightKg, units)}'),
                subtitle: const Text('With clothes and what you carry'),
                trailing: const Icon(Icons.edit_outlined),
                onTap: () => unawaited(editRiderWeight(context, ref)),
              ),
              ListTile(
                key: const Key('powerBike'),
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.pedal_bike),
                title: Text('Bike: ${bike.settings.kind.label}, '
                    '${bikeTyresText(bike)}, '
                    '${formatWeight(bike.bikeWeightKg, units)}'
                    '${bike.weightTypical ? ' (typical)' : ''}'),
                subtitle: Text(
                    'Drag area ${bike.cdaM2.toStringAsFixed(2)} m², '
                    'rolling resistance ${bike.crr.toStringAsFixed(4)}'
                    '${inputs == null ? '' : ', air '
                        '${inputs.densityKgM3.toStringAsFixed(2)} kg/m³'}'),
                trailing: const Icon(Icons.chevron_right),
                onTap: bikeId == null
                    ? null
                    : () {
                        Navigator.pop(context);
                        context.push('/bike-profiles/$bikeId');
                      },
              ),
              Text(
                'A rough estimate, give or take 20 % or more: the GPS '
                'gradient is often a percent off (about 60 W at 25 km/h), the '
                'wind near the road is taken as '
                '${(kWindAtRider * 100).round()} % of the weather model\'s '
                'wind 10 m up, and drag area and rolling resistance are '
                'typical values for the kind of bike and tyres, not yours '
                'measured. Averaged '
                'over the last few seconds. Nothing is sent for it beyond '
                'the TEMP and WIND tiles\' weather request.',
                style: theme.textTheme.bodySmall,
              ),
              ListTile(
                key: const Key('powerOpenMeteoLink'),
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.air),
                title: const Text('Wind by Open-Meteo.com (CC BY 4.0)'),
                trailing: const Icon(Icons.open_in_new),
                onTap: () => unawaited(openSource()),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Part extends StatelessWidget {
  const _Part(this.label, this.value, {super.key});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 1),
        child: Row(
          children: [
            Expanded(child: Text(label)),
            Text(value,
                style: const TextStyle(
                    fontFeatures: [FontFeature.tabularFigures()])),
          ],
        ),
      );
}
