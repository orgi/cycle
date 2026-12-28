import 'dart:math' as math;

import 'package:cycle/core/db/database.dart';
import 'package:cycle/core/services/settings/app_settings.dart';
import 'package:cycle/core/weather/hourly_forecast.dart';
import 'package:cycle/core/weather/ride_weather.dart';
import 'package:cycle/features/settings/application/settings_providers.dart';
import 'package:cycle/features/tracks/presentation/widgets/ride_weather_card.dart';
import 'package:cycle/features/weather/application/ride_weather_providers.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../support/fakes.dart';

final _degPerMeter =
    1 / (6371000 * math.pi / 180 * math.cos(48 * math.pi / 180));

/// [meters] east (positive) or west along 48° N at 25 km/h, a point a
/// second, from 08:20 UTC.
List<TrackPoint> ride(List<double> legs) {
  final out = <TrackPoint>[];
  var lon = 11.0;
  var t = DateTime.utc(2026, 12, 12, 8, 20);
  const mps = 25 / 3.6;
  void add() => out.add(TrackPoint(
        id: out.length + 1,
        trackId: 1,
        time: t,
        latitude: 48,
        longitude: lon,
        altitude: 500,
        speedMps: mps,
      ));
  add();
  for (final meters in legs) {
    for (var s = 0; s < (meters.abs() / mps).round(); s++) {
      lon += meters.sign * mps * _degPerMeter;
      t = t.add(const Duration(seconds: 1));
      add();
    }
  }
  return out;
}

HourlyForecast steady({double precipitation = 0, double snow = 0}) =>
    HourlyForecast(
      times: [for (var h = 8; h <= 11; h++) DateTime.utc(2026, 12, 12, h)],
      temperatureC: [8, 12, 12, 12],
      precipitationMm: List.filled(4, precipitation),
      snowfallCm: List.filled(4, snow),
      probabilityPercent: List.filled(4, null),
      weatherCode: List.filled(4, 3),
      windKmh: List.filled(4, 20),
      windFromDegrees: List.filled(4, 90),
      gustKmh: List.filled(4, 30),
    );

RideWeatherEntry fetched(List<TrackPoint> points, HourlyForecast f) {
  final places = rideWeatherPlaces(rideSamplesOf(points));
  return RideWeatherEntry(
      fetched: true,
      weather: RideWeather(places, [for (final _ in places) f]));
}

Future<void> pump(
  WidgetTester tester,
  List<TrackPoint> points,
  RideWeatherEntry entry, {
  bool on = true,
}) async {
  await tester.pumpWidget(ProviderScope(
    // A new scope each time, so the settings load again.
    key: UniqueKey(),
    overrides: [
      rideWeatherProvider(1).overrideWith((ref) => Stream.value(entry)),
      settingsStoreProvider
          .overrideWithValue(FakeSettingsStore(AppSettings(rideWeather: on))),
    ],
    child: MaterialApp(
      home: Scaffold(body: RideWeatherCard(trackId: 1, points: points)),
    ),
  ));
  await tester.pumpAndSettle();
}

String text(WidgetTester tester, String key) =>
    tester.widget<Text>(find.byKey(Key(key))).data!;

void main() {
  testWidgets('out against an easterly and back with it', (tester) async {
    final points = ride([5000, -5000]);
    await pump(tester, points, fetched(points, steady()));
    expect(find.byKey(const Key('rideWeatherCard')), findsOneWidget);
    // 08:20 → 9 °C, 08:44 → 11 °C.
    expect(text(tester, 'rideWeatherTemperature'),
        '9–11 °C, on average 10 °C');
    expect(text(tester, 'rideWeatherWind'),
        'Wind 20 km/h from E, gusts up to 30 km/h');
    expect(text(tester, 'rideWeatherSides'),
        'Against you 50 % · behind 50 % of the time — neither for nor '
        'against you on the whole');
    expect(text(tester, 'rideWeatherRain'), 'Dry');
    expect(text(tester, 'rideWeatherCredit'), contains('Open-Meteo.com'));
  });

  testWidgets('only into it: how strong, in its colour', (tester) async {
    final points = ride([5000]);
    await pump(tester, points, fetched(points, steady(precipitation: 1)));
    expect(text(tester, 'rideWeatherSides'),
        'Against you 100 % of the time — on average 20 km/h against you');
    // 12 min of 1 mm/h.
    expect(text(tester, 'rideWeatherRain'), '0.2 mm rain');
  });

  testWidgets('snow says so', (tester) async {
    final points = ride([-5000]);
    await pump(
        tester, points, fetched(points, steady(precipitation: 3, snow: 2)));
    expect(text(tester, 'rideWeatherSides'),
        'Behind 100 % of the time — on average 20 km/h pushing');
    expect(text(tester, 'rideWeatherRain'), '0.6 mm rain and snow');
  });

  testWidgets('no weather: why', (tester) async {
    final points = ride([1000]);
    await pump(tester, points, RideWeatherEntry.missing, on: false);
    expect(text(tester, 'rideWeatherMissing'),
        "Weather: switch on 'Weather for rides' in Settings → Data");
    await pump(tester, points, RideWeatherEntry.missing);
    expect(text(tester, 'rideWeatherMissing'),
        'Weather: on its way (needs a connection)');
    await pump(tester, points, const RideWeatherEntry(fetched: true));
    expect(text(tester, 'rideWeatherMissing'), 'No weather data for this ride');
    expect(find.byKey(const Key('rideWeatherCard')), findsNothing);
  });
}
