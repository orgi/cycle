import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../core/db/database.dart';
import '../../../../core/metrics/ride_power.dart';
import '../../../../core/models/bike_setup.dart';
import '../../../dashboard/presentation/widgets/metric_tile.dart';
import '../../../motion/application/motion_providers.dart';
import '../../../power/presentation/power_dialogs.dart';
import '../../../settings/application/settings_providers.dart';
import '../../../weather/application/ride_weather_providers.dart';
import '../../../wheels/application/wheel_providers.dart';
import 'stat_grid.dart';

/// The ride's estimated power on its Stats tab: the average while moving and
/// the best efforts, the work and food energy, what it went into, and what
/// it was made from (the ride's bike, the rider's weight, the ride's wind if
/// it has its weather, the phone's motion sensors where it was in a
/// calibrated mount). A power meter's own average and maximum are in the
/// tab's grid above.
class RidePowerCard extends ConsumerStatefulWidget {
  const RidePowerCard({super.key, required this.track, required this.points});

  final Track track;
  final List<TrackPoint> points;

  @override
  ConsumerState<RidePowerCard> createState() => _RidePowerCardState();
}

class _RidePowerCardState extends ConsumerState<RidePowerCard> {
  // The estimate takes a moment on a long ride: made again only when what
  // it's made from changes.
  List<TrackPoint>? _points;
  Object? _inputs;
  RidePower? _power;

  @override
  Widget build(BuildContext context) {
    final weather =
        ref.watch(rideWeatherProvider(widget.track.id)).value?.weather;
    final settings = ref.watch(settingsProvider);
    // The bike as it was: with the wheels on it when the ride ended.
    final bike = ref.watch(bikeSetupLookupProvider)(
        widget.track.bikeProfileId,
        at: widget.track.endedAt ?? widget.track.startedAt);
    final rider = settings.riderWeightKg;
    // The zero error the bike's mount had learned, if calibrated before
    // this ride (a later calibration's axes aren't the ones it recorded on).
    final mount = ref.watch(mountCalibrationsProvider
        .select((m) => m[widget.track.bikeProfileId]));
    final prior = mount != null && !mount.at.isAfter(widget.track.startedAt)
        ? (offset: mount.offset, sigma: mount.offsetSigma)
        : null;
    final inputs =
        (weather, rider, bike.cdaM2, bike.crr, bike.bikeWeightKg, prior);
    if (!identical(_points, widget.points) || inputs != _inputs) {
      _points = widget.points;
      _inputs = inputs;
      final forward = widget.points.any((p) => p.motionForward != null)
          ? [for (final p in widget.points) p.motionForward]
          : null;
      _power = ridePowerOf(
        rideSamplesOf(widget.points),
        massKg: rider + bike.bikeWeightKg,
        cdaM2: bike.cdaM2,
        crr: bike.crr,
        weather: weather,
        motionForward: forward,
        motionPrior: prior,
      );
    }
    final power = _power;
    if (power == null) return const SizedBox.shrink();
    if (!power.plausible) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 8),
        child: Text(
          'No power estimate: this was faster than anyone pedals — a car or '
          'a train?',
          key: Key('ridePowerImplausible'),
          style: TextStyle(color: Colors.white38),
        ),
      );
    }
    return RidePowerView(
      power: power,
      riderKg: rider,
      bike: bike,
      weightText: (kg) => formatWeight(kg, settings.units),
    );
  }
}

/// [RidePowerCard]'s content: the estimate's numbers as tiles like the
/// Stats tab's others — average and best efforts, then work and food
/// energy with why the two come out alike — then what the work went into
/// and what it was made from.
class RidePowerView extends StatelessWidget {
  const RidePowerView({
    super.key,
    required this.power,
    required this.riderKg,
    required this.bike,
    required this.weightText,
  });

  final RidePower power;
  final double riderKg;

