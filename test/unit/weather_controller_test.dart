import 'dart:async';

import 'package:cycle/core/models/geo_sample.dart';
import 'package:cycle/core/weather/hourly_forecast.dart';
import 'package:cycle/core/weather/open_meteo.dart';
import 'package:cycle/core/weather/precip_grid.dart';
import 'package:cycle/core/weather/precip_type.dart';
import 'package:cycle/features/dashboard/application/app_foreground_providers.dart';
import 'package:cycle/features/map/application/map_providers.dart';
import 'package:cycle/features/weather/application/weather_providers.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

/// Answers with [temperature] for whatever point; records the points.
class FakeWeather implements OpenMeteoClient {
  FakeWeather(this.clock);

  final DateTime Function() clock;
  final List<WeatherPoint> asked = [];
  double temperature = 4.6;
  bool offline = false;

  @override
  Future<CurrentWeather> current(WeatherPoint point) async {
    asked.add(point);
    if (offline) throw const WeatherUnavailable('offline');
    // Open-Meteo's value is for the 15-minute step it's in.
    final now = clock();
    final step = DateTime.utc(now.year, now.month, now.day, now.hour,
        now.minute - now.minute % 15);
    return CurrentWeather(time: step, temperatureC: temperature);
  }

  @override
  Uri currentUri(WeatherPoint point) => throw UnimplementedError();

  @override
  Future<List<PrecipSample>> precipSamples(List<PrecipPoint> points) =>
      throw UnimplementedError();

  @override
  Uri precipUri(List<PrecipPoint> points) => throw UnimplementedError();

  @override
  Future<List<HourlyForecast>> hourlyForecasts(
    List<WeatherPoint> points, {
    required int hours,
  }) => throw UnimplementedError();

  @override
  Uri forecastUri(List<WeatherPoint> points, {required int hours}) =>
      throw UnimplementedError();

  @override
  Uri pastUri(
    List<WeatherPoint> points, {
    required DateTime fromHour,
    required DateTime toHour,
    bool recent = false,
  }) =>
      throw UnimplementedError();

  @override
  Future<List<HourlyForecast>> pastHourly(
    List<WeatherPoint> points, {
    required DateTime fromHour,
    required DateTime toHour,
    bool recent = false,
  }) =>
      throw UnimplementedError();
}

class _Foreground extends AppForeground {
  @override
  bool build() => true;
}

