import 'package:cycle/core/db/database.dart';
import 'package:cycle/core/models/bike_profile.dart';
import 'package:cycle/core/models/bike_settings.dart';
import 'package:cycle/core/services/bike_profiles/bike_profiles_state.dart';
import 'package:cycle/core/services/apple_health_service.dart';
import 'package:cycle/core/services/settings/app_settings.dart';
import 'package:cycle/features/dashboard/application/ride_providers.dart';
import 'package:cycle/features/health/application/apple_health_providers.dart';
import 'package:cycle/features/places/application/ride_places_providers.dart';
import 'package:cycle/features/settings/application/bike_profile_providers.dart';
import 'package:cycle/features/settings/application/settings_providers.dart';
import 'package:cycle/features/settings/presentation/settings_screen.dart';
import 'package:cycle/features/weather/application/ride_weather_providers.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fakes.dart';

void main() {
  testWidgets('shows current settings and changes units', (tester) async {
    final store = FakeSettingsStore();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          settingsStoreProvider.overrideWithValue(store),
          bikeProfilesStoreProvider.overrideWithValue(FakeBikeProfilesStore()),
        ],
        child: const MaterialApp(home: SettingsScreen()),
      ),
    );
    await tester.pumpAndSettle();

    // Switch to imperial.
    await tester.scrollUntilVisible(
        find.byKey(const Key('unitsImperial')), 200);
    await tester.ensureVisible(find.byKey(const Key('unitsImperial')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('unitsImperial')));
    await tester.pumpAndSettle();
    expect((await store.load()).units, UnitSystem.imperial);
  });

  testWidgets('ride details get a map style of their own, or the app\'s again',
      (tester) async {
    final store = FakeSettingsStore();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          settingsStoreProvider.overrideWithValue(store),
          bikeProfilesStoreProvider.overrideWithValue(FakeBikeProfilesStore()),
        ],
        child: const MaterialApp(home: SettingsScreen()),
      ),
    );
    await tester.pumpAndSettle();
    String subtitle() => (tester
            .widget<ListTile>(find.byKey(const Key('rideMapStyleTile')))
            .subtitle! as Text)
        .data!;
    expect(subtitle(), 'As above (Dark)');

    await tester.ensureVisible(find.byKey(const Key('rideMapStyleTile')));
    await tester.tap(find.byKey(const Key('rideMapStyleTile')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('rideMapStyleOption_detailed')));
    await tester.pumpAndSettle();
    expect(subtitle(), 'Detailed');
    expect((await store.load()).rideMapStyle, AppColorScheme.detailed);
    // The app's own scheme is untouched.
    expect((await store.load()).colorScheme, AppColorScheme.dark);

    await tester.tap(find.byKey(const Key('rideMapStyleTile')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('rideMapStyleOption_app')));
    await tester.pumpAndSettle();
    expect(subtitle(), 'As above (Dark)');
    expect((await store.load()).rideMapStyle, isNull);
  });

  testWidgets('toggles the volume-keys switch', (tester) async {
    final store = FakeSettingsStore();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          settingsStoreProvider.overrideWithValue(store),
          bikeProfilesStoreProvider.overrideWithValue(FakeBikeProfilesStore()),
        ],
        child: const MaterialApp(home: SettingsScreen()),
      ),
    );
    await tester.pumpAndSettle();

    // Default is enabled; tapping disables it. Scroll it into view first
    // (the Appearance section sits above it).
    await tester.scrollUntilVisible(
      find.byKey(const Key('hardwareButtonsSwitch')),
      200,
    );
    // Fully on screen, not just at the edge where scrolling stopped.
    await tester.ensureVisible(find.byKey(const Key('hardwareButtonsSwitch')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('hardwareButtonsSwitch')));
    await tester.pumpAndSettle();
    expect((await store.load()).hardwareButtonsEnabled, isFalse);
  });

  Future<void> pumpSettings(WidgetTester tester, FakeSettingsStore store) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          settingsStoreProvider.overrideWithValue(store),
          bikeProfilesStoreProvider.overrideWithValue(FakeBikeProfilesStore()),
        ],
        child: const MaterialApp(home: SettingsScreen()),
      ),
    );
    await tester.pumpAndSettle();
  }

  group('Apple Health switch', () {
    Future<_FakeHealth> pumpIos(WidgetTester tester, {required bool allow}) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final health = _FakeHealth(allow);
      final store = FakeSettingsStore();
      await tester.pumpWidget(ProviderScope(
        overrides: [
          settingsStoreProvider.overrideWithValue(store),
          bikeProfilesStoreProvider.overrideWithValue(FakeBikeProfilesStore()),
          appleHealthServiceProvider.overrideWithValue(health),
        ],
        child: const MaterialApp(home: SettingsScreen()),
      ));
      await tester.pumpAndSettle();
      final sw = find.byKey(const Key('appleHealthSwitch'));
      await tester.scrollUntilVisible(sw, 300);
      await tester.ensureVisible(sw); // it's tall; make sure all of it is in view
      await tester.pumpAndSettle();
      await tester.tap(sw);
      await tester.pumpAndSettle();
      health.store = store;
      return health;
    }

    testWidgets('turns on once iOS grants access', (tester) async {
      final health = await pumpIos(tester, allow: true);
      expect(health.asked, 1);
      expect((await health.store!.load()).saveToAppleHealth, isTrue);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('stays off and explains when access is refused',
        (tester) async {
      final health = await pumpIos(tester, allow: false);
      expect((await health.store!.load()).saveToAppleHealth, isFalse);
      expect(find.textContaining('Apple Health access was not granted'),
          findsOneWidget);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('is not offered on Android', (tester) async {
      await pumpSettings(tester, FakeSettingsStore());
      expect(find.byKey(const Key('appleHealthSwitch')), findsNothing);
    });
  });

  testWidgets('the rain radar switch turns the map overlay on and off',
      (tester) async {
    final store = FakeSettingsStore();
    await pumpSettings(tester, store);
    final radar = find.byKey(const Key('radarOverlaySwitch'));
    await tester.scrollUntilVisible(radar, 200);
    expect(tester.widget<SwitchListTile>(radar).value, isFalse);
    await tester.tap(radar);
    await tester.pumpAndSettle();
    expect((await store.load()).radarOverlay, isTrue);
    await tester.tap(radar);
    await tester.pumpAndSettle();
    expect((await store.load()).radarOverlay, isFalse);
  });

  testWidgets('snow on the radar: on by default, only with the radar on',
      (tester) async {
    final store = FakeSettingsStore();
    await pumpSettings(tester, store);
    final snow = find.byKey(const Key('radarSnowSwitch'));
    await tester.scrollUntilVisible(snow, 200);
    expect(tester.widget<SwitchListTile>(snow).value, isTrue);
    expect(tester.widget<SwitchListTile>(snow).onChanged, isNull);
    expect(find.descendant(of: snow, matching: find.textContaining('Open-Meteo')),
        findsOneWidget);
    await tester.tap(find.byKey(const Key('radarOverlaySwitch')));
    await tester.pumpAndSettle();
    expect(tester.widget<SwitchListTile>(snow).onChanged, isNotNull);
    await tester.tap(snow);
    await tester.pumpAndSettle();
    expect((await store.load()).radarSnow, isFalse);
  });

  testWidgets('the wind arrow switch: off by default, says what is sent',
      (tester) async {
    final store = FakeSettingsStore();
    await pumpSettings(tester, store);
    final wind = find.byKey(const Key('windArrowSwitch'));
    await tester.scrollUntilVisible(wind, 200);
    await tester.ensureVisible(wind);
    await tester.pumpAndSettle();
    expect(tester.widget<SwitchListTile>(wind).value, isFalse);
    expect(find.descendant(of: wind, matching: find.textContaining('Open-Meteo')),
        findsOneWidget);
    await tester.tap(wind);
    await tester.pumpAndSettle();
    expect((await store.load()).windArrow, isTrue);
  });

  testWidgets('weather for rides: off by default, says what is sent and how '
      'far the past rides have got', (tester) async {
    final store = FakeSettingsStore();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          settingsStoreProvider.overrideWithValue(store),
          bikeProfilesStoreProvider.overrideWithValue(FakeBikeProfilesStore()),
          rideWeatherControllerProvider.overrideWith(_TwelveWaiting.new),
        ],
        child: const MaterialApp(home: SettingsScreen()),
      ),
    );
    await tester.pumpAndSettle();
    final tile = find.byKey(const Key('rideWeatherSwitch'));
    await tester.scrollUntilVisible(tile, 200);
    await tester.ensureVisible(tile); // wholly, so a tap hits it
    await tester.pumpAndSettle();
    expect(tester.widget<SwitchListTile>(tile).value, isFalse);
    expect(
        find.descendant(
            of: tile, matching: find.textContaining("Sends each ride's places")),
        findsOneWidget);
    expect(find.textContaining('still to get'), findsNothing);
    await tester.tap(tile);
    await tester.pumpAndSettle();
    expect((await store.load()).rideWeather, isTrue);
    expect(
        find.descendant(
            of: tile,
            matching: find.textContaining(
                '12 rides still to get their weather (while Radl is open)')),
        findsOneWidget);
  });

  testWidgets('your weight, for the power estimate: 75 kg until set',
      (tester) async {
    final store = FakeSettingsStore();
    await pumpSettings(tester, store);
    final tile = find.byKey(const Key('riderWeightTile'));
    await tester.scrollUntilVisible(tile, 200);
    await tester.ensureVisible(tile);
    await tester.pumpAndSettle();
    expect(
        find.descendant(
            of: tile,
            matching: find.text(
                "75 kg — for the POWER tile's estimate, with the bike's")),
        findsOneWidget);
    await tester.tap(tile);
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('riderWeightField')), '81');
    await tester.tap(find.byKey(const Key('riderWeightFieldSave')));
    await tester.pumpAndSettle();
    expect((await store.load()).riderWeightKg, 81);
    expect(
        find.descendant(
            of: tile, matching: find.textContaining('81 kg — for the POWER')),
        findsOneWidget);
  });

  testWidgets('About shows the app name Radl and the version', (tester) async {
    await pumpSettings(tester, FakeSettingsStore());
    final about = find.byKey(const Key('appVersionTile'));
    await tester.scrollUntilVisible(about, 300);
    expect(find.descendant(of: about, matching: find.text('Radl')),
        findsOneWidget);
    expect(find.descendant(of: about, matching: find.textContaining('Version')),
        findsOneWidget);
     final osm = find.byKey(const Key('osmCreditTile'));
    await tester.scrollUntilVisible(osm, 300);
    expect(
        find.descendant(
            of: osm, matching: find.textContaining('© OpenStreetMap contributors')),
        findsOneWidget);
    // The radars' CC BY credits: source, licence, and that Radl changed it.
    final radar = find.byKey(const Key('radarCreditTile'));
    await tester.scrollUntilVisible(radar, 300);
    expect(
        find.descendant(
            of: radar, matching: find.textContaining('Deutscher Wetterdienst')),
        findsOneWidget);
    expect(find.descendant(of: radar, matching: find.textContaining('CC BY 4.0')),
        findsOneWidget);
    expect(find.descendant(of: radar, matching: find.textContaining('Smoothed')),
        findsOneWidget);
    final opera = find.byKey(const Key('radarOperaCreditTile'));
    await tester.scrollUntilVisible(opera, 300);
    expect(find.descendant(of: opera, matching: find.textContaining('EUMETNET')),
        findsOneWidget);
    expect(find.descendant(of: opera, matching: find.textContaining('CC BY 4.0')),
        findsOneWidget);
    expect(
        find.descendant(of: radar, matching: find.textContaining('recoloured')),
        findsOneWidget);
    // The TEMP tile's weather (CC BY too).
    final weather = find.byKey(const Key('weatherCreditTile'));
    await tester.scrollUntilVisible(weather, 300);
    expect(
        find.descendant(
            of: weather, matching: find.text('Weather data by Open-Meteo.com')),
        findsOneWidget);
    expect(
        find.descendant(of: weather, matching: find.textContaining('CC BY 4.0')),
        findsOneWidget);
  });

  group('About links to the GitHub page', () {
    const channel = MethodChannel('cycle/oauth');

    /// Answers the native `openUrl` and records what it was asked to open.
    List<String> catchOpenedUrls(WidgetTester tester) {
      final opened = <String>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel,
          (call) async {
        if (call.method == 'openUrl') opened.add(call.arguments as String);
        return null;
      });
      addTearDown(() => tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null));
      return opened;
    }

    testWidgets('"Questions, ideas, problems" opens the issues page',
        (tester) async {
      final opened = catchOpenedUrls(tester);
      await pumpSettings(tester, FakeSettingsStore());
      final tile = find.byKey(const Key('feedbackTile'));
      await tester.scrollUntilVisible(tile, 300);
      expect(
          find.descendant(
              of: tile, matching: find.text('Questions, ideas, problems')),
          findsOneWidget);
      expect(
          find.descendant(
              of: tile, matching: find.textContaining('Problem, Idea or Question')),
          findsOneWidget);
      await tester.tap(tile);
      await tester.pumpAndSettle();
      expect(opened, ['https://github.com/orgi/cycle/issues']);
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('"Source code" opens the repository, named with its licence',
        (tester) async {
      final opened = catchOpenedUrls(tester);
      await pumpSettings(tester, FakeSettingsStore());
      final tile = find.byKey(const Key('sourceCodeTile'));
      await tester.scrollUntilVisible(tile, 300);
      await tester.ensureVisible(tile);
      await tester.pumpAndSettle();
      expect(find.descendant(of: tile, matching: find.textContaining('GPL')),
          findsOneWidget);
      await tester.tap(tile);
      await tester.pumpAndSettle();
      expect(opened, ['https://github.com/orgi/cycle']);
    });

    testWidgets('no browser: the address is shown instead', (tester) async {
      // What MainActivity answers when no app takes ACTION_VIEW (and iOS when
      // UIApplication.open fails).
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel,
          (call) async => throw PlatformException(code: 'open_failed'));
      addTearDown(() => tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null));
      await pumpSettings(tester, FakeSettingsStore());
      final tile = find.byKey(const Key('feedbackTile'));
      await tester.scrollUntilVisible(tile, 300);
      await tester.tap(tile);
      await tester.pumpAndSettle();
      expect(find.text('No browser to open github.com/orgi/cycle/issues'),
          findsOneWidget);
    });

    testWidgets('no donation link or button in the app (store rules)',
        (tester) async {
      await pumpSettings(tester, FakeSettingsStore());
      await tester.scrollUntilVisible(
          find.byKey(const Key('weatherCreditTile')), 300);
      for (final word in ['Donat', 'Sponsor', 'Tip', 'Support Radl']) {
        expect(find.textContaining(word), findsNothing, reason: word);
      }
    });
  });

  testWidgets(
      'iOS shows the hand-over-screen switch, no volume keys — and no '
      'Start/Stop button switch (rides start and stop on TIME)',
      (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final store = FakeSettingsStore();
    await pumpSettings(tester, store);

    await tester.scrollUntilVisible(
      find.byKey(const Key('vibrateStartStopSwitch')),
      200,
    );
    expect(find.byKey(const Key('hardwareButtonsSwitch')), findsNothing);
    expect(find.byKey(const Key('showStartStopSwitch')), findsNothing);

    await tester.tap(find.byKey(const Key('proximityHoldSwitch')));
    await tester.pumpAndSettle();
    expect((await store.load()).proximityHoldEnabled, isTrue);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('Android has no hand-over-screen switch', (tester) async {
    await pumpSettings(tester, FakeSettingsStore());

    await tester.scrollUntilVisible(
      find.byKey(const Key('vibrateStartStopSwitch')),
      200,
    );
    expect(find.byKey(const Key('proximityHoldSwitch')), findsNothing);
  });

  testWidgets(
      'wheel size, auto-pause and auto-start are per bike, not app-wide',
      (tester) async {
    // Tall viewport so the whole settings list fits on screen.
    tester.view.physicalSize = const Size(1200, 4000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        settingsStoreProvider.overrideWithValue(FakeSettingsStore()),
        bikeProfilesStoreProvider.overrideWithValue(FakeBikeProfilesStore(
            oneBike(const BikeSettings(
                wheelCircumferenceMeters: 2.2,
                autoPauseSpeedKmh: 3.5,
                autoStartEnabled: true,
                autoStartSpeedKmh: 12)))),
      ],
      child: const MaterialApp(home: SettingsScreen()),
    ));
    await tester.pumpAndSettle();

    for (final key in [
      'wheelCircumferenceTile',
      'autoPauseSwitch',
      'autoPauseSpeedTile',
      'autoStartSwitch',
      'autoStartSpeedTile',
    ]) {
      expect(find.byKey(Key(key)), findsNothing, reason: key);
    }
    final tile = find.byKey(const Key('activeBikeSettingsTile'));
    expect(find.descendant(of: tile, matching: find.text('Settings for Bike')),
        findsOneWidget);
    expect(
        find.descendant(
            of: tile,
            matching: find.text(
                'Wheel 2200 mm · auto-pause below 3.5 km/h · '
                'auto-start above 12 km/h')),
        findsOneWidget);
  });

  testWidgets('an upgraded bike shows the app-wide values it had before',
      (tester) async {
    tester.view.physicalSize = const Size(1200, 4000);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        settingsStoreProvider.overrideWithValue(FakeSettingsStore(
            AppSettings.fromJson(const {
          'wheel_circumference_m': 2.3,
          'auto_pause': false,
          'auto_pause_kmh': 5.0,
          'auto_start': false,
        }))),
        bikeProfilesStoreProvider
            .overrideWithValue(FakeBikeProfilesStore(oneBike())),
      ],
      child: const MaterialApp(home: SettingsScreen()),
    ));
    await tester.pumpAndSettle();

    expect(
        find.text('Wheel 2300 mm · auto-pause off · auto-start off'),
        findsOneWidget);
  });

  testWidgets('recalculates ride distances after confirmation', (tester) async {
    final store = FakeSettingsStore();
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final id = await db.createTrack(DateTime(2026, 1, 1));
    await db.addPoint(
      TrackPointsCompanion.insert(
        trackId: id,
        time: DateTime(2026, 1, 1, 0, 0, 0),
        latitude: 0,
        longitude: 0,
      ),
    );
    await db.addPoint(
      TrackPointsCompanion.insert(
        trackId: id,
        time: DateTime(2026, 1, 1, 0, 0, 10),
        latitude: 0,
        longitude: 0.001,
      ),
    );
    await db.finalizeTrack(
      id,
      endedAt: DateTime(2026, 1, 1, 0, 0, 10),
      distanceMeters: 9999,
      durationSeconds: 10,
      avgSpeedMps: 1,
      maxSpeedMps: 1,
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          settingsStoreProvider.overrideWithValue(store),
          bikeProfilesStoreProvider.overrideWithValue(FakeBikeProfilesStore()),
          appDatabaseProvider.overrideWithValue(db),
        ],
        child: const MaterialApp(home: SettingsScreen()),
      ),
    );
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(
      find.byKey(const Key('recalculateDistancesTile')),
      200,
    );
    await tester.ensureVisible(find.byKey(const Key('recalculateDistancesTile')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('recalculateDistancesTile')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('recalculateDistancesConfirm')));
    await tester.pumpAndSettle();

    expect(find.text('Recalculated 1 ride'), findsOneWidget);
    final track = await db.track(id);
    expect(track!.distanceMeters, lessThan(200));
  });

  testWidgets('removes duplicate rides after confirmation', (tester) async {
    final store = FakeSettingsStore();
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final startedAt = DateTime(2026, 1, 1);
    final kept = await db.createTrack(startedAt);
    await db.createTrack(startedAt); // duplicate, same start time

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          settingsStoreProvider.overrideWithValue(store),
          bikeProfilesStoreProvider.overrideWithValue(FakeBikeProfilesStore()),
          appDatabaseProvider.overrideWithValue(db),
        ],
        child: const MaterialApp(home: SettingsScreen()),
      ),
    );
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(
      find.byKey(const Key('removeDuplicatesTile')),
      200,
    );
    // Fully on screen, not just peeking in at the bottom edge (where a tap
    // misses).
    await tester.ensureVisible(find.byKey(const Key('removeDuplicatesTile')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('removeDuplicatesTile')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('removeDuplicatesConfirm')));
    await tester.pumpAndSettle();

    expect(find.text('Removed 1 duplicate ride'), findsOneWidget);
    final remaining = await db.allTracks();
    expect(remaining.map((t) => t.id), [kept]);
  });

  testWidgets('bike profiles tile summarises the active profile', (tester) async {
    final store = FakeSettingsStore();
    const seeded = BikeProfilesState(
      profiles: [BikeProfile(id: 'p1', name: 'Gravel bike', colorArgb: 1)],
      activeId: 'p1',
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          settingsStoreProvider.overrideWithValue(store),
          bikeProfilesStoreProvider
              .overrideWithValue(FakeBikeProfilesStore(seeded)),
        ],
        child: const MaterialApp(home: SettingsScreen()),
      ),
    );
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(
      find.byKey(const Key('bikeProfilesTile')),
      200,
    );
    final tile = find.byKey(const Key('bikeProfilesTile'));
    expect(find.descendant(of: tile, matching: find.text('1 bike • active: Gravel bike')),
        findsOneWidget);
  });

  testWidgets('keep screen on and continue a ride are picked from a list',
      (tester) async {
    final store = FakeSettingsStore();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          settingsStoreProvider.overrideWithValue(store),
          bikeProfilesStoreProvider.overrideWithValue(FakeBikeProfilesStore()),
          ridePlacesStoreProvider.overrideWithValue(FakeRidePlacesStore()),
        ],
        child: const MaterialApp(home: SettingsScreen()),
      ),
    );
    await tester.pumpAndSettle();

    await tester.scrollUntilVisible(find.byKey(const Key('placesTile')), 200);
    expect(find.textContaining('Start a ride by leaving home'), findsOneWidget);

    final keepOn = find.byKey(const Key('keepScreenOnTile'));
    // The tile below it: built, but offstage until scrolled to.
    await tester.ensureVisible(
        find.byKey(const Key('keepScreenOnTile'), skipOffstage: false));
    await tester.pumpAndSettle();
    expect(find.text('Off: only while a ride records'), findsOneWidget);
    await tester.tap(keepOn);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('keepScreenOn_15')));
    await tester.pumpAndSettle();
    expect((await store.load()).keepScreenOnMinutes, 15);
    expect(find.textContaining("hasn't moved for 15 min"), findsOneWidget);

    final resume = find.byKey(const Key('continueRideTile'));
    expect(find.textContaining('within 30 min'), findsOneWidget);
    await tester.tap(resume);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('continueRide_0')));
    await tester.pumpAndSettle();
    expect((await store.load()).continueRideWithinMinutes, 0);
    expect(find.textContaining('always a new ride'), findsOneWidget);

  });
}

class _FakeHealth implements AppleHealthService {
  _FakeHealth(this.allow);
  final bool allow;
  int asked = 0;
  FakeSettingsStore? store;

  @override
  Future<bool> requestAccess() async {
    asked++;
    return allow;
  }

  @override
  Future<void> saveRide(HealthRide ride) async {}
}

class _TwelveWaiting extends RideWeatherController {
  @override
  RideWeatherStatus build() => const RideWeatherStatus(waiting: 12);
}
