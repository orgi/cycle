import 'dart:math' as math;

import 'package:cycle/core/db/database.dart';
import 'package:cycle/core/models/ride_metrics.dart';
import 'package:cycle/core/weather/hourly_forecast.dart';
import 'package:cycle/core/weather/open_meteo.dart';
import 'package:cycle/core/weather/precip_grid.dart';
import 'package:cycle/core/weather/precip_type.dart';
import 'package:cycle/features/dashboard/application/app_foreground_providers.dart';
import 'package:cycle/features/dashboard/application/ride_providers.dart';
import 'package:cycle/features/routing/application/follow_route_providers.dart';
import 'package:cycle/features/routing/domain/follow_route.dart';
import 'package:cycle/features/routing/domain/route_navigator.dart';
import 'package:cycle/features/settings/application/bike_profile_providers.dart';
import 'package:cycle/features/tracks/application/track_providers.dart';
import 'package:cycle/features/weather/application/route_weather_providers.dart';
import 'package:cycle/features/weather/application/weather_providers.dart';
import 'package:cycle/features/weather/domain/route_weather.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fakes.dart';

class FakeForecasts implements OpenMeteoClient {
  FakeForecasts(this.clock);

  final DateTime Function() clock;
  final List<(List<WeatherPoint>, int)> asked = [];
  bool offline = false;

  @override
  Future<List<HourlyForecast>> hourlyForecasts(
    List<WeatherPoint> points, {
    required int hours,
  }) async {
    asked.add((points, hours));
    if (offline) throw const WeatherUnavailable('offline');
    final now = clock();
    final first = DateTime.utc(now.year, now.month, now.day, now.hour - 1);
    final n = hours + 2;
    return [
      for (final _ in points)
        HourlyForecast(
          times: [for (var h = 0; h < n; h++) first.add(Duration(hours: h))],
          temperatureC: List.filled(n, 4),
          precipitationMm: List.filled(n, 0),
          snowfallCm: List.filled(n, 0),
          probabilityPercent: List.filled(n, 0),
          weatherCode: List.filled(n, 1),
          windKmh: List.filled(n, 12),
          windFromDegrees: List.filled(n, 270),
        ),
    ];
  }

  @override
  Uri forecastUri(List<WeatherPoint> points, {required int hours}) =>
      throw UnimplementedError();

  @override
  Future<List<PrecipSample>> precipSamples(List<PrecipPoint> points) =>
      throw UnimplementedError();

  @override
  Uri precipUri(List<PrecipPoint> points) => throw UnimplementedError();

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

class _Following extends FollowRouteController {
  @override
  FollowRoute? build() => null;

  void follow(FollowRoute? route) => state = route;
}

class _Recording extends RecordingController {
  @override
  bool build() => false;

  void set(bool on) => state = on;
}

class _Progress extends Notifier<RouteProgress?> {
  @override
  RouteProgress? build() => null;

