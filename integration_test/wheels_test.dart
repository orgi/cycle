import 'dart:math' as math;

import 'package:cycle/app.dart';
import 'package:cycle/core/db/database.dart';
import 'package:cycle/core/metrics/power_estimate.dart';
import 'package:cycle/core/models/bike_kind.dart';
import 'package:cycle/core/models/bike_settings.dart';
import 'package:cycle/core/models/bike_tyre.dart';
import 'package:cycle/core/models/geo_sample.dart';
import 'package:cycle/core/services/bike_profiles/wheel_log_store.dart';
import 'package:cycle/core/services/recording_foreground_service.dart';
import 'package:cycle/core/weather/open_meteo.dart';
import 'package:cycle/features/dashboard/application/ride_providers.dart';
import 'package:cycle/features/power/application/power_providers.dart';
import 'package:cycle/features/sensors/application/sensor_providers.dart';
import 'package:cycle/features/settings/application/bike_profile_providers.dart';
import 'package:cycle/features/settings/application/settings_providers.dart';
import 'package:cycle/features/weather/application/weather_providers.dart';
import 'package:cycle/features/wheels/application/wheel_providers.dart';
import 'package:cycle/features/wheels/presentation/wheels_screen.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';

import '../test/support/fakes.dart';

/// Wheel sets on the real app: two sets made in the bike's settings (winter
/// wheels with spikes, their own wheel size and 1 kg more, put on; summer
/// wheels with the bike's own), the speed sensor's wheel size and the POWER
/// tile following the set on the bike; the switch made from the home
/// screen's bike chip mid-ride; the ride counted for the set on the bike
/// when it ended, in its power estimate and the sets' distances.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  Finder tile(String area, int row, int i) =>
      find.byKey(Key('homeTile_${area}_${row}_$i'));

  Future<void> tapVisible(WidgetTester tester, Finder f) async {
    await tester.scrollUntilVisible(f, 200,
        scrollable: find.byType(Scrollable).first);
    await tester.ensureVisible(f);
    await tester.pumpAndSettle();
    await tester.tap(f);
    await tester.pumpAndSettle();
  }

  testWidgets(
      'make two wheel sets, ride on the winter ones, switch from the bike '
      'chip: the wheel size and the watts follow; the ride counts for the set '
      'it ended on', (tester) async {
    final location = FakeLocationService();
    final sensors = FakeSensorService();
    final db = AppDatabase(NativeDatabase.memory());
    final bikes = FakeBikeProfilesStore(oneBike(const BikeSettings(
        kind: BikeKind.gravel,
        weightKg: 10,
        tyre: BikeTyre.gravel,
        wheelCircumferenceMeters: 2.2)));
    final wheels = MemoryWheelLogStore();
    addTearDown(location.dispose);
    addTearDown(sensors.dispose);
    addTearDown(db.close);
    // No weather (still air): the tiles must not go to the network.
    final weather = OpenMeteoClient(
        client: MockClient((_) async => http.Response('', 503)));
    var clock = DateTime.now().toUtc();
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
        wheelLogStoreProvider.overrideWithValue(wheels),
        weatherClientProvider.overrideWithValue(weather),
        powerClockProvider.overrideWithValue(() => clock),
      ],
      child: const CycleApp(),
    ));
    await tester.pumpAndSettle();
    expect(sensors.wheelCircumference, 2.2);

    // Settings → the bike's settings → Wheel sets.
    await tester.tap(find.byKey(const Key('openSettingsButton')));
    await tester.pumpAndSettle();
    await tapVisible(tester, find.byKey(const Key('activeBikeSettingsTile')));
    await tapVisible(tester, find.byKey(const Key('bikeWheelsTile')));
    expect(find.byType(WheelsScreen), findsOneWidget);

    Future<void> addSet(String name,
        {BikeTyre? tyre, String mm = '', String kg = '', bool on = true}) async {
      await tester.tap(find.byKey(const Key('wheelSetAdd')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('wheelSetName')), name);
      if (tyre != null) {
        await tester.tap(find.byKey(const Key('wheelSetTyre')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(Key('wheelSetTyre_${tyre.id}')).last);
        await tester.pumpAndSettle();
      }
      await tester.enterText(find.byKey(const Key('wheelSetCircumference')), mm);
      await tester.enterText(find.byKey(const Key('wheelSetExtraWeight')), kg);
      final putOn = find.byKey(const Key('wheelSetPutOnNow'));
      await tester.ensureVisible(putOn);
      await tester.pumpAndSettle();
      if (tester.widget<CheckboxListTile>(putOn).value != on) {
        await tester.tap(putOn);
        await tester.pumpAndSettle();
      }
      await tester.tap(find.byKey(const Key('wheelSetSave')));
      await tester.pumpAndSettle();
    }

    await addSet('Winter', tyre: BikeTyre.studded, mm: '2150', kg: '1');
    await addSet('Summer', on: false);
    final log = await wheels.load();
    final winter = log.sets.values.firstWhere((s) => s.name == 'Winter');
    final summer = log.sets.values.firstWhere((s) => s.name == 'Summer');
    expect(winter.tyre, BikeTyre.studded);
    expect(winter.circumferenceMeters, 2.15);
    expect(winter.extraWeightKg, 1);
    expect(log.liveEvents.single.setId, winter.id);
    expect(find.text('Winter · on the bike'), findsOneWidget);
    // The speed sensor counts with the winter wheels' size.
    expect(sensors.wheelCircumference, 2.15);

    // The bike's settings show what's on.
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('Winter on the bike · 0 km'), findsOneWidget);
    await tester.scrollUntilVisible(
        find.byKey(const Key('bikeTyreTile')), -200,
        scrollable: find.byType(Scrollable).first);
    expect(find.text('Spikes — Winter are on the bike'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.pageBack();
    await tester.pumpAndSettle();

    // MAX → POWER, in the editor.
    await tester.longPress(tile('top', 0, 0));
    await tester.pumpAndSettle();
    await tester.tap(tile('bottom', 1, 2));
    await tester.pumpAndSettle();
    final option = find.byKey(const Key('homeTileOption_est_power'));
    await tester.ensureVisible(option);
    await tester.pumpAndSettle();
    await tester.tap(option);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('homeEditDone')));
    await tester.pumpAndSettle();

    // Riding east on the flat at 7 m/s, a fix a second.
    const lat = 43.7384, lon = 7.4246;
    final mLon = 111320 * math.cos(lat * math.pi / 180);
    var east = 0.0;
    final t0 = clock;
    var s = 0;
    Future<void> ride(int fixes) async {
      for (var i = 0; i < fixes; i++) {
        east += 7;
        clock = t0.add(Duration(seconds: s++));
        location.emit(GeoSample(
          latitude: lat + (i.isEven ? 0 : 0.00001), // a metre of wander
          longitude: lon + east / mLon,
          time: clock,
          speedMps: 7,
          altitudeMeters: 40,
          accuracyMeters: 4,
        ));
        await tester.pump(const Duration(milliseconds: 50));
      }
      await tester.pumpAndSettle();
    }

    final power = find.byKey(const Key('estPowerTile'));
    double shown() => double.parse(tester
        .widgetList<Text>(find.descendant(of: power, matching: find.byType(Text)))
        .map((t) => t.data ?? '')
        .firstWhere((t) => RegExp(r'^\d+$').hasMatch(t)));
    double model(double massKg, double crr) => powerParts(
          speedMps: 7,
          massKg: massKg,
          cdaM2: BikeKind.gravel.cdaM2,
          crr: crr,
          densityKgM3: airDensity(temperatureC: null, altitudeMeters: 40),
        ).pedalW;

    await tester.tap(find.byKey(const Key('rideTimeTile')));
    await tester.pumpAndSettle();
    await ride(30);
    final onSpikes = model(75 + 11, BikeTyre.studded.crr);
    final onSummer = model(75 + 10, BikeTyre.gravel.crr);
    expect(onSpikes - onSummer, greaterThan(40));
    expect(shown(), closeTo(onSpikes, 6));

    // The bike chip: the wheels with one tap.
    await tester.tap(find.byKey(const Key('bikeProfileChip')));
    await tester.pumpAndSettle();
    expect(
        find.descendant(
            of: find.byKey(Key('wheelSetOption_${winter.id}')),
            matching: find.byIcon(Icons.check)),
        findsOneWidget);
    await tester.tap(find.byKey(Key('wheelSetOption_${summer.id}')));
    await tester.pumpAndSettle();
    expect(find.text('Summer on Bike now'), findsOneWidget);
    expect(sensors.wheelCircumference, 2.2); // the bike's own again
    await ride(10);
    expect(shown(), closeTo(onSummer, 6));

    // Stop. The ride ended on the summer wheels: it counts for them.
    await tester.tap(find.byKey(const Key('rideTimeTile')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('openTracksButton')));
    await tester.pumpAndSettle();
    final ride1 = (await db.allTracks()).single;
    await tester.tap(find.byKey(Key('trackTile_${ride1.id}')));
    await tester.pumpAndSettle();
    final card = find.byKey(const Key('ridePowerMade'));
    await tester.scrollUntilVisible(card, 200,
        scrollable: find
            .descendant(
                of: find.byType(ListView), matching: find.byType(Scrollable))
            .first);
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(card).data,
        startsWith('You 75 kg + bike 10 kg, gravel bike, Summer (gravel '
            'tyres) · '));
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.pageBack();
    await tester.pumpAndSettle();

    final stats = ProviderScope.containerOf(
            tester.element(find.byKey(const Key('rideTimeTile'))))
        .read(wheelStatsProvider);
    expect(stats[summer.id]!.meters, closeTo(ride1.distanceMeters, 1));
    expect(stats[winter.id]!.meters, 0);
  });
}
