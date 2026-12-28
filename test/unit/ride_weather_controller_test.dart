import 'dart:convert';

import 'package:cycle/core/db/database.dart';
import 'package:cycle/core/services/settings/app_settings.dart';
import 'package:cycle/core/weather/hourly_forecast.dart';
import 'package:cycle/core/weather/open_meteo.dart';
import 'package:cycle/core/weather/precip_grid.dart';
import 'package:cycle/core/weather/precip_type.dart';
import 'package:cycle/core/weather/ride_weather.dart';
import 'package:cycle/features/dashboard/application/app_foreground_providers.dart';
import 'package:cycle/features/dashboard/application/ride_providers.dart';
import 'package:cycle/features/settings/application/settings_providers.dart';
import 'package:cycle/features/weather/application/ride_weather_providers.dart';
import 'package:cycle/features/weather/application/weather_providers.dart';
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fakes.dart';

/// Answers every request with steady weather for the hours asked; counts.
class FakePast implements OpenMeteoClient {
  final List<({List<WeatherPoint> points, DateTime from, DateTime to, bool recent})>
      asked = [];
  bool offline = false;
  bool reject = false;

  @override
  Future<List<HourlyForecast>> pastHourly(
    List<WeatherPoint> points, {
    required DateTime fromHour,
    required DateTime toHour,
    bool recent = false,
  }) async {
    asked.add((points: points, from: fromHour, to: toHour, recent: recent));
    if (offline) throw const WeatherUnavailable('offline');
    if (reject) throw const WeatherUnavailable('HTTP 400', rejected: true);
    final n = toHour.difference(fromHour).inHours + 1;
    return [
      for (final _ in points)
        HourlyForecast(
          times: [for (var h = 0; h < n; h++) fromHour.add(Duration(hours: h))],
          temperatureC: List.filled(n, 11),
          precipitationMm: List.filled(n, 0),
          snowfallCm: List.filled(n, 0),
          probabilityPercent: List.filled(n, null),
          weatherCode: List.filled(n, 3),
          windKmh: List.filled(n, 15),
          windFromDegrees: List.filled(n, 270),
          gustKmh: List.filled(n, 30),
        ),
    ];
  }

  @override
  Uri pastUri(
    List<WeatherPoint> points, {
    required DateTime fromHour,
    required DateTime toHour,
    bool recent = false,
  }) =>
      throw UnimplementedError();

  @override
  Future<List<HourlyForecast>> hourlyForecasts(
    List<WeatherPoint> points, {
    required int hours,
  }) =>
      throw UnimplementedError();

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
}

class _Foreground extends AppForeground {
  @override
  bool build() => true;
}

class _Recording extends RecordingController {
  @override
  bool build() => false;

  void set(bool on) => state = on;
}

final _now = DateTime.utc(2026, 12, 13, 12);

/// A finished ride starting at [start]: [km] east along 48° N at 18 km/h,
/// a point every 10 s. Returns its id.
Future<int> addRide(AppDatabase db, DateTime start,
    {double km = 3, bool finish = true}) async {
  final id = await db.createTrack(start);
  const mps = 5.0;
  final n = (km * 1000 / mps / 10).round();
  for (var i = 0; i <= n; i++) {
    await db.addPoint(TrackPointsCompanion.insert(
      trackId: id,
      time: start.add(Duration(seconds: i * 10)),
      latitude: 48,
      longitude: 11 + i * 50 / 74490,
      altitude: const Value(500),
      speedMps: const Value(mps),
    ));
  }
  if (finish) {
    await db.finalizeTrack(id,
        endedAt: start.add(Duration(seconds: n * 10)),
        distanceMeters: km * 1000,
        durationSeconds: n * 10,
        avgSpeedMps: mps,
        maxSpeedMps: mps);
  }
  return id;
}

