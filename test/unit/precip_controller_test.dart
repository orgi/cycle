import 'package:cycle/core/services/settings/app_settings.dart';
import 'package:cycle/core/weather/hourly_forecast.dart';
import 'package:cycle/core/weather/open_meteo.dart';
import 'package:cycle/core/weather/precip_grid.dart';
import 'package:cycle/core/weather/precip_type.dart';
import 'package:cycle/features/dashboard/application/app_foreground_providers.dart';
import 'package:cycle/features/radar/application/precip_providers.dart';
import 'package:cycle/features/settings/application/settings_providers.dart';
import 'package:cycle/features/weather/application/weather_providers.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fakes.dart';

/// Snow at every point asked for (model snowfall), or offline; records the
/// requests.
class FakeOpenMeteo implements OpenMeteoClient {
  final List<List<PrecipPoint>> asked = [];
  bool offline = false;
  PrecipSample answer = const PrecipSample(
    rainMm: 0,
    snowfallCm: 0.2,
    temperatureC: -2,
    dewPointC: -3,
  );

  @override
  Future<List<PrecipSample>> precipSamples(List<PrecipPoint> points) async {
    asked.add(points);
    if (offline) throw const WeatherUnavailable('offline');
    return [for (final _ in points) answer];
  }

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
  Future<CurrentWeather> current(WeatherPoint point) =>
      throw UnimplementedError();

