import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/db/database.dart';
import '../../../../core/weather/ride_weather.dart';
import '../../../../core/weather/wind.dart';
import '../../../settings/application/settings_providers.dart';
import '../../../weather/application/ride_weather_providers.dart';
import '../../../weather/presentation/wind_arrow.dart';

/// The weather during a ride, on its Stats tab: temperature, wind (and how
/// much of the ride it was against or behind the rider), rain. From
/// Open-Meteo once "Weather for rides" is on; says why when there is none.
class RideWeatherCard extends ConsumerWidget {
  const RideWeatherCard({
    super.key,
    required this.trackId,
    required this.points,
  });

  final int trackId;
  final List<TrackPoint> points;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final entry = ref.watch(rideWeatherProvider(trackId)).value;
    if (entry == null) return const SizedBox.shrink();
    final on = ref.watch(settingsProvider.select((s) => s.rideWeather));
    final weather = entry.weather;
    final summary = weather == null
        ? null
        : RideWeatherSummary.of(rideSamplesOf(points), weather);
    if (summary == null) {
      final String text;
      if (entry.fetched) {
        text = 'No weather data for this ride';
      } else if (on) {
        text = 'Weather: on its way (needs a connection)';
      } else {
        text = "Weather: switch on 'Weather for rides' in Settings → Data";
      }
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Text(
          text,
          key: const Key('rideWeatherMissing'),
          style: const TextStyle(color: Colors.white38),
        ),
      );
    }
    return RideWeatherSummaryView(summary: summary);
  }
}

/// [RideWeatherCard]'s content.
class RideWeatherSummaryView extends StatelessWidget {
  const RideWeatherSummaryView({super.key, required this.summary});

  final RideWeatherSummary summary;

  @override
  Widget build(BuildContext context) {
    final s = summary;
    String deg(double c) => '${c.round()}';
    final low = deg(s.minTemperatureC), high = deg(s.maxTemperatureC);
    final temperature = low == high
        ? '$low °C'
        : '$low–$high °C, on average ${deg(s.avgTemperatureC)} °C';
    final gust = s.maxGustKmh;
    final wind = 'Wind ${s.avgWindKmh.round()} km/h from '
        '${compassName(s.windFromDegrees)}'
        '${gust == null ? '' : ', gusts up to ${gust.round()} km/h'}';
    String? sides;
    final along = s.avgHeadwindKmh;
    if (s.movingSeconds > 0 && along != null) {
      String pc(double share) => '${(share * 100).round()} %';
      final parts = [
        if (s.headShare >= 0.005) 'against you ${pc(s.headShare)}',
        if (s.sideShare >= 0.005) 'across ${pc(s.sideShare)}',
        if (s.tailShare >= 0.005) 'behind ${pc(s.tailShare)}',
        if (s.calmShare >= 0.005) 'calm ${pc(s.calmShare)}',
      ];
      final mean = along.round() == 0
          ? 'neither for nor against you on the whole'
          : along > 0
              ? 'on average ${along.round()} km/h against you'
              : 'on average ${(-along).round()} km/h pushing';
      sides = '${_capitalised(parts.join(' · '))} of the time — $mean';
    }
    final mm = s.precipitationMm;
    final String rain;
    if (mm < 0.1) {
      rain = 'Dry';
    } else {
      final amount = mm < 10 ? mm.toStringAsFixed(1) : mm.round().toString();
      rain = '$amount mm ${s.snow ? 'rain and snow' : 'rain'}';
    }
    Widget row(IconData? icon, String text, {Key? key, Widget? leading}) =>
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 3),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 26,
                child: leading ??
                    Icon(icon, size: 18, color: Colors.white54),
              ),
              Expanded(
                child: Text(text,
                    key: key, style: const TextStyle(color: Colors.white)),
              ),
            ],
          ),
        );
    final arrowColor = windColor(along);
    return Container(
      key: const Key('rideWeatherCard'),
      margin: const EdgeInsets.only(top: 4, bottom: 8),
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
      decoration: BoxDecoration(
        color: Colors.white.withValues(alpha: 0.06),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('WEATHER',
              style: TextStyle(
                  color: Colors.white54,
                  fontSize: 12,
                  fontWeight: FontWeight.w600)),
          const SizedBox(height: 4),
          row(Icons.thermostat, temperature,
              key: const Key('rideWeatherTemperature')),
          row(
            null,
            wind,
            key: const Key('rideWeatherWind'),
            leading: Align(
              alignment: Alignment.centerLeft,
              child: WindArrow(
                // Where it blew, north up.
                degrees: (s.windFromDegrees + 180) % 360,
                color: Colors.white70,
                size: 18,
              ),
            ),
          ),
          if (sides != null)
            row(
              null,
              sides,
              key: const Key('rideWeatherSides'),
              leading: Icon(Icons.directions_bike, size: 18, color: arrowColor),
            ),
          row(s.snow ? Icons.ac_unit : Icons.water_drop_outlined, rain,
              key: const Key('rideWeatherRain')),
          const SizedBox(height: 6),
          const Text(
            "The weather model's wind 10 m above ground — less near the "
            'road. Weather data by Open-Meteo.com (CC BY 4.0).',
            key: Key('rideWeatherCredit'),
            style: TextStyle(color: Colors.white38, fontSize: 11),
          ),
        ],
      ),
    );
  }

  static String _capitalised(String s) =>
      s.isEmpty ? s : s[0].toUpperCase() + s.substring(1);
}
