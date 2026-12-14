import 'dart:convert';
import 'dart:math' as math;

import 'package:cycle/app.dart';
import 'package:cycle/core/db/database.dart';
import 'package:cycle/core/models/geo_sample.dart';
import 'package:cycle/core/services/recording_foreground_service.dart';
import 'package:cycle/core/weather/open_meteo.dart';
import 'package:cycle/features/dashboard/application/ride_providers.dart';
import 'package:cycle/features/sensors/application/sensor_providers.dart';
import 'package:cycle/features/settings/application/bike_profile_providers.dart';
import 'package:cycle/features/settings/application/settings_providers.dart';
import 'package:cycle/features/tracks/presentation/widgets/ride_map.dart';
import 'package:cycle/features/weather/application/ride_weather_providers.dart';
import 'package:cycle/features/weather/application/weather_providers.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:integration_test/integration_test.dart';
import 'package:mapsforge_flutter/mapsforge.dart';
import 'package:material_ui/material_ui.dart';

import '../test/support/fakes.dart';

/// "Weather for rides" end to end: switched on in Settings, an older ride
/// gets its weather from the Historical Forecast API, a ride recorded on the
/// home screen gets it from the forecast API right after it stops — both
/// through the real client and parser — and the ride's details show it:
/// the Weather section, and wind arrows along the track on its map.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  Future<void> waitFor(WidgetTester tester, bool Function() done) async {
    for (var i = 0; i < 150 && !done(); i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(done(), isTrue, reason: 'timed out');
  }

  testWidgets(
      'switch on weather for rides: an old ride and a new one get theirs; '
      'the details show the wind against and behind, the map its arrows',
      (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    final location = FakeLocationService();
    final sensors = FakeSensorService();
    addTearDown(db.close);
    addTearDown(location.dispose);
    addTearDown(sensors.dispose);

    // An older ride across Monaco (the bundled demo map).
    final june = DateTime.utc(2026, 6, 1, 8);
    final oldId = await db.createTrack(june, name: 'June ride');
    for (var i = 0; i < 120; i++) {
      await db.addPoint(TrackPointsCompanion.insert(
        trackId: oldId,
        time: june.add(Duration(seconds: i * 5)),
        latitude: 43.728 + i * 0.00015,
        longitude: 7.414 + i * 0.0001,
        altitude: Value(20.0 + i),
        speedMps: const Value(6),
      ));
    }
    await db.finalizeTrack(oldId,
        endedAt: june.add(const Duration(minutes: 10)),
        distanceMeters: 3000,
        durationSeconds: 600,
        avgSpeedMps: 5,
        maxSpeedMps: 7);

    // Open-Meteo: for every place asked, the hours asked, 20 km/h from the
    // east, 11 °C, gusts 30.
    final requests = <Uri>[];
    final weather = OpenMeteoClient(
      client: MockClient((r) async {
        requests.add(r.url);
        final q = r.url.queryParameters;
        final n = q['latitude']!.split(',').length;
        DateTime hour(String s) => DateTime.parse('$s:00Z');
        final from = hour(q['start_hour']!), to = hour(q['end_hour']!);
        final hours = to.difference(from).inHours + 1;
        Map<String, dynamic> place() => {
              'hourly_units': {
                'time': 'unixtime',
                'temperature_2m': '°C',
                'precipitation': 'mm',
                'wind_speed_10m': 'km/h',
                'wind_gusts_10m': 'km/h',
              },
              'hourly': {
                'time': [
                  for (var h = 0; h < hours; h++)
                    from.add(Duration(hours: h)).millisecondsSinceEpoch ~/
                        1000,
                ],
                'temperature_2m': List.filled(hours, 11.0),
                'precipitation': List.filled(hours, 0.0),
                'snowfall': List.filled(hours, 0.0),
                'weather_code': List.filled(hours, 3),
                'wind_speed_10m': List.filled(hours, 20.0),
                'wind_direction_10m': List.filled(hours, 90),
                'wind_gusts_10m': List.filled(hours, 30.0),
              },
            };
        return http.Response(
          jsonEncode(n == 1 ? place() : [for (var i = 0; i < n; i++) place()]),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      }),
    );

    final container = ProviderContainer(overrides: [
      appDatabaseProvider.overrideWithValue(db),
      locationServiceProvider.overrideWithValue(location),
      sensorServiceProvider.overrideWithValue(sensors),
      screenWakeServiceProvider.overrideWithValue(RecordingScreenWakeService()),
      recordingForegroundServiceProvider
          .overrideWithValue(const NoopRecordingForegroundService()),
      settingsStoreProvider.overrideWithValue(FakeSettingsStore()),
      bikeProfilesStoreProvider.overrideWithValue(FakeBikeProfilesStore()),
      weatherClientProvider.overrideWithValue(weather),
      rideWeatherPacingProvider
          .overrideWithValue(const RideWeatherPacing(pause: Duration.zero)),
    ]);
    addTearDown(container.dispose);
    // As main() does.
    container.listen(rideWeatherControllerProvider, (_, _) {});
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: const CycleApp(),
    ));
    await tester.pumpAndSettle();
    expect(requests, isEmpty); // off by default

    // Settings → Data → Weather for rides.
    await tester.tap(find.byKey(const Key('openSettingsButton')));
    await tester.pumpAndSettle();
    final toggle = find.byKey(const Key('rideWeatherSwitch'));
    await tester.scrollUntilVisible(toggle, 200);
    await tester.ensureVisible(toggle); // wholly, so the tap hits it
    await tester.pumpAndSettle();
    await tester.tap(toggle);
    await waitFor(
        tester,
        () => find
            .textContaining('Every ride has its weather')
            .evaluate()
            .isNotEmpty);
    // The June ride: from the archive, its hour, its two places on the
    // 0.02° grid with their heights.
    expect(requests, hasLength(1));
    final june1 = requests.single;
    expect(june1.host, 'historical-forecast-api.open-meteo.com');
    expect(june1.queryParameters['start_hour'], '2026-06-01T08:00');
    expect(june1.queryParameters['end_hour'], '2026-06-01T09:00');
    expect(june1.queryParameters['latitude'], '43.72,43.74');
    expect(june1.queryParameters['elevation'], '20,140');
    await tester.pageBack();
    await tester.pumpAndSettle();

    // A ride on the home screen: 500 m east into the wind, back west with
    // it.
    const lat = 43.7384, lon = 7.4246;
    final mLon = 111320 * math.cos(lat * math.pi / 180);
    var east = 0.0;
    final t0 = DateTime.now().toUtc();
    var s = 0;
    Future<void> ride(double dx, int fixes) async {
      for (var i = 0; i < fixes; i++) {
        east += dx;
        location.emit(GeoSample(
          latitude: lat,
          longitude: lon + east / mLon,
          time: t0.add(Duration(seconds: s++)),
          speedMps: 7,
          altitudeMeters: 40 + s * 0.1,
          accuracyMeters: 4,
        ));
        await tester.pump(const Duration(milliseconds: 30));
      }
      await tester.pumpAndSettle();
    }

    await ride(0, 3);
    await tester.tap(find.byKey(const Key('rideTimeTile')));
    await tester.pumpAndSettle();
    await ride(7, 72);
    await ride(-7, 72);
    await tester.tap(find.byKey(const Key('rideTimeTile')));
    await tester.pumpAndSettle();
    // Right after the stop: from the forecast API, which has the last hours.
    await waitFor(tester, () => requests.length == 2);
    expect(requests.last.host, 'api.open-meteo.com');
    expect(requests.last.queryParameters['hourly'], contains('wind_gusts_10m'));

    // The new ride's details.
    await tester.tap(find.byKey(const Key('openTracksButton')));
    await tester.pumpAndSettle();
    final newest = (await db.allTracks()).first;
    expect(newest.id, isNot(oldId));
    await tester.tap(find.byKey(Key('trackTile_${newest.id}')));
    await tester.pumpAndSettle();
    final card = find.byKey(const Key('rideWeatherCard'));
    await tester.scrollUntilVisible(card, 200,
        scrollable: find
            .descendant(
                of: find.byType(ListView), matching: find.byType(Scrollable))
            .first);
    await tester.pumpAndSettle();
    String text(String key) =>
        tester.widget<Text>(find.byKey(Key(key))).data!;
    expect(text('rideWeatherTemperature'), '11 °C');
    expect(text('rideWeatherWind'), 'Wind 20 km/h from E, gusts up to 30 km/h');
    expect(text('rideWeatherSides'),
        // The turn at the end may count as across.
        matches(RegExp(r'^Against you (4\d|5\d) % · (across \d{1,2} % · )?'
            r'behind (4\d|5\d) % of the time')));
    expect(text('rideWeatherRain'), 'Dry');

    // Its map: wind arrows along the track, with their key; a button hides
    // them.
    await tester.tap(find.byKey(const Key('rideTabMap')));
    await tester.pumpAndSettle();
    await waitFor(tester, () => find.byType(MapsforgeView).evaluate().isNotEmpty);
    expect(tester.widget<RideMap>(find.byType(RideMap)).weather, isNotNull);
    final legend = find.byKey(const Key('rideWindLegend'));
    expect(legend, findsOneWidget);
    expect(find.descendant(of: legend, matching: find.textContaining('Open-Meteo')),
        findsOneWidget);
    await tester.tap(find.byKey(const Key('rideMapWind')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('rideWindLegend')), findsNothing);
    await tester.tap(find.byKey(const Key('rideMapWind')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('rideWindLegend')), findsOneWidget);

    // A point picked on the profile tells its weather.
    await tester.tapAt(
        tester.getCenter(find.byKey(const Key('rideElevationChart'))));
    await tester.pumpAndSettle();
    expect(
        tester.widget<Text>(find.byKey(const Key('rideSelectionInfo'))).data,
        endsWith('· 11 °C · wind 20 km/h E'));
    // Only the two rides were asked for.
    expect(requests, hasLength(2));
  });
}