  @override
  Uri currentUri(WeatherPoint point) => throw UnimplementedError();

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

// testWidgets for its fake clock: values are kept for minutes.
void main() {
  late ProviderContainer container;
  late FakeOpenMeteo meteo;
  late DateTime now;

  /// Munich's grid points, [n] of them along a row eastwards.
  List<int> keys(int n, {int from = 0}) => [
    for (var j = from; j < from + n; j++) PrecipPoint(963, 231 + j).key,
  ];

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.pump(Duration.zero);
    }
  }

  Future<void> start(
    WidgetTester tester, {
    AppSettings settings = const AppSettings(radarOverlay: true),
  }) async {
    now = DateTime.utc(2026, 12, 11, 10, 25);
    meteo = FakeOpenMeteo();
    container = ProviderContainer(
      overrides: [
        weatherClientProvider.overrideWithValue(meteo),
        weatherClockProvider.overrideWithValue(() => now),
        appForegroundProvider.overrideWith(_Foreground.new),
        settingsStoreProvider.overrideWithValue(FakeSettingsStore(settings)),
      ],
    );
    addTearDown(container.dispose);
    // What the radar overlay does: watch it.
    container.listen(precipControllerProvider, (_, _) {});
    container.read(settingsProvider);
    await settle(tester);
  }

  PrecipController controller() =>
      container.read(precipControllerProvider.notifier);
  PrecipState state() => container.read(precipControllerProvider);

  Future<void> want(WidgetTester tester, List<int> k) async {
    controller().want(k, latitude: 48.15, longitude: 11.55);
    await settle(tester);
  }

  Future<void> wait(WidgetTester tester, Duration d) async {
    now = now.add(d);
    await tester.pump(d);
    await settle(tester);
  }

  testWidgets('asks for the wanted points once, then keeps them 15 min', (
    tester,
  ) async {
    await start(tester);
    expect(state().cells, isEmpty);
    await want(tester, keys(5));
    expect(meteo.asked, hasLength(1));
    expect(meteo.asked.single.map((p) => p.key).toSet(), keys(5).toSet());
    expect(state().cells, hasLength(5));
    expect(state().cells.values.first.share, 1); // snow
    expect(state().version, 1);
    expect(state().fieldFor(1).shareAt(48.15, 11.6), 1);

    // Drawn again with the values: nothing new to ask.
    await want(tester, keys(5));
    expect(meteo.asked, hasLength(1));
    // The map moved on: only the new points.
    await want(tester, keys(5, from: 3));
    expect(meteo.asked, hasLength(2));
    expect(
      meteo.asked.last.map((p) => p.key).toSet(),
      keys(3, from: 5).toSet(),
    );

    // Model values come every 15 minutes.
    await wait(tester, const Duration(minutes: 14));
    await want(tester, keys(5));
    expect(meteo.asked, hasLength(2));
    await wait(tester, const Duration(minutes: 1));
    await want(tester, keys(5));
    expect(meteo.asked, hasLength(3));
    expect(meteo.asked.last, hasLength(5));
  });

  testWidgets('nearest the middle first, at most 36 a request', (tester) async {
    await start(tester);
    // 60 points east of the middle (11.55 E): the nearest 36 first, the
    // rest right after.
    await want(tester, keys(60, from: -2));
    expect(meteo.asked.map((r) => r.length), [36, 24]);
    final first = meteo.asked.first.map((p) => p.lonIndex).toSet();
    expect(first, containsAll([229, 230, 231, 232, 240]));
    expect(first.contains(270), isFalse);
    expect(state().cells, hasLength(60));
  });

  testWidgets('offline: tries again after 2 minutes, not before', (
    tester,
  ) async {
    await start(tester);
    meteo.offline = true;
    await want(tester, keys(4));
    expect(meteo.asked, hasLength(1));
    expect(state().failing, isTrue);
    await want(tester, keys(4));
    await wait(tester, const Duration(minutes: 1));
    expect(meteo.asked, hasLength(1));
    meteo.offline = false;
    await wait(tester, const Duration(minutes: 1));
    expect(meteo.asked, hasLength(2));
    expect(state().failing, isFalse);
    expect(state().cells, hasLength(4));
  });

  testWidgets('at most 1000 points an hour', (tester) async {
    await start(tester);
    var from = 0;
    // A map panned all over: a new area every minute.
    for (var i = 0; i < 40; i++) {
      await want(tester, keys(36, from: from));
      from += 36;
      await wait(tester, const Duration(minutes: 1));
    }
    final sent = meteo.asked.fold<int>(0, (n, r) => n + r.length);
    expect(sent, lessThanOrEqualTo(1000));
    expect(sent, greaterThan(900));
    // An hour after the first ones, it asks again.
    await wait(tester, const Duration(minutes: 25));
    await want(tester, keys(36, from: from));
    expect(meteo.asked.fold<int>(0, (n, r) => n + r.length), greaterThan(sent));
  });

  testWidgets('nothing with the snow or the radar off, or in the background', (
    tester,
  ) async {
    await start(
      tester,
      settings: const AppSettings(radarOverlay: true, radarSnow: false),
    );
    await want(tester, keys(4));
    expect(meteo.asked, isEmpty);

    await container.read(settingsProvider.notifier).setRadarSnow(true);
    await settle(tester);
    await want(tester, keys(4));
    expect(meteo.asked, hasLength(1));
    expect(state().cells, hasLength(4));

    // Radar off: forgotten (old by the time it's on again).
    await container.read(settingsProvider.notifier).setRadarOverlay(false);
    await settle(tester);
    expect(state().cells, isEmpty);
    await want(tester, keys(4, from: 10));
    expect(meteo.asked, hasLength(1));

    await container.read(settingsProvider.notifier).setRadarOverlay(true);
    container.read(appForegroundProvider.notifier).set(false);
    await settle(tester);
    await want(tester, keys(4, from: 10));
    expect(meteo.asked, hasLength(1));
    container.read(appForegroundProvider.notifier).set(true);
    await settle(tester);
    await want(tester, keys(4, from: 10));
    expect(meteo.asked, hasLength(2));
  });

  testWidgets('rain, sleet or snow from the model', (tester) async {
    await start(tester);
    meteo.answer = const PrecipSample(
      rainMm: 0.2,
      snowfallCm: 0.1,
      temperatureC: 1,
      dewPointC: 0,
    );
    await want(tester, keys(1));
    expect(state().cells.values.single.share, 0.5);
    meteo.answer = const PrecipSample(
      rainMm: 0.3,
      snowfallCm: 0,
      temperatureC: 6,
      dewPointC: 4,
    );
    await want(tester, keys(1, from: 1));
    expect(state().cells[keys(1, from: 1).single]!.share, 0);
  });
}
