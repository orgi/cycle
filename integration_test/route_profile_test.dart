import 'package:cycle/app.dart';
import 'package:cycle/core/db/database.dart';
import 'package:cycle/core/models/bike_settings.dart';
import 'package:cycle/core/models/geo_sample.dart';
import 'package:cycle/core/models/home_layout.dart';
import 'package:cycle/core/services/recording_foreground_service.dart';
import 'package:cycle/features/dashboard/application/ride_providers.dart';
import 'package:cycle/features/routing/application/follow_route_providers.dart';
import 'package:cycle/features/sensors/application/sensor_providers.dart';
import 'package:cycle/features/settings/application/bike_profile_providers.dart';
import 'package:cycle/features/settings/application/settings_providers.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';

import '../test/support/fakes.dart';

/// A route north from Monaco, a point every 0.0009° (~100 m): 40 m up at 8 %,
/// then 20 m down at 4 %.
final _hillGpx = '''<?xml version="1.0" encoding="UTF-8"?>
<gpx version="1.1" creator="test" xmlns="http://www.topografix.com/GPX/1/1">
  <trk><name>Hill test route</name><trkseg>
${[
  for (var i = 0; i <= 10; i++)
    '    <trkpt lat="${(43.73 + i * 0.0009).toStringAsFixed(4)}" lon="7.42">'
        '<ele>${50 + (i <= 5 ? i * 8 : 40 - (i - 5) * 4)}</ele></trkpt>',
].join('\n')}
  </trkseg></trk>
</gpx>''';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
      'following a route with heights: ROUTE shows the climb and distance to '
      'go and the gradient here, RIDE\'s gradient is the route\'s — the GPS '
      'heights stay flat — off the route it is the GPS\'s again, and riding '
      'the route the other way it is turned round',
      (tester) async {
    final location = FakeLocationService();
    final sensors = FakeSensorService();
    final db = AppDatabase(NativeDatabase.memory());
    final bikes = FakeBikeProfilesStore(oneBike(const BikeSettings(
      homeLayout: HomeLayout(top: [
        [HomeTile.time]
      ], bottom: [
        [HomeTile.routeProfile],
        [HomeTile.rideProfile],
      ]),
    )));
    final import = FakeRouteImportService(filesXml: {'hill': _hillGpx});
    addTearDown(location.dispose);
    addTearDown(sensors.dispose);
    addTearDown(db.close);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        locationServiceProvider.overrideWithValue(location),
        sensorServiceProvider.overrideWithValue(sensors),
        screenWakeServiceProvider
            .overrideWithValue(RecordingScreenWakeService()),
        appDatabaseProvider.overrideWithValue(db),
        recordingForegroundServiceProvider
            .overrideWithValue(const NoopRecordingForegroundService()),
        settingsStoreProvider.overrideWithValue(FakeSettingsStore()),
        bikeProfilesStoreProvider.overrideWithValue(bikes),
        routeImportServiceProvider.overrideWithValue(import),
      ],
      child: const CycleApp(),
    ));
    await tester.pumpAndSettle();
    expect(find.text('ROUTE'), findsNothing); // only while following

    Future<void> settle() async {
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      await tester.pumpAndSettle();
    }

    Future<void> menu(String item) async {
      await tester.tap(find.byKey(const Key('followRouteMenu')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(Key(item)));
      await settle();
    }

    // Follow it from the routes folder.
    await menu('followImportItem');
    await tester.tap(find.text('hill'));
    await settle();
    expect(find.text('ROUTE'), findsOneWidget);
    String header(String key) => tester.widget<Text>(find.byKey(Key(key))).data!;

    // Ride up it at 18 km/h, the GPS saying 100 m all the way.
    await tester.tap(find.byKey(const Key('rideTimeTile')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('rideState_recording')), findsOneWidget);
    final t0 = DateTime.now().toUtc();
    var s = 0;
    Future<void> fix(double lat, double lon) async {
      location.emit(GeoSample(
        latitude: lat,
        longitude: lon,
        time: t0.add(Duration(seconds: s++)),
        speedMps: 5,
        altitudeMeters: 100,
        accuracyMeters: 4,
      ));
      await tester.pump(const Duration(milliseconds: 20));
    }

    for (var i = 0; i <= 40; i++) {
      await fix(43.73 + i * 0.000045, 7.42); // 5.0 m a fix
    }
    await tester.pumpAndSettle();
    // 200 m in: 16 m of the 40 climbed, 800 m left, on 8 %.
    expect(header('routeProfileClimb'), '↑ 24');
    expect(header('routeProfileLeft'), '0.80');
    expect(header('routeProfileGrade'), '8');
    expect(header('rideProfileGrade'), '8');
    expect(header('rideProfileClimb'), '0'); // the GPS's: flat

    // Over the top and 100 m down: 4 % down, nothing left to climb.
    for (var i = 41; i <= 140; i++) {
      await fix(43.73 + i * 0.000045, 7.42);
    }
    await tester.pumpAndSettle();
    expect(header('routeProfileClimb'), '↑ 0');
    expect(header('routeProfileGrade'), '-4');
    expect(header('rideProfileGrade'), '-4');

    // Off to the east, 100 m beside the route: its gradient isn't the
    // road's; RIDE shows the GPS's (flat) again.
    for (var k = 1; k <= 20; k++) {
      await fix(43.73 + 140 * 0.000045, 7.42 + k * 0.0000621); // 5 m east
    }
    await tester.pumpAndSettle();
    expect(header('routeProfileGrade'), '—');
    expect(header('rideProfileGrade'), '0');

    // Back onto the route and down the hill it climbs: riding it the other
    // way, the gradient is turned round.
    for (var k = 19; k >= 0; k--) {
      await fix(43.73 + 140 * 0.000045, 7.42 + k * 0.0000621);
    }
    for (var i = 139; i >= 40; i--) {
      await fix(43.73 + i * 0.000045, 7.42);
    }
    await tester.pumpAndSettle();
    expect(header('routeProfileGrade'), '-8');
    expect(header('rideProfileGrade'), '-8');
    expect(tester.takeException(), isNull);

    await tester.tap(find.byKey(const Key('rideTimeTile')));
    await tester.pumpAndSettle();
    await menu('followClearItem');
  });
}
