import 'dart:math' as math;

import 'package:cycle/app.dart';
import 'package:cycle/features/dashboard/presentation/widgets/metric_tile.dart';
import 'package:cycle/core/db/database.dart';
import 'package:cycle/core/metrics/power_estimate.dart';
import 'package:cycle/core/models/bike_kind.dart';
import 'package:cycle/core/models/bike_tyre.dart';
import 'package:cycle/core/models/geo_sample.dart';
import 'package:cycle/core/models/home_layout.dart';
import 'package:cycle/core/services/recording_foreground_service.dart';
import 'package:cycle/core/weather/open_meteo.dart';
import 'package:cycle/features/dashboard/application/ride_providers.dart';
import 'package:cycle/features/power/application/power_providers.dart';
import 'package:cycle/features/power/presentation/power_info_sheet.dart';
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

/// The power estimate on the real app: the rider's weight in Settings, the
/// bike's kind, tyres (spikes: they roll ~40 W harder here than the kind's
/// typical tyres, well outside the tolerance) and weight in its settings, the POWER tile added in the
/// editor; a ride up a 5 % hill into an easterly (the wind from an
/// Open-Meteo-shaped answer through the real client), the tile and its sheet
/// showing what it's made of; back down with the wind, 0 W; the ride's
/// details with its estimate.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  Finder tile(String area, int row, int i) =>
      find.byKey(Key('homeTile_${area}_${row}_$i'));

  Future<void> waitFor(WidgetTester tester, bool Function() done) async {
    for (var i = 0; i < 150 && !done(); i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(done(), isTrue, reason: 'timed out');
  }

  Future<void> tapVisible(WidgetTester tester, Finder f) async {
    await tester.scrollUntilVisible(f, 200,
        scrollable: find.byType(Scrollable).first);
    await tester.ensureVisible(f);
    await tester.pumpAndSettle();
    await tester.tap(f);
    await tester.pumpAndSettle();
  }

  Future<void> enterWeight(WidgetTester tester, String field, String kg) async {
    await tester.enterText(find.byKey(Key(field)), kg);
    await tester.tap(find.byKey(Key('${field}Save')));
    await tester.pumpAndSettle();
  }

  testWidgets(
      'set the weights and the bike, add POWER: up a 5 % hill into the wind '
      'the model\'s watts, down with it 0; the ride\'s estimate', (
    tester,
  ) async {
    final location = FakeLocationService();
    final sensors = FakeSensorService();
    final db = AppDatabase(NativeDatabase.memory());
    final bikes = FakeBikeProfilesStore(oneBike());
    final settings = FakeSettingsStore();
    addTearDown(location.dispose);
    addTearDown(sensors.dispose);
    addTearDown(db.close);
    final requests = <Uri>[];
    // The estimate's clock runs on the fixes' own time: the test sends a
    // second's fixes every 50 ms, and on the wall clock riding off would
    // look like a sprint.
    var clock = DateTime.now().toUtc();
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
          settingsStoreProvider.overrideWithValue(settings),
          bikeProfilesStoreProvider.overrideWithValue(bikes),
          weatherClientProvider.overrideWithValue(weather),
          powerClockProvider.overrideWithValue(() => clock),
        ],
        child: const CycleApp(),
      ),
    );
    await tester.pumpAndSettle();

    // Settings → Bikes: your weight, then the bike's kind, tyres and weight.
    await tester.tap(find.byKey(const Key('openSettingsButton')));
    await tester.pumpAndSettle();
    await tapVisible(tester, find.byKey(const Key('riderWeightTile')));
    await enterWeight(tester, 'riderWeightField', '80');
    expect((await settings.load()).riderWeightKg, 80);
    await tapVisible(tester, find.byKey(const Key('activeBikeSettingsTile')));
    await tapVisible(tester, find.byKey(const Key('bikeKindTile')));
    await tester.tap(find.byKey(const Key('bikeKind_trekking')));
    await tester.pumpAndSettle();
    await tapVisible(tester, find.byKey(const Key('bikeTyreTile')));
    // The last option: the dialog scrolls on the small emulator.
    await tester.ensureVisible(find.byKey(const Key('bikeTyre_studded')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('bikeTyre_studded')));
    await tester.pumpAndSettle();
    expect(find.text('Spikes — Studded winter tyres'), findsOneWidget);
    await tapVisible(tester, find.byKey(const Key('bikeWeightTile')));
    await enterWeight(tester, 'bikeWeightField', '13');
    final bike = (await bikes.load()).profiles.single.settings!;
    expect(bike.kind, BikeKind.trekking);
    expect(bike.tyre, BikeTyre.studded);
    expect(bike.weightKg, 13);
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
    expect((await bikes.load()).profiles.single.settings!.homeLayout.bottom[1],
        [HomeTile.distance, HomeTile.avgSpeed, HomeTile.estPower]);

    // Riding at 7 m/s, a fix a second, [dx] metres east and [dz] up each.
    const lat = 43.7384, lon = 7.4246;
    final mLon = 111320 * math.cos(lat * math.pi / 180);
    var east = 0.0, height = 40.0;
    final t0 = clock;
    var s = 0;
    Future<void> ride(double dx, int fixes, {double dz = 0}) async {
      for (var i = 0; i < fixes; i++) {
        east += dx;
        height += dz;
        clock = t0.add(Duration(seconds: s++));
        location.emit(GeoSample(
          latitude: lat,
          longitude: lon + east / mLon,
          time: clock,
          speedMps: dx == 0 ? 0 : 7,
          altitudeMeters: height,
          accuracyMeters: 4,
        ));
        await tester.pump(const Duration(milliseconds: 50));
      }
      await tester.pumpAndSettle();
    }

    final power = find.byKey(const Key('estPowerTile'));
    String shown() => tester
        .widgetList<Text>(find.descendant(of: power, matching: find.byType(Text)))
        .map((t) => t.data ?? '')
        .firstWhere((t) => RegExp(r'^(\d+|—)$').hasMatch(t));

    await ride(0, 3);
    expect(shown(), '0'); // standing
    await tester.tap(find.byKey(const Key('rideTimeTile')));
    await tester.pumpAndSettle();
    // Up 5 % (0.35 m every 7 m), into the 25 km/h easterly.
    await ride(7, 40, dz: 0.35);
    await waitFor(tester, () => requests.isNotEmpty);
    await ride(7, 6, dz: 0.35); // a few fixes with the wind known
    expect(requests, hasLength(1)); // the TEMP/WIND tiles' request
    double model(double crr) => powerParts(
          speedMps: 7,
          massKg: 93,
          cdaM2: BikeKind.trekking.cdaM2,
          crr: crr,
          gradePercent: 5,
          headwindMps: 25.2 / 3.6 * kWindAtRider,
          densityKgM3: airDensity(temperatureC: 11, altitudeMeters: height),
        ).pedalW;
    final want = model(BikeTyre.studded.crr); // ~630 W
    expect(want - model(BikeKind.trekking.crr), greaterThan(30));
    expect(double.parse(shown()), closeTo(want, 12));
    expect(find.descendant(of: power, matching: find.text('est.')),
        findsOneWidget);
    // The weather's credit on the map's line: the estimate uses its wind.
    expect(find.byKey(const Key('weatherCredit')), findsOneWidget);

    // The sheet: what it's made of.
    await tester.tap(power);
    await tester.pumpAndSettle();
    expect(find.byType(PowerInfoSheet), findsOneWidget);
    expect(find.textContaining('gradient 5 % (from the GPS)'), findsOneWidget);
    expect(find.textContaining('14 km/h of wind against you at your height'),
        findsOneWidget);
    expect(find.text('You: 80 kg'), findsOneWidget);
    expect(find.text('Bike: Trekking / fitness, spiked tyres, 13 kg'),
        findsOneWidget);
    // (On the small emulator the sheet covers nearly the whole screen.)
    Navigator.of(tester.element(find.byType(PowerInfoSheet))).pop();
    await tester.pumpAndSettle();
    expect(find.byType(PowerInfoSheet), findsNothing);

    // Back down 5 % with the wind behind: the legs put in nothing.
    await ride(-7, 40, dz: -0.35);
    expect(shown(), '0');

    // The ride's estimate in its details (no ride weather: still air).
    await tester.tap(find.byKey(const Key('rideTimeTile')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('openTracksButton')));
    await tester.pumpAndSettle();
    final ride1 = (await db.allTracks()).single;
    await tester.tap(find.byKey(Key('trackTile_${ride1.id}')));
    await tester.pumpAndSettle();
    final card = find.byKey(const Key('ridePowerCard'));
    await tester.scrollUntilVisible(card, 200,
        scrollable: find
            .descendant(
                of: find.byType(ListView), matching: find.byType(Scrollable))
            .first);
    await tester.pumpAndSettle();
    String text(String key) => tester.widget<Text>(find.byKey(Key(key))).data!;
    // The estimate's numbers: tiles like the Stats tab's others.
    int stat(String key) => int.parse(
        tester.widget<MetricTile>(find.byKey(Key(key))).value.replaceAll(' ', ''));
    final avg = stat('ridePowerAverage');
    expect(avg, greaterThan(0));
    // About a minute and a half moving: a best minute, nothing longer — and
    // that minute is mostly the climb, well above the whole ride's average
    // (the descent's 0 W in it).
    expect(find.byKey(const Key('ridePowerBest_300')), findsNothing);
    expect(stat('ridePowerBest_60'), greaterThan(avg * 1.2));
    // Work and food energy: about the same number, and why.
    expect(stat('ridePowerKcal'), closeTo(stat('ridePowerWork'), 2));
    expect(find.byKey(const Key('ridePowerKcalNote')), findsOneWidget);
    expect(text('ridePowerInto'), contains('climbing'));
    expect(
        text('ridePowerMade'),
        startsWith('You 80 kg + bike 13 kg, trekking / fitness, spiked tyres · '
            'gradient from the GPS heights · no wind (no weather for this '
            'ride).'));
  });
}