// testWidgets for its fake clock: the weather waits minutes between asks.
void main() {
  late ProviderContainer container;
  late FakeWeather weather;
  late StreamController<GeoSample> fixes;
  late DateTime now;

  Future<void> start(WidgetTester tester) async {
    now = DateTime.utc(2026, 12, 10, 8, 3);
    weather = FakeWeather(() => now);
    fixes = StreamController<GeoSample>.broadcast();
    addTearDown(fixes.close);
    container = ProviderContainer(overrides: [
      weatherClientProvider.overrideWithValue(weather),
      weatherClockProvider.overrideWithValue(() => now),
      appForegroundProvider.overrideWith(_Foreground.new),
      currentPositionProvider.overrideWith((ref) => fixes.stream),
    ]);
    addTearDown(container.dispose);
    // What the TEMP tile does: watch it (it's alive only while watched).
    container.listen(currentWeatherProvider, (_, _) {});
    await settle(tester);
  }

  WeatherState state() => container.read(currentWeatherProvider);

  Future<void> fix(WidgetTester tester, double lat, double lon,
      {double? altitude = 523}) async {
    fixes.add(GeoSample(
        latitude: lat, longitude: lon, time: now, altitudeMeters: altitude));
    await settle(tester);
  }

  Future<void> wait(WidgetTester tester, Duration d) async {
    now = now.add(d);
    await tester.pump(d);
    await settle(tester);
  }

  testWidgets('waits for a position, then asks for its area and height',
      (tester) async {
    await start(tester);
    expect(state().status, WeatherStatus.waiting);
    expect(weather.asked, isEmpty);

    await fix(tester, 48.13721, 11.57549);
    expect(weather.asked,
        [WeatherPoint.near(48.14, 11.58, elevationMeters: 520)]);
    expect(state().status, WeatherStatus.ready);
    expect(state().current!.temperatureC, 4.6);
  });

  testWidgets('every fix doesn\'t ask again: every 15 min, or 5 min after '
      'moving to another cell', (tester) async {
    await start(tester);
    await fix(tester, 48.137, 11.575);
    // A minute of 1 Hz fixes in the same cell: nothing new.
    for (var i = 0; i < 60; i++) {
      await wait(tester, const Duration(seconds: 1));
      await fix(tester, 48.137, 11.575 + i * 0.0001);
    }
    expect(weather.asked, hasLength(1));

    // Another cell 2 minutes after asking: not yet...
    await fix(tester, 48.16, 11.575);
    expect(weather.asked, hasLength(1));
    // ...5 minutes after: yes.
    await wait(tester, const Duration(minutes: 4));
    await fix(tester, 48.16, 11.575);
    expect(weather.asked, hasLength(2));
    expect(weather.asked.last.latitude, 48.16);

    // Standing still, the value is asked for again after 15 minutes, by
    // itself (no new fix needed).
    weather.temperature = 6.1;
    await wait(tester, const Duration(minutes: 14));
    expect(weather.asked, hasLength(2));
    await wait(tester, const Duration(minutes: 1));
    expect(weather.asked, hasLength(3));
    expect(state().current!.temperatureC, 6.1);
  });

  testWidgets('offline: the last value stays, retried every 2 min, dropped '
      'after 2 h', (tester) async {
    await start(tester);
    await fix(tester, 48.137, 11.575);
    weather.offline = true;
    await wait(tester, const Duration(minutes: 15));
    expect(weather.asked, hasLength(2));
    expect(state().status, WeatherStatus.offline);
    expect(state().current!.temperatureC, 4.6); // from 08:00

    await wait(tester, const Duration(minutes: 1));
    expect(weather.asked, hasLength(2)); // not before 2 min
    await wait(tester, const Duration(minutes: 1));
    expect(weather.asked, hasLength(3));

    // 08:00's value at 10:01: too old to show.
    await wait(tester, const Duration(minutes: 102));
    expect(state().status, WeatherStatus.offline);
    expect(state().current, isNull);

    weather.offline = false;
    await wait(tester, const Duration(minutes: 2));
    expect(state().status, WeatherStatus.ready);
    expect(state().current, isNotNull);
  });

  testWidgets('in the background nothing is asked; back in front, at once '
      'if due', (tester) async {
    await start(tester);
    await fix(tester, 48.137, 11.575);
    container.read(appForegroundProvider.notifier).set(false);
    await settle(tester);
    await wait(tester, const Duration(minutes: 40));
    await fix(tester, 48.5, 11.9);
    expect(weather.asked, hasLength(1));

    container.read(appForegroundProvider.notifier).set(true);
    await settle(tester);
    expect(weather.asked, hasLength(2));
    expect(weather.asked.last.latitude, 48.5);
  });

  testWidgets('without a TEMP tile watching, nothing runs', (tester) async {
    now = DateTime.utc(2026, 12, 10, 8, 3);
    weather = FakeWeather(() => now);
    fixes = StreamController<GeoSample>.broadcast();
    addTearDown(fixes.close);
    container = ProviderContainer(overrides: [
      weatherClientProvider.overrideWithValue(weather),
      weatherClockProvider.overrideWithValue(() => now),
      appForegroundProvider.overrideWith(_Foreground.new),
      currentPositionProvider.overrideWith((ref) => fixes.stream),
    ]);
    addTearDown(container.dispose);
    final sub = container.listen(currentWeatherProvider, (_, _) {});
    await settle(tester);
    await fix(tester, 48.137, 11.575);
    expect(weather.asked, hasLength(1));

    // The tile goes (removed from the layout): the timer goes with it.
    sub.close();
    await settle(tester);
    await wait(tester, const Duration(hours: 1));
    await fix(tester, 48.5, 11.9);
    expect(weather.asked, hasLength(1));
  });
}

/// Lets futures, microtasks and Riverpod's zero-length rebuild timers run.
Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 5; i++) {
    await tester.pump(Duration.zero);
  }
}