  /// The ride's bike with the wheels it was ridden on.
  final BikeSetup bike;
  final String Function(double kg) weightText;

  @override
  Widget build(BuildContext context) {
    final p = power;
    const small = TextStyle(color: Colors.white38, fontSize: 12);
    String pc(double share) => '${(share * 100).round()} %';
    String watts(double w) => '${(w / 5).round() * 5}';
    final sh = p.shares;
    final into = sh == null
        ? null
        : 'Into: ${[
            'air ${pc(sh.air)}',
            if (sh.climb >= 0.005) 'climbing ${pc(sh.climb)}',
            'rolling ${pc(sh.rolling)}',
            if (sh.acceleration >= 0.005) 'speeding up ${pc(sh.acceleration)}',
          ].join(' · ')}';
    final made = [
      'You ${weightText(riderKg)} + bike ${weightText(bike.bikeWeightKg)}'
          '${bike.weightTypical ? ' (typical)' : ''}, '
          '${bike.settings.kind.label.toLowerCase()}'
          '${bike.wheels == null && bike.tyre == null ? '' : ', ${bikeTyresText(bike)}'}',
      p.withMotion
          ? 'gradient from the phone\'s motion sensors'
              '${p.motionOffset != null ? ' (their zero checked against the '
                  'GPS heights)' : ''}'
          : p.withGrade
              ? 'gradient from the GPS heights'
              : 'no heights: flat',
      p.withWind ? 'the ride\'s wind' : 'no wind (no weather for this ride)',
    ].join(' · ');
    return Column(
      key: const Key('ridePowerCard'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Padding(
          padding: EdgeInsets.fromLTRB(4, 8, 4, 6),
          child: Text(
            'ESTIMATED POWER — ROUGH, GIVE OR TAKE 20 %',
            style: TextStyle(
              color: Colors.white54,
              fontSize: 12,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        StatGrid(
          tiles: [
            MetricTile(
              key: const Key('ridePowerAverage'),
              label: 'Avg power',
              value: watts(p.avgWatts),
              unit: 'W while moving',
            ),
            for (final b in p.best)
              MetricTile(
                key: Key('ridePowerBest_${b.seconds}'),
                label: 'Best ${b.seconds ~/ 60} min',
                value: watts(b.watts),
                unit: 'W',
              ),
          ],
        ),
        // Work and food energy: always a row of their own.
        StatGrid(
          tiles: [
            MetricTile(
              key: const Key('ridePowerWork'),
              label: 'Work',
              value: _thousands(p.workKj),
              unit: 'kJ into the pedals',
            ),
            MetricTile(
              key: const Key('ridePowerKcal'),
              label: 'Food energy',
              value: _thousands(p.kcal),
              unit: 'kcal burnt',
            ),
          ],
        ),
        const Padding(
          padding: EdgeInsets.symmetric(horizontal: 4),
          child: Text(
            'About the same number, and that\'s right: muscles turn only '
            'about a quarter of the food energy they burn into work (the rest '
            'is heat), and 1 kcal is 4.184 kJ — so 1 kJ of work takes about '
            '1 kcal.',
            key: Key('ridePowerKcalNote'),
            style: small,
          ),
        ),
        if (into != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 8, 4, 0),
            child: Text(
              into,
              key: const Key('ridePowerInto'),
              style: const TextStyle(color: Colors.white70),
            ),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 6, 4, 8),
          child: Text(
            '$made. Your weight: Settings → Bikes; the bike\'s kind and '
            'weight: its settings.',
            key: const Key('ridePowerMade'),
            style: small,
          ),
        ),
      ],
    );
  }
}

/// Whole number with thin spaces between thousands ("1 234").
String _thousands(double v) {
  final s = v.round().toString();
  final b = StringBuffer();
  for (var i = 0; i < s.length; i++) {
    if (i > 0 && (s.length - i) % 3 == 0) b.write(' ');
    b.write(s[i]);
  }
  return b.toString();
}
