import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../core/db/database.dart';
import '../../../../core/metrics/ride_power.dart';
import '../../../../core/models/bike_setup.dart';
import '../../../power/presentation/power_dialogs.dart';
import '../../../settings/application/settings_providers.dart';
import '../../../weather/application/ride_weather_providers.dart';
import '../../../wheels/application/wheel_providers.dart';

/// The ride's estimated power on its Stats tab: the average while moving,
/// the work and food energy, what it went into, and what it was made from
/// (the ride's bike, the rider's weight, the ride's wind if it has its
/// weather). A power meter's average beside it, where the ride has one.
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
  double? _metered;
  int? _meteredMax;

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
    final inputs = (weather, rider, bike.cdaM2, bike.crr, bike.bikeWeightKg);
    if (!identical(_points, widget.points) || inputs != _inputs) {
      _points = widget.points;
      _inputs = inputs;
      _power = ridePowerOf(
        rideSamplesOf(widget.points),
        massKg: rider + bike.bikeWeightKg,
        cdaM2: bike.cdaM2,
        crr: bike.crr,
        weather: weather,
      );
      _metered = meteredAvgWatts(widget.points
          .map((p) => (speedMps: p.speedMps, watts: p.power)));
      _meteredMax = meteredMaxWatts(widget.points.map((p) => p.power));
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
      meteredWatts: _metered,
      meteredMaxWatts: _meteredMax,
      riderKg: rider,
      bike: bike,
      weightText: (kg) => formatWeight(kg, settings.units),
    );
  }
}

/// [RidePowerCard]'s content.
class RidePowerView extends StatelessWidget {
  const RidePowerView({
    super.key,
    required this.power,
    required this.riderKg,
    required this.bike,
    required this.weightText,
    this.meteredWatts,
    this.meteredMaxWatts,
  });

  final RidePower power;

  /// A power meter's average over the ride, and its highest reading.
  final double? meteredWatts;
  final int? meteredMaxWatts;
  final double riderKg;

  /// The ride's bike with the wheels it was ridden on.
  final BikeSetup bike;
  final String Function(double kg) weightText;

  @override
  Widget build(BuildContext context) {
    final p = power;
    const white = TextStyle(color: Colors.white);
    const small = TextStyle(color: Colors.white38, fontSize: 12);
    String pc(double share) => '${(share * 100).round()} %';
    String watts(double w) => '~${(w / 5).round() * 5} W';
    final best = p.best.isEmpty
        ? null
        : 'Best: ${[
            for (final b in p.best) '${b.seconds ~/ 60} min ${watts(b.watts)}',
          ].join(' · ')}';
    final metered = meteredWatts;
    final meteredMax = meteredMaxWatts;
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
      p.withGrade ? 'gradient from the GPS heights' : 'no heights: flat',
      p.withWind ? 'the ride\'s wind' : 'no wind (no weather for this ride)',
    ].join(' · ');
    Widget row(IconData icon, String text, {Key? key}) => Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                  width: 26,
                  child: Icon(icon, size: 18, color: Colors.white54)),
              Expanded(child: Text(text, key: key, style: white)),
            ],
          ),
        );
    return Container(
      key: const Key('ridePowerCard'),
      margin: const EdgeInsets.only(top: 4, bottom: 8),
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('POWER (ESTIMATED)',
              style: TextStyle(
                  color: Colors.white54,
                  fontSize: 12,
                  fontWeight: FontWeight.w600)),
          const SizedBox(height: 4),
          row(Icons.bolt_outlined,
              '${watts(p.avgWatts)} on average while moving',
              key: const Key('ridePowerAverage')),
          if (best != null)
            row(Icons.emoji_events_outlined, best,
                key: const Key('ridePowerBest')),
          if (metered != null)
            row(
                Icons.bolt,
                'Your power meter: ${metered.round()} W on average'
                '${meteredMax == null ? '' : ', max $meteredMax W'}',
                key: const Key('ridePowerMetered')),
          row(
              Icons.local_fire_department_outlined,
              '${_thousands(p.workKj)} kJ of work — about '
              '${_thousands(p.kcal)} kcal burnt',
              key: const Key('ridePowerWork')),
          if (into != null)
            row(Icons.pie_chart_outline, into, key: const Key('ridePowerInto')),
          const SizedBox(height: 4),
          Text(
            '$made. Rough: give or take 20 % or more. Your weight: Settings → '
            'Bikes; the bike\'s kind and weight: its settings.',
            key: const Key('ridePowerMade'),
            style: small,
          ),
        ],
      ),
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
