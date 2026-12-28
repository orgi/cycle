import 'package:cycle/app.dart';
import 'package:cycle/core/db/database.dart';
import 'package:cycle/core/models/geo_sample.dart';
import 'package:cycle/core/models/home_layout.dart';
import 'package:cycle/core/services/recording_foreground_service.dart';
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

/// The TEMP tile on the real home screen: added in the layout editor, filled
/// from an Open-Meteo-shaped answer (through the real client and parser)
/// once there's a GPS fix, and its details with the source's credit.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  Finder tile(String area, int row, int i) =>
      find.byKey(Key('homeTile_${area}_${row}_$i'));

  testWidgets('add TEMP to the home screen: the temperature where you are, '
      'with Open-Meteo\'s credit', (tester) async {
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
          '{"latitude":43.74,"longitude":7.42,"elevation":60.0,'
          '"current_units":{"time":"unixtime","interval":"seconds",'
          '"temperature_2m":"°C"},"current":{"time":'
          '${step.millisecondsSinceEpoch ~/ 1000},"interval":900,'
          '"temperature_2m":13.6}}',
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      }),
    );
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
        weatherClientProvider.overrideWithValue(weather),
      ],
      child: const CycleApp(),
    ));
    await tester.pumpAndSettle();
    // No TEMP tile yet: nothing is asked for.
    location.emit(GeoSample(
        latitude: 43.7384,
        longitude: 7.4246,
        time: DateTime.now().toUtc(),
        altitudeMeters: 62,
        accuracyMeters: 4));
    await tester.pumpAndSettle();
    expect(requests, isEmpty);

    // MAX → TEMP, in the editor.
    await tester.longPress(tile('top', 0, 0));
    await tester.pumpAndSettle();
    await tester.tap(tile('bottom', 1, 2));
    await tester.pumpAndSettle();
    final option = find.byKey(const Key('homeTileOption_temp'));
    await tester.ensureVisible(option);
    await tester.pumpAndSettle();
    await tester.tap(option);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('homeEditDone')));
    await tester.pumpAndSettle();
    final saved = (await bikes.load()).profiles.single.settings!.homeLayout;
    expect(saved.bottom[1], contains(HomeTile.temperature));

    // The next fix: the temperature of its ~2 km area, at its height.
    location.emit(GeoSample(
        latitude: 43.7384,
        longitude: 7.4246,
        time: DateTime.now().toUtc(),
        altitudeMeters: 62,
        accuracyMeters: 4));
    final temp = find.byKey(const Key('temperatureTile'));
    for (var i = 0;
        i < 50 &&
            find
                .descendant(of: temp, matching: find.text('14'))
                .evaluate()
                .isEmpty;
        i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.descendant(of: temp, matching: find.text('14')),
        findsOneWidget);
    expect(find.descendant(of: temp, matching: find.text('°C')),
        findsOneWidget);
    expect(find.descendant(of: temp, matching: find.text('Open-Meteo')),
        findsOneWidget);
    expect(requests, hasLength(1));
    expect(requests.single.queryParameters['latitude'], '43.74');
    expect(requests.single.queryParameters['longitude'], '7.42');
    expect(requests.single.queryParameters['elevation'], '60');

    // A tap: the details, with the credit and licence links.
    await tester.tap(temp);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('weatherInfoSheet')), findsOneWidget);
    expect(
        tester
            .widget<Text>(find.byKey(const Key('weatherHeadline')))
            .data,
        startsWith('13.6 °C at '));
    expect(find.text('Weather data by Open-Meteo.com'), findsOneWidget);
    expect(find.text('Licence: CC BY 4.0'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
