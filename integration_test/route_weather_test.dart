import 'dart:convert';

import 'package:cycle/app.dart';
import 'package:cycle/core/db/database.dart';
import 'package:cycle/core/models/home_layout.dart';
import 'package:cycle/core/services/recording_foreground_service.dart';
import 'package:cycle/core/utils/format.dart';
import 'package:cycle/core/weather/open_meteo.dart';
import 'package:cycle/features/dashboard/application/ride_providers.dart';
import 'package:cycle/features/sensors/application/sensor_providers.dart';
import 'package:cycle/features/settings/application/bike_profile_providers.dart';
import 'package:cycle/features/settings/application/settings_providers.dart';
import 'package:cycle/features/weather/application/weather_providers.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';

import '../test/support/fakes.dart';

/// The WEATHER tile on the real home screen: a followed route, the tile
/// added in the layout editor, the forecast along it from an
/// Open-Meteo-shaped answer (through the real client and parser), the
/// details with a later departure, and the follow menu's way there.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  Future<void> choose(WidgetTester tester, String key) async {
    final f = find.byKey(Key(key));
    await tester.ensureVisible(f);
    await tester.pumpAndSettle();
    await tester.tap(f);
    await tester.pumpAndSettle();
  }

  testWidgets('weather along the demo route: rain all the way, and the '
      'details', (tester) async {
    final location = FakeLocationService();
    final sensors = FakeSensorService();
    final db = AppDatabase(NativeDatabase.memory());
    final bikes = FakeBikeProfilesStore(oneBike());
    addTearDown(location.dispose);
    addTearDown(sensors.dispose);
    addTearDown(db.close);
    // Open-Meteo: rain, 9 °C, a southerly wind, every hour from the one
    // before now, at every point asked for.
    final requests = <Uri>[];
    final weather = OpenMeteoClient(
      client: MockClient((r) async {
        requests.add(r.url);
        final n = r.url.queryParameters['latitude']!.split(',').length;
        final hours = int.parse(r.url.queryParameters['forecast_hours']!) + 1;
        final now = DateTime.now().toUtc();
        final first = DateTime.utc(
          now.year,
          now.month,
          now.day,
          now.hour,
        ).subtract(const Duration(hours: 1));
        final entry = {
          'hourly_units': {
            'time': 'unixtime',
            'temperature_2m': '°C',
            'precipitation': 'mm',
            'precipitation_probability': '%',
            'snowfall': 'cm',
            'weather_code': 'wmo code',
            'wind_speed_10m': 'km/h',
            'wind_direction_10m': '°',
          },
          'hourly': {
            'time': [
              for (var h = 0; h < hours; h++)
                first.add(Duration(hours: h)).millisecondsSinceEpoch ~/ 1000,
            ],
            'temperature_2m': List.filled(hours, 9.2),
            'precipitation': List.filled(hours, 0.8),
            'precipitation_probability': List.filled(hours, 70),
            'snowfall': List.filled(hours, 0.0),
            'weather_code': List.filled(hours, 61),
            'wind_speed_10m': List.filled(hours, 15.0),
            'wind_direction_10m': List.filled(hours, 180),
          },
        };
        return http.Response.bytes(
          utf8.encode(jsonEncode(n == 1 ? entry : List.filled(n, entry))),
          200,
        );
      }),
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          locationServiceProvider.overrideWithValue(location),
          sensorServiceProvider.overrideWithValue(sensors),
          screenWakeServiceProvider.overrideWithValue(
            RecordingScreenWakeService(),
          ),
          appDatabaseProvider.overrideWithValue(db),
          recordingForegroundServiceProvider.overrideWithValue(
            const NoopRecordingForegroundService(),
          ),
          settingsStoreProvider.overrideWithValue(FakeSettingsStore()),
          bikeProfilesStoreProvider.overrideWithValue(bikes),
          weatherClientProvider.overrideWithValue(weather),
        ],
        child: const CycleApp(),
      ),
    );
    await tester.pumpAndSettle();

    // Follow the demo route (6.4 km round Monaco).
    await tester.tap(find.byKey(const Key('followRouteMenu')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('followDemoItem')));
    await tester.pumpAndSettle();
    expect(requests, isEmpty); // no WEATHER tile, no sheet: nothing asked

    // A row of its own for WEATHER, in the editor.
    await tester.longPress(find.byKey(const Key('homeTile_top_0_0')));
    await tester.pumpAndSettle();
    await choose(tester, 'homeNewRow_top_1');
    await choose(tester, 'homeTileOption_route_weather');
    await tester.tap(find.byKey(const Key('homeEditDone')));
    await tester.pumpAndSettle();
    final saved = (await bikes.load()).profiles.single.settings!.homeLayout;
    expect(saved.top[1], [HomeTile.routeWeather]);

    // The forecast along the route: one request, the route's points on the
    // ~2 km grid, each cell once (no heights: the demo route has none).
    final caption = find.byKey(const Key('routeWeatherCaption'));
    for (var i = 0; i < 50 && tester.widget<Text>(caption).data!.isEmpty; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(tester.widget<Text>(caption).data, 'Rain to the end');
    expect(requests, hasLength(1));
    final q = requests.single.queryParameters;
    // Stops at 0, 5 and 6.4 km — all in one ~2 km cell (Monaco is small):
    // asked for once.
    expect(q['latitude']!.split(','), hasLength(1));
    for (final v in [
      ...q['latitude']!.split(','),
      ...q['longitude']!.split(','),
    ]) {
      final steps = double.parse(v) / 0.02;
      expect((steps - steps.round()).abs(), lessThan(1e-6), reason: v);
    }
    expect(q.containsKey('elevation'), isFalse);
    expect(q['forecast_hours'], '48');
    expect(find.byKey(const Key('routeWeatherChart')), findsOneWidget);
    expect(find.text('9°C'), findsOneWidget);
    expect(find.text('Open-Meteo'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // A tap: stop by stop, leaving now from the start at 25 km/h.
    await tester.tap(find.byKey(const Key('routeWeatherTile')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('routeWeatherSheet')), findsOneWidget);
    expect(find.text('Here'), findsOneWidget);
    expect(find.byIcon(Icons.umbrella_outlined), findsNWidgets(3));
    expect(find.textContaining('0.8 mm · 70 %'), findsNWidgets(3));
    expect(find.textContaining('Times at 25 km/h'), findsOneWidget);
    // Leaving in two hours: the times move on.
    String inTwoHours() =>
        formatClock(DateTime.now().add(const Duration(hours: 2)));
    final before = inTwoHours();
    await tester.tap(find.byKey(const Key('routeDeparture_in2h')));
    await tester.pumpAndSettle();
    final pace = tester
        .widget<Text>(find.byKey(const Key('routeWeatherPace')))
        .data!;
    expect(
      pace.startsWith('Leaving $before from the start') ||
          pace.startsWith('Leaving ${inTwoHours()} from the start'),
      isTrue,
      reason: pace,
    );
    expect(find.text('Weather data by Open-Meteo.com'), findsOneWidget);
    await tester.tapAt(const Offset(10, 100)); // closes the sheet
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('routeWeatherSheet')), findsNothing);

    // The follow menu leads there too; the forecast isn't asked again.
    await tester.tap(find.byKey(const Key('followRouteMenu')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('followWeatherItem')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('routeWeatherSheet')), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const Key('routeWeatherSheet')),
        matching: find.text('Monaco loop'),
      ),
      findsOneWidget,
    );
    expect(requests, hasLength(1));
    expect(tester.takeException(), isNull);
  });
}