void main() {
  late AppDatabase db;
  late FakePast meteo;
  ProviderContainer? started;
  late DateTime now;
  ProviderContainer container() => started!;

  void start({
    bool on = true,
    RideWeatherPacing pacing = const RideWeatherPacing(
      pause: Duration.zero,
      retryAfter: Duration(milliseconds: 200),
    ),
  }) {
    final c = started = ProviderContainer(overrides: [
      appDatabaseProvider.overrideWithValue(db),
      weatherClientProvider.overrideWithValue(meteo),
      weatherClockProvider.overrideWithValue(() => now),
      appForegroundProvider.overrideWith(_Foreground.new),
      recordingProvider.overrideWith(_Recording.new),
      settingsStoreProvider
          .overrideWithValue(FakeSettingsStore(AppSettings(rideWeather: on))),
      rideWeatherPacingProvider.overrideWithValue(pacing),
    ]);
    c.listen(rideWeatherControllerProvider, (_, _) {});
  }

  /// Waits (real time) until [done], at most a few seconds.
  Future<void> until(bool Function() done) async {
    for (var i = 0; i < 300 && !done(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(done(), isTrue, reason: 'timed out');
  }

  /// Like [until], for a check that reads the database.
  Future<void> eventually(Future<bool> Function() done) async {
    var ok = false;
    for (var i = 0; i < 300 && !(ok = await done()); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(ok, isTrue, reason: 'timed out');
  }

  Future<void> idle() => Future<void>.delayed(const Duration(milliseconds: 200));

  Future<RideWeatherRow?> stored(int id) => db.watchRideWeather(id).first;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    meteo = FakePast();
    now = _now;
  });

  tearDown(() async {
    started?.dispose();
    started = null;
    await db.close();
  });

  test('every finished ride, newest first; not unfinished or trashed ones',
      () async {
    final old = await addRide(db, DateTime.utc(2026, 8, 1, 9));
    final recent = await addRide(db, DateTime.utc(2026, 12, 10, 9));
    await addRide(db, DateTime.utc(2026, 12, 13, 11), finish: false);
    final trashed = await addRide(db, DateTime.utc(2026, 12, 11, 9));
    await db.deleteTrack(trashed);
    start();
    await until(
        () => container().read(rideWeatherControllerProvider).waiting == 0);
    expect(meteo.asked, hasLength(2));
    // Newest first; recent from the forecast API, the summer's from the
    // archive.
    expect(meteo.asked[0].from, DateTime.utc(2026, 12, 10, 9));
    expect(meteo.asked[0].to, DateTime.utc(2026, 12, 10, 10));
    expect(meteo.asked[0].recent, isTrue);
    expect(meteo.asked[1].from, DateTime.utc(2026, 8, 1, 9));
    expect(meteo.asked[1].recent, isFalse);
    // A 3 km ride: its start and end, one grid cell each.
    expect(meteo.asked[0].points, hasLength(2));
    expect(meteo.asked[0].points.first, WeatherPoint.near(48, 11, elevationMeters: 500));
    for (final id in [old, recent]) {
      final row = await stored(id);
      final w = RideWeather.fromJson(
          jsonDecode(row!.data!) as Map<String, dynamic>);
      expect(w.places, hasLength(2));
      expect(RideWeatherEntry.of(row).weather, isNotNull);
    }
    expect(await stored(trashed), isNull);
  });

  test('off: nothing asked', () async {
    await addRide(db, DateTime.utc(2026, 12, 10, 9));
    start(on: false);
    await idle();
    expect(meteo.asked, isEmpty);
  });

  test('switched on later: starts then', () async {
    await addRide(db, DateTime.utc(2026, 12, 10, 9));
    start(on: false);
    await idle();
    await container().read(settingsProvider.notifier).setRideWeather(true);
    await until(() => meteo.asked.length == 1);
  });

  test('waits while in the background or recording', () async {
    await addRide(db, DateTime.utc(2026, 12, 10, 9));
    start();
    // Before the first check runs.
    container().read(appForegroundProvider.notifier).set(false);
    await idle();
    expect(meteo.asked, isEmpty);
    (container().read(recordingProvider.notifier) as _Recording).set(true);
    container().read(appForegroundProvider.notifier).set(true);
    await idle();
    expect(meteo.asked, isEmpty);
    (container().read(recordingProvider.notifier) as _Recording).set(false);
    await until(() => meteo.asked.length == 1);
  });

  test('a ride stopped later is fetched next', () async {
    start();
    await until(
        () => container().read(rideWeatherControllerProvider).waiting == 0);
    expect(meteo.asked, isEmpty);
    final id = await addRide(db, DateTime.utc(2026, 12, 13, 10));
    await until(() => meteo.asked.length == 1);
    await eventually(() async => (await stored(id))?.data != null);
  });

  test('offline: says so and tries again', () async {
    final id = await addRide(db, DateTime.utc(2026, 12, 10, 9));
    meteo.offline = true;
    start();
    await until(
        () => container().read(rideWeatherControllerProvider).failing);
    expect(await stored(id), isNull);
    meteo.offline = false;
    now = now.add(const Duration(seconds: 1));
    await eventually(() async => (await stored(id))?.data != null);
    expect(container().read(rideWeatherControllerProvider).failing, isFalse);
  });

  test('a ride Open-Meteo refuses is marked and not asked again', () async {
    final id = await addRide(db, DateTime.utc(2019, 6, 1, 9));
    meteo.reject = true;
    start();
    await until(
        () => container().read(rideWeatherControllerProvider).waiting == 0);
    final row = await stored(id);
    expect(row, isNotNull);
    expect(row!.data, isNull);
    final entry = RideWeatherEntry.of(row);
    expect(entry.fetched, isTrue);
    expect(entry.weather, isNull);
    await idle();
    expect(meteo.asked, hasLength(1));
  });

  test('a ride without points gets no request', () async {
    final id = await db.createTrack(DateTime.utc(2026, 12, 10, 9));
    await db.finalizeTrack(id,
        endedAt: DateTime.utc(2026, 12, 10, 10),
        distanceMeters: 0,
        durationSeconds: 0,
        avgSpeedMps: 0,
        maxSpeedMps: 0);
    start();
    await until(
        () => container().read(rideWeatherControllerProvider).waiting == 0);
    expect(meteo.asked, isEmpty);
    expect((await stored(id))!.data, isNull);
  });

  test('the hourly budget holds the rest back', () async {
    for (var d = 1; d <= 3; d++) {
      await addRide(db, DateTime.utc(2026, 12, d, 9));
    }
    // Two places a ride, three an hour: one ride now.
    start(pacing: const RideWeatherPacing(hourlyBudget: 3, pause: Duration.zero));
    await until(() => meteo.asked.length == 1);
    await idle();
    expect(meteo.asked, hasLength(1));
    expect(container().read(rideWeatherControllerProvider).waiting, 2);
    // An hour later (and something wakes it): the next.
    now = now.add(const Duration(hours: 1));
    await addRide(db, DateTime.utc(2026, 11, 1, 9));
    await until(() => meteo.asked.length == 2);
  });

  test('a continued ride is fetched again', () async {
    final id = await addRide(db, DateTime.utc(2026, 12, 13, 9));
    start();
    await until(() => meteo.asked.length == 1);
    await until(
        () => container().read(rideWeatherControllerProvider).waiting == 0);
    // Continued, and stopped again later.
    await db.reopenTrack(id);
    await db.finalizeTrack(id,
        endedAt: DateTime.utc(2026, 12, 13, 11, 30),
        distanceMeters: 9000,
        durationSeconds: 9000,
        avgSpeedMps: 1,
        maxSpeedMps: 5);
    await until(() => meteo.asked.length == 2);
    await eventually(() async =>
        (await stored(id))
            ?.rideEndedAt
            .isAtSameMomentAs(DateTime.utc(2026, 12, 13, 11, 30)) ??
        false);
  });

  test('purging a ride drops its weather', () async {
    final id = await addRide(db, DateTime.utc(2026, 12, 10, 9));
    await db.saveRideWeather(id,
        rideEndedAt: DateTime.utc(2026, 12, 10, 10), data: null);
    await db.deleteTrack(id);
    await db.purgeTrack(id);
    expect(await stored(id), isNull);
    // And a ride erased outright takes its row with it.
    final other = await addRide(db, DateTime.utc(2026, 12, 9, 9));
    await db.saveRideWeather(other,
        rideEndedAt: DateTime.utc(2026, 12, 9, 10), data: null);
    await (db.delete(db.tracks)..where((t) => t.id.equals(other))).go();
    expect(await stored(other), isNull);
  });
}