  void set(RouteProgress? p) => state = p;
}

final _progress = NotifierProvider<_Progress, RouteProgress?>(_Progress.new);

/// Eastwards along 48° N, a point a km; [height] at every point.
FollowRoute east(int km, {double height = 500, double lon = 11}) {
  final degPerKm = 1000 / (111320 * math.cos(48 * math.pi / 180));
  return FollowRoute(
    name: 'East',
    points: [
      for (var i = 0; i <= km; i++)
        RoutePoint(
          latitude: 48,
          longitude: lon + i * degPerKm,
          distanceFromStartMeters: i * 1000.0,
          elevationMeters: height,
        ),
    ],
  );
}

// testWidgets for its fake clock: forecasts are kept for an hour.
void main() {
  late ProviderContainer container;
  late FakeForecasts meteo;
  late DateTime now;

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.pump(Duration.zero);
    }
  }

  Future<void> start(WidgetTester tester) async {
    now = DateTime.utc(2026, 12, 11, 10, 25);
    meteo = FakeForecasts(() => now);
    container = ProviderContainer(
      overrides: [
        weatherClientProvider.overrideWithValue(meteo),
        weatherClockProvider.overrideWithValue(() => now),
        appForegroundProvider.overrideWith(_Foreground.new),
        followRouteProvider.overrideWith(_Following.new),
        recordingProvider.overrideWith(_Recording.new),
        routeProgressProvider.overrideWith((ref) => ref.watch(_progress)),
        rideMetricsProvider.overrideWithValue(const RideMetrics.zero()),
        tracksProvider.overrideWith((ref) => Stream.value(const <Track>[])),
        bikeProfilesStoreProvider.overrideWithValue(FakeBikeProfilesStore()),
      ],
    );
    addTearDown(container.dispose);
    // What the WEATHER tile does: watch the view.
    container.listen(routeWeatherProvider, (_, _) {});
    await settle(tester);
  }

  Future<void> follow(WidgetTester tester, FollowRoute? route) async {
    (container.read(followRouteProvider.notifier) as _Following).follow(route);
    await settle(tester);
  }

  Future<void> wait(WidgetTester tester, Duration d) async {
    now = now.add(d);
    await tester.pump(d);
    await settle(tester);
  }

  RouteForecastState state() => container.read(routeForecastProvider);
  RouteWeatherView? view() => container.read(routeWeatherProvider);

  testWidgets('a followed route: all its stops in one request, then hourly', (
    tester,
  ) async {
    await start(tester);
    expect(meteo.asked, isEmpty);
    expect(state().status, RouteForecastStatus.idle);
    expect(view(), isNull);

    await follow(tester, east(23));
    expect(meteo.asked, hasLength(1));
    final (points, hours) = meteo.asked.single;
    expect(points, hasLength(6)); // 0, 5, 10, 15, 20, 23 km
    expect(hours, RouteForecastController.forecastHours);
    expect(points.every((p) => p.elevationMeters == 500), isTrue);
    expect(state().status, RouteForecastStatus.ready);
    expect(state().forecasts, hasLength(6));

    final v = view()!;
    expect(v.planning, isTrue);
    expect(v.start, now);
    expect(v.paceSource, RoutePaceSource.assumed);
    expect(v.ahead, hasLength(6));
    expect(v.ahead.first.weather!.temperatureC, 4);
    // Wind from the west, riding east: from behind.
    expect(v.summary.meanHeadwindKmh, closeTo(-12, 1e-6));

    await wait(tester, const Duration(minutes: 59));
    expect(meteo.asked, hasLength(1));
    await wait(tester, const Duration(minutes: 2));
    expect(meteo.asked, hasLength(2));
  });

  testWidgets('stops in the same cell at the same height are asked once', (
    tester,
  ) async {
    await start(tester);
    // Out 5 km and back: the start and the end are one place.
    final there = east(5);
    final back = FollowRoute(
      name: 'Out and back',
      points: [
        ...there.points,
        for (final p in there.points.reversed.skip(1))
          RoutePoint(
            latitude: p.latitude,
            longitude: p.longitude,
            distanceFromStartMeters: 10000 - p.distanceFromStartMeters,
            elevationMeters: 500,
          ),
      ],
    );
    await follow(tester, back);
    expect(state().stops, hasLength(3));
    expect(meteo.asked.single.$1, hasLength(2));
    expect(state().forecasts, hasLength(3));
    expect(state().forecasts.every((f) => f != null), isTrue);
  });

  testWidgets('offline: tries again after 2 minutes; old forecasts go', (
    tester,
  ) async {
    await start(tester);
    meteo.offline = true;
    await follow(tester, east(10));
    expect(meteo.asked, hasLength(1));
    expect(state().status, RouteForecastStatus.offline);
    expect(view()!.summary.known, isFalse);
    await wait(tester, const Duration(minutes: 1));
    expect(meteo.asked, hasLength(1));
    await wait(tester, const Duration(minutes: 1, seconds: 30));
    expect(meteo.asked, hasLength(2));
    meteo.offline = false;
    await wait(tester, const Duration(minutes: 2));
    expect(state().status, RouteForecastStatus.ready);
    expect(view()!.summary.known, isTrue);

    // Offline for good: kept for a while, then too old to go by.
    meteo.offline = true;
    await wait(tester, const Duration(hours: 1, minutes: 1));
    expect(state().status, RouteForecastStatus.offline);
    expect(state().forecasts, isNotEmpty);
    for (var i = 0; i < 3; i++) {
      await wait(tester, const Duration(hours: 2));
    }
    expect(state().forecasts, isEmpty);
    expect(view()!.summary.known, isFalse);
  });

  testWidgets('not in the background; another route asks at once', (
    tester,
  ) async {
    await start(tester);
    container.read(appForegroundProvider.notifier).set(false);
    await follow(tester, east(10));
    expect(meteo.asked, isEmpty);
    await wait(tester, const Duration(minutes: 30));
    expect(meteo.asked, isEmpty);
    container.read(appForegroundProvider.notifier).set(true);
    await settle(tester);
    expect(meteo.asked, hasLength(1));

    await follow(tester, east(30, lon: 12));
    expect(meteo.asked, hasLength(2));
    expect(meteo.asked.last.$1, hasLength(7));
    expect(state().stops.last.distanceMeters, 30000);

    // Into the background with the hourly refresh pending: it waits for
    // the app to come back, then asks at once.
    container.read(appForegroundProvider.notifier).set(false);
    await settle(tester);
    await wait(tester, const Duration(hours: 2));
    expect(meteo.asked, hasLength(2));
    container.read(appForegroundProvider.notifier).set(true);
    await settle(tester);
    expect(meteo.asked, hasLength(3));

    await follow(tester, null);
    expect(state().status, RouteForecastStatus.idle);
    expect(view(), isNull);
    await wait(tester, const Duration(hours: 2));
    expect(meteo.asked, hasLength(3));
  });

  testWidgets('leaving later, or riding: when the times start', (tester) async {
    await start(tester);
    await follow(tester, east(23));
    final departures = container.read(routeDepartureProvider.notifier);

    departures.choose(DepartureChoice.in2h);
    await settle(tester);
    expect(view()!.start, now.add(const Duration(hours: 2)));
    expect(view()!.ahead.first.eta, now.add(const Duration(hours: 2)));
    expect(view()!.ahead.first.weather, isNotNull);

    departures.choose(DepartureChoice.tomorrow);
    await settle(tester);
    final local = now.toLocal();
    expect(view()!.start, DateTime(local.year, local.month, local.day + 1, 9));

    departures.choose(DepartureChoice.now);
    await settle(tester);
    expect(view()!.start, now);

    // Riding: from where the rider is, now, whatever was planned.
    departures.choose(DepartureChoice.in4h);
    (container.read(recordingProvider.notifier) as _Recording).set(true);
    container
        .read(_progress.notifier)
        .set(
          const RouteProgress(
            nearestSegmentIndex: 12,
            crossTrackMeters: 5,
            traveledMeters: 12340,
            remainingMeters: 10660,
            offRoute: false,
          ),
        );
    await settle(tester);
    final v = view()!;
    expect(v.planning, isFalse);
    expect(v.start, now);
    expect(v.fromMeters, 12300); // to 100 m
    expect(v.ahead.first.stop.distanceMeters, 10000);
    expect(
      [for (final s in v.ahead.skip(1)) s.stop.distanceMeters],
      [15000, 20000, 23000],
    );
  });
}
