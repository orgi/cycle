import 'package:cycle/app.dart';
import 'package:cycle/core/db/database.dart';
import 'package:cycle/core/models/geo_sample.dart';
import 'package:cycle/core/models/home_layout.dart';
import 'package:cycle/core/services/recording_foreground_service.dart';
import 'package:cycle/features/dashboard/application/ride_providers.dart';
import 'package:cycle/features/sensors/application/sensor_providers.dart';
import 'package:cycle/features/settings/application/bike_profile_providers.dart';
import 'package:cycle/features/settings/application/settings_providers.dart';
import 'package:cycle/features/map/presentation/elevation_profile_strip.dart';
import 'package:cycle/features/tracks/presentation/widgets/speed_color.dart';
import 'package:drift/native.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import '../test/support/fakes.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  Finder tile(String area, int row, int i) =>
      find.byKey(Key('homeTile_${area}_${row}_$i'));

  Future<void> choose(WidgetTester tester, String key) async {
    final f = find.byKey(Key(key));
    await tester.ensureVisible(f);
    await tester.pumpAndSettle();
    await tester.tap(f);
    await tester.pumpAndSettle();
  }

  testWidgets(
      'edit the home screen on the map: AVG/MAX instead of AVG, CLIMB instead '
      'of MAX, SPEED removed (TIME stays), the ride\'s elevation profile '
      'added — then a climbing ride, started and stopped on TIME, fills them: '
      'the profile in speed colours with its height, climb and gradient',
      (tester) async {
    final location = FakeLocationService();
    final sensors = FakeSensorService();
    final db = AppDatabase(NativeDatabase.memory());
    final bikes = FakeBikeProfilesStore(oneBike());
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
      ],
      child: const CycleApp(),
    ));
    await tester.pumpAndSettle();
    expect(find.text('MAX'), findsOneWidget);

    // Long-press a tile: the app bar turns into the editor's.
    await tester.longPress(tile('top', 0, 0));
    await tester.pumpAndSettle();
    expect(find.text('Layout for Bike'), findsOneWidget);
    expect(find.byKey(const Key('openSettingsButton')), findsNothing);

    // AVG → AVG/MAX, MAX → CLIMB.
    await tester.tap(tile('bottom', 1, 1));
    await tester.pumpAndSettle();
    await choose(tester, 'homeTileOption_avg_max');
    expect(find.byKey(const Key('avgMaxTile')), findsOneWidget);
    await tester.tap(tile('bottom', 1, 2));
    await tester.pumpAndSettle();
    await choose(tester, 'homeTileOption_climb');
    expect(find.text('CLIMB'), findsOneWidget);

    // Onto the bin: TIME stays (it starts and stops a ride), SPEED goes.
    Future<void> toBin(Finder f) async {
      final g = await tester.startGesture(tester.getCenter(f));
      await g.moveBy(const Offset(0, 20));
      await tester.pump();
      await g.moveTo(tester.getCenter(find.byKey(const Key('homeBin'))));
      await tester.pump();
      await g.up();
      await tester.pumpAndSettle();
    }

    await toBin(tile('top', 0, 1));
    expect(find.text('TIME'), findsOneWidget);
    await toBin(tile('top', 0, 0));
    expect(find.text('SPEED'), findsNothing);

    // GRADE beside TIME, with the row's "+".
    await tester.tap(find.byKey(const Key('homeRowAdd_top_0')));
    await tester.pumpAndSettle();
    await choose(tester, 'homeTileOption_grade');
    expect(find.byKey(const Key('gradeTile')), findsOneWidget);

    // A row with the ride's profile below DIST/AVG/CLIMB.
    await tester.tap(find.byKey(const Key('homeNewRow_bottom_2')));
    await tester.pumpAndSettle();
    await choose(tester, 'homeTileOption_ride_profile');

    await tester.tap(find.byKey(const Key('homeEditDone')));
    await tester.pumpAndSettle();
    expect(find.text('Radl'), findsOneWidget); // the normal app bar again
    expect(find.text('Starts with the ride'), findsOneWidget);
    expect(find.text('MAX'), findsNothing);
    expect(find.text('GRADE'), findsNWidgets(2)); // the tile, the profile's
    final saved = (await bikes.load()).profiles.single.settings!.homeLayout;
    expect(saved.top, [
      [HomeTile.time, HomeTile.grade]
    ]);
    expect(saved.bottom.skip(1), [
      [HomeTile.distance, HomeTile.avgMaxSpeed, HomeTile.climb],
      [HomeTile.rideProfile],
    ]);

    // Ride 60 m up a hill at 18 km/h, 5 m a second: 20 %. Then on, flat.
    await tester.tap(find.byKey(const Key('rideTimeTile')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('rideState_recording')), findsOneWidget);
    String header(String key) => tester.widget<Text>(find.byKey(Key(key))).data!;
    Finder inGrade(String text) => find.descendant(
        of: find.byKey(const Key('gradeTile')), matching: find.text(text));
    expect(inGrade('—'), findsOneWidget); // no 90 m ridden yet
    final t0 = DateTime.now().toUtc();
    for (var s = 0; s < 100; s++) {
      location.emit(GeoSample(
        latitude: 43.73 + s * 0.000045, // 5.0 m
        longitude: 7.42,
        time: t0.add(Duration(seconds: s)),
        speedMps: 5,
        altitudeMeters: 100 + (s < 60 ? s : 60).toDouble(),
        accuracyMeters: 4,
      ));
      await tester.pump(const Duration(milliseconds: 20));
      if (s == 59) {
        await tester.pumpAndSettle();
        expect(header('rideProfileGrade'), '20');
        expect(inGrade('20'), findsOneWidget);
        expect(inGrade('GPS'), findsOneWidget);
      }
    }
    await tester.pumpAndSettle();
    // CLIMB, the tile and the profile's (smoothed, all in).
    expect(find.text('60'), findsNWidgets(2));
    expect(header('rideProfileClimb'), '60');
    expect(header('rideProfileElev'), '160');
    expect(header('rideProfileGrade'), '0'); // 200 m flat since
    expect(inGrade('0'), findsOneWidget);
    expect(find.text('Starts with the ride'), findsNothing);
    // The profile in the ride's speed colour (18 km/h all the way).
    final chart = tester
        .widget<CustomPaint>(find.byKey(const Key('elevationProfileChart')))
        .painter! as ProfilePainter;
    expect(chart.speedBands, isNotEmpty);
    expect(chart.speedBands.map((b) => b.argb).toSet(), {speedColorArgb(18)});
    // AVG/MAX: AVG big, MAX on the label line — both 18 km/h (the fixes
    // are 5.004 m apart, so AVG reads 18.01).
    final avgMax = find.byKey(const Key('avgMaxTile'));
    Finder inAvgMax(RegExp text) => find.descendant(
        of: avgMax,
        matching: find.byWidgetPredicate(
            (w) => w is Text && text.hasMatch(w.data ?? '')));
    expect(inAvgMax(RegExp(r'^18\.0\d$')), findsOneWidget);
    expect(inAvgMax(RegExp(r'^MAX 18\.0\d$')), findsOneWidget);

    await tester.tap(find.byKey(const Key('rideTimeTile')));
    await tester.pumpAndSettle();
  });
}
