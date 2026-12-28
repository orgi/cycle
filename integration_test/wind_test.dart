import 'dart:math' as math;

import 'package:cycle/app.dart';
import 'package:cycle/core/db/database.dart';
import 'package:cycle/core/models/geo_sample.dart';
import 'package:cycle/core/models/home_layout.dart';
import 'package:cycle/core/services/recording_foreground_service.dart';
import 'package:cycle/core/weather/open_meteo.dart';
import 'package:cycle/features/dashboard/application/ride_providers.dart';
import 'package:cycle/features/map/presentation/live_track_marker.dart';
import 'package:cycle/features/map/presentation/map_screen.dart';
import 'package:cycle/features/sensors/application/sensor_providers.dart';
import 'package:cycle/features/settings/application/bike_profile_providers.dart';
import 'package:cycle/features/settings/application/settings_providers.dart';
import 'package:cycle/features/weather/application/weather_providers.dart';
import 'package:cycle/features/weather/presentation/wind_arrow.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';

import '../test/support/fakes.dart';

/// The WIND tile on the real home screen: added in the layout editor, the
/// wind from an Open-Meteo-shaped answer (through the real client and
/// parser), the side it hits the rider from as they ride east, then west.
/// The TEMP/WIND tile beside it shows the same on its label line, and the
/// wind arrow beside the location dot (from the layers menu) where it blows,
/// north up — all from the same request. Colours by how much of the wind is
/// into the face or from behind: a strong one full red/green, across neutral.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  Finder tile(String area, int row, int i) =>
      find.byKey(Key('homeTile_${area}_${row}_$i'));

  testWidgets(
      'add WIND and TEMP/WIND, switch on the wind arrow at the dot: red '
      'riding into an easterly, green with it behind, neutral across; the '
      'dot\'s arrow points west', (
    tester,
  ) async {
    final location = FakeLocationService();
    final sensors = FakeSensorService();
    final db = AppDatabase(NativeDatabase.memory());
    final bikes = FakeBikeProfilesStore(oneBike());
    addTearDown(location.dispose);
    addTearDown(sensors.dispose);
    addTearDown(db.close);
    final requests = <Uri>[];
    final weather = OpenMeteoClient(
      client: MockClient((r) async {
        requests.add(r.url);
        final now = DateTime.now().toUtc();
        final step = now.subtract(Duration(minutes: now.minute % 15));
        return http.Response(
          '{"current_units":{"time":"unixtime","temperature_2m":"°C",'
          '"wind_speed_10m":"km/h","wind_direction_10m":"°",'
          '"wind_gusts_10m":"km/h"},"current":{"time":'
          '${step.millisecondsSinceEpoch ~/ 1000},"interval":900,'
          '"temperature_2m":11.0,"wind_speed_10m":25.2,'
          '"wind_direction_10m":90,"wind_gusts_10m":35.0}}',
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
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

    // AVG → WIND, in the editor.
    await tester.longPress(tile('top', 0, 0));
    await tester.pumpAndSettle();
    await tester.tap(tile('bottom', 1, 1));
    await tester.pumpAndSettle();
    final option = find.byKey(const Key('homeTileOption_wind'));
    await tester.ensureVisible(option);
    await tester.pumpAndSettle();
    await tester.tap(option);
    await tester.pumpAndSettle();
    // MAX → TEMP/WIND.
    await tester.tap(tile('bottom', 1, 2));
    await tester.pumpAndSettle();
    final air = find.byKey(const Key('homeTileOption_temp_wind'));
    await tester.ensureVisible(air);
    await tester.pumpAndSettle();
    await tester.tap(air);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('homeEditDone')));
    await tester.pumpAndSettle();
    final saved = (await bikes.load()).profiles.single.settings!.homeLayout;
    expect(saved.bottom[1], [
      HomeTile.distance,
      HomeTile.wind,
      HomeTile.tempWind,
    ]);
    // The wind arrow on the map, from the layers menu.
    await tester.tap(find.byKey(const Key('mapLayersMenu')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('windArrowToggleItem')));
    await tester.pumpAndSettle();

    // Riding at 25 km/h, a fix a second, [dx] metres east (or [dy] north)
    // each.
    const lat = 43.7384, lon = 7.4246;
    final mLon = 111320 * math.cos(lat * math.pi / 180);
    var east = 0.0, north = 0.0;
    final t0 = DateTime.now().toUtc();
    var s = 0;
    Future<void> ride(double dx, int fixes, {double dy = 0}) async {
      for (var i = 0; i < fixes; i++) {
        east += dx;
        north += dy;
        location.emit(
          GeoSample(
            latitude: lat + north / 111320,
            longitude: lon + east / mLon,
            time: t0.add(Duration(seconds: s++)),
            speedMps: 7,
            altitudeMeters: 40,
            accuracyMeters: 4,
          ),
        );
        await tester.pump(const Duration(milliseconds: 50));
      }
      await tester.pumpAndSettle();
    }

    final windTile = find.byKey(const Key('windTile'));
    final arrow = find.byKey(const Key('windArrow'));
    // A ride, so the track is drawn (the arrow at the dot keeps off it).
    await tester.tap(find.byKey(const Key('rideTimeTile')));
    await tester.pumpAndSettle();
    await ride(7, 6);
    for (
      var i = 0;
      i < 50 &&
          find
              .descendant(of: windTile, matching: find.text('25'))
              .evaluate()
              .isEmpty;
      i++
    ) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    // WIND, TEMP/WIND and the map arrow: one request.
    expect(requests, hasLength(1));
    expect(
      requests.single.queryParameters['current'],
      'temperature_2m,wind_speed_10m,wind_direction_10m,wind_gusts_10m',
    );
    expect(
      find.descendant(of: windTile, matching: find.text('25')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: windTile, matching: find.text('Open-Meteo')),
      findsOneWidget,
    );
    final airTile = find.byKey(const Key('tempWindTile'));
    final airArrow = find.byKey(const Key('tempWindArrow'));
    for (final t in ['TEMP', '11', '°C', '25 km/h']) {
      expect(
        find.descendant(of: airTile, matching: find.text(t)),
        findsOneWidget,
        reason: t,
      );
    }
    // Its credit is on the map's credit line (no room on the tile).
    expect(
      find.descendant(of: airTile, matching: find.text('Open-Meteo')),
      findsNothing,
    );
    expect(find.byKey(const Key('weatherCredit')), findsOneWidget);
    // The arrow at the dot: where the easterly blows, north up — west.
    final dot =
        (tester.state(find.byType(MapScreen)) as dynamic).locationDot
            as LivePositionMarker;
    expect(dot.wind!.towardDegrees, 270);
    expect(dot.wind!.label, '25 km/h');
    // East into an easterly: red, blowing at the rider.
    await ride(7, 1);
    expect(tester.widget<WindArrow>(arrow).color, kHeadwindColor);
    expect(tester.widget<WindArrow>(airArrow).color, kHeadwindColor);
    expect(
      tester.widget<WindArrow>(airArrow).degrees,
      tester.widget<WindArrow>(arrow).degrees,
    );
    expect(dot.wind!.colorArgb, kHeadwindColor.toARGB32());
    expect(dot.wind!.towardDegrees, 270);
    // Beside the way, right of it (south), not on the road ahead (east) —
    // where it went on the wind's side.
    expect(dot.windSpot, 180);
    // Pointing down: at the rider (± a degree of GPS bearing).
    expect(
      math.cos(tester.widget<WindArrow>(arrow).degrees * math.pi / 180),
      closeTo(-1, 1e-3),
    );

    // Turned round, west: from behind.
    await ride(-7, 6);
    expect(tester.widget<WindArrow>(arrow).color, kTailwindColor);
    expect(tester.widget<WindArrow>(airArrow).color, kTailwindColor);
    // The dot's still points west — it's north up, not the way ahead.
    expect(dot.wind!.colorArgb, kTailwindColor.toARGB32());
    expect(dot.wind!.towardDegrees, 270);
    // Pointing up: forward.
    expect(
      math.cos(tester.widget<WindArrow>(arrow).degrees * math.pi / 180),
      closeTo(1, 1e-3),
    );

    // A tap: the details, with how much of it is pushing.
    await tester.tap(windTile);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('weatherInfoSheet')), findsOneWidget);
    expect(
      tester.widget<Text>(find.byKey(const Key('weatherWindText'))).data,
      'Wind 25 km/h from E, gusts 35 km/h. '
      'Riding W: from behind (25 km/h pushing).',
    );
    await tester.tapAt(const Offset(10, 10)); // close the sheet
    await tester.pumpAndSettle();

    // Turned north: straight across — neutral (± a degree of GPS bearing,
    // a few tenths of a km/h along the way), the dot's white.
    await ride(0, 6, dy: 7);
    void neutral(Color c, double alpha) {
      expect(c.r, closeTo(1, 0.03));
      expect(c.g, closeTo(1, 0.03));
      expect(c.b, closeTo(1, 0.1));
      expect(c.a, closeTo(alpha, 0.03));
    }

    neutral(tester.widget<WindArrow>(arrow).color, kCalmWindColor.a);
    neutral(Color(dot.wind!.colorArgb), 1);
    // South of the dot is the track now: right of the new way instead.
    expect(dot.windSpot, 90);

    // Off again from the layers menu: no arrow at the dot.
    await tester.tap(find.byKey(const Key('mapLayersMenu')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('windArrowToggleItem')));
    await tester.pumpAndSettle();
    expect(dot.wind, isNull);
    expect(requests, hasLength(1));
    expect(tester.takeException(), isNull);
  });
}
