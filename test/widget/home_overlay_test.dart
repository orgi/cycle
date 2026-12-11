import 'package:cycle/features/chains/application/chain_providers.dart';
import 'package:cycle/core/services/settings/app_settings.dart';
import 'package:cycle/core/models/chain_log.dart';
import 'package:cycle/core/metrics/elevation.dart';
import 'package:cycle/core/models/bike_profile.dart';
import 'package:cycle/core/models/bike_settings.dart';
import 'package:cycle/core/models/home_layout.dart';
import 'package:cycle/core/models/ride_metrics.dart';
import 'package:cycle/core/sensors/gatt.dart';
import 'package:cycle/core/sensors/sensor_service.dart';
import 'package:cycle/core/services/bike_profiles/bike_profiles_state.dart';
import 'package:cycle/features/dashboard/application/ride_providers.dart';
import 'package:cycle/features/map/application/home_layout_providers.dart';
import 'package:cycle/features/map/presentation/home_overlay.dart';
import 'package:cycle/features/map/presentation/time_stat.dart';
import 'package:cycle/features/routing/application/follow_route_providers.dart';
import 'package:cycle/features/routing/domain/follow_route.dart';
import 'package:cycle/features/routing/domain/route_navigator.dart';
import 'package:cycle/features/sensors/application/sensor_providers.dart';
import 'package:cycle/features/settings/application/bike_profile_providers.dart';
import 'package:cycle/features/settings/application/settings_providers.dart';
import 'package:cycle/core/weather/open_meteo.dart';
import 'package:cycle/features/weather/application/weather_providers.dart';
import 'package:cycle/features/weather/application/wind_providers.dart';
import 'package:cycle/features/weather/presentation/wind_arrow.dart';
import 'package:cycle/features/weather/application/route_weather_providers.dart';
import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fakes.dart';

/// Records nothing: just the state, and whether a start was a manual one.
class _Weather extends WeatherController {
  _Weather(this.fixed);
  final WeatherState fixed;
  @override
  WeatherState build() => fixed;
}

class _Heading extends TravelHeadingController {
  _Heading(this.fixed);
  final double? fixed;
  @override
  double? build() => fixed;
}

class _Recording extends RecordingController {
  bool? manual;

  @override
  Future<void> start({bool manual = false}) async {
    this.manual = manual;
    state = true;
  }

  @override
  Future<void> stop() async => state = false;
}

class _Following extends FollowRouteController {
  _Following(this.route);
  final FollowRoute route;
  @override
  FollowRoute? build() => route;
}

void main() {
  const top = HomeArea.top, bottom = HomeArea.bottom;
  final metrics = RideMetrics.zero().copyWith(
    distanceMeters: 12340,
    elevationMeters: 612.4,
    climbMeters: 412,
  );

  late FakeBikeProfilesStore store;
  late ProviderContainer container;

  Future<void> pump(
    WidgetTester tester, {
    HomeLayout layout = HomeLayout.standard,
    Set<SensorKind> sensors = const {},
    RideMetrics? ride,
    List overrides = const [],
    VoidCallback? Function(HomeTile tile)? onTileTap,
  }) async {
    store = FakeBikeProfilesStore(BikeProfilesState(
      profiles: [
        BikeProfile(
            id: 'road',
            name: 'Road',
            colorArgb: 1,
            settings: BikeSettings(homeLayout: layout)),
        const BikeProfile(id: 'mtb', name: 'MTB', colorArgb: 2),
      ],
      activeId: 'road',
    ));
    await tester.pumpWidget(ProviderScope(
      overrides: [
        settingsStoreProvider.overrideWithValue(FakeSettingsStore()),
        bikeProfilesStoreProvider.overrideWithValue(store),
        rideMetricsProvider.overrideWithValue(ride ?? metrics),
        sensorSnapshotProvider.overrideWith(
            (ref) => Stream.value(const SensorSnapshot(heartRate: 142))),
        ...overrides.cast(),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: Stack(children: [
            Positioned.fill(
              child: HomeOverlay(
                bottomInset: 0,
                visibleSensors: sensors,
                onTileTap: onTileTap ?? (_) => null,
              ),
            ),
          ]),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    container =
        ProviderScope.containerOf(tester.element(find.byType(HomeOverlay)));
  }

  Finder tileAt(HomeArea a, int row, int i) =>
      find.byKey(Key('homeTile_${a.name}_${row}_$i'));

  Future<HomeLayout> savedLayout() async => (await store.load())
      .profiles
      .firstWhere((p) => p.id == 'road')
      .settings!
      .homeLayout;

  /// Picks the option [key] in the tile picker (scrolled into view first).
  Future<void> choose(WidgetTester tester, String key) async {
    final f = find.byKey(Key(key));
    await tester.ensureVisible(f);
    await tester.pumpAndSettle();
    await tester.tap(f);
    await tester.pumpAndSettle();
  }

  Future<void> drag(WidgetTester tester, Finder from, Finder to) async {
    final g = await tester.startGesture(tester.getCenter(from));
    await g.moveBy(const Offset(0, 20));
    await tester.pump();
    await g.moveTo(tester.getCenter(to));
    await tester.pump();
    await g.up();
    await tester.pumpAndSettle();
  }

  testWidgets(
      'the standard layout: SPEED/TIME on top, DIST/AVG/MAX below; '
      'sensor tiles only for the bike\'s sensors', (tester) async {
    await pump(tester, sensors: {SensorKind.heartRate});
    for (final label in ['SPEED', 'TIME', 'DIST', 'AVG', 'MAX', 'HR']) {
      expect(find.text(label), findsOneWidget, reason: label);
    }
    expect(find.text('142'), findsOneWidget); // the heart rate
    expect(find.text('CAD'), findsNothing);
    expect(find.text('PWR'), findsNothing);
    // HR keeps a third of the row, centred, rather than stretching.
    final hr = tester.getSize(tileAt(bottom, 0, 0));
    final dist = tester.getSize(tileAt(bottom, 1, 0));
    expect(hr.width, closeTo(dist.width, 0.5));
    expect(tester.getCenter(tileAt(bottom, 0, 0)).dx,
        closeTo(tester.getCenter(tileAt(bottom, 1, 1)).dx, 0.5));
  });

  testWidgets(
      'a zero-size first frame (Android) lays out, and the next one '
      'shows the tiles', (tester) async {
    Widget app(double width) => ProviderScope(
          overrides: [
            settingsStoreProvider.overrideWithValue(FakeSettingsStore()),
            bikeProfilesStoreProvider
                .overrideWithValue(FakeBikeProfilesStore(oneBike())),
            rideMetricsProvider.overrideWithValue(metrics),
          ],
          child: MaterialApp(
            home: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: width,
                height: 500,
                child: HomeOverlay(
                  bottomInset: 0,
                  visibleSensors: const {},
                  onTileTap: (_) => null,
                ),
              ),
            ),
          ),
        );
    await tester.pumpWidget(app(0));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(app(320));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(tester.getSize(find.byKey(const Key('homeTile_bottom_1_0'))).width,
        closeTo((304 - 12) / 3, 0.5));
  });

  group('CHAIN tile', () {
    const chainA = Chain(
        id: 'c', bikeId: 'road', name: 'Chain A', remindAfterMeters: 300000);
    final chainLayout = HomeLayout.standard
        .replace(const TilePos(bottom, 1, 2), HomeTile.chain);
    MapStat chainTile(WidgetTester tester) =>
        tester.widget<MapStat>(find.byKey(const Key('chainTile')));

    testWidgets('since waxing big, Σ in total small; tapping opens the chains',
        (tester) async {
      final tapped = <HomeTile>[];
      await pump(tester,
          layout: chainLayout,
          overrides: [
            activeChainTileProvider.overrideWithValue(const ChainTileValue(
                chain: chainA,
                sinceWaxMeters: 212400,
                totalMeters: 1834000,
                checkDue: false)),
          ],
          onTileTap: (t) => () => tapped.add(t));
      expect(find.text('CHAIN'), findsOneWidget);
      expect(find.text('212'), findsOneWidget);
      expect(find.text('Σ 1834'), findsOneWidget);
      expect(chainTile(tester).valueColor, isNull);
      expect(find.byIcon(Icons.water_drop_outlined), findsOneWidget);
      await tester.tap(find.byKey(const Key('chainTile')));
      await tester.pumpAndSettle();
      expect(tapped, [HomeTile.chain]);
    });

    testWidgets('red once the check is due; miles with imperial units',
        (tester) async {
      await pump(tester,
          layout: chainLayout,
          overrides: [
            activeChainTileProvider.overrideWithValue(const ChainTileValue(
                chain: chainA,
                sinceWaxMeters: 321869, // 200 mi
                totalMeters: 1609344, // 1000 mi
                checkDue: true)),
          ]);
      await container
          .read(settingsProvider.notifier)
          .update(const AppSettings(units: UnitSystem.imperial));
      await tester.pumpAndSettle();
      expect(find.text('200'), findsOneWidget);
      expect(find.text('mi'), findsWidgets);
      expect(find.text('Σ 1000'), findsOneWidget);
      expect(chainTile(tester).valueColor, const Color(0xFFFF6B6B));
    });

    testWidgets('no chain on the bike: a dash (still tappable, to add one)',
        (tester) async {
      final tapped = <HomeTile>[];
      await pump(tester,
          layout: chainLayout,
          overrides: [activeChainTileProvider.overrideWithValue(null)],
          onTileTap: (t) => () => tapped.add(t));
      expect(find.text('—'), findsOneWidget);
      expect(find.byKey(const Key('mapStatDetail')), findsNothing);
      await tester.tap(find.byKey(const Key('chainTile')));
      expect(tapped, [HomeTile.chain]);
    });
  });

  group('TEMP tile', () {
    final tempLayout = HomeLayout.standard
        .replace(const TilePos(bottom, 1, 2), HomeTile.temperature);
    final at = DateTime.utc(2026, 12, 10, 8, 0);
    Object weather(WeatherState s) =>
        currentWeatherProvider.overrideWith(() => _Weather(s));

    testWidgets('whole degrees, with the source\'s credit next to it; a tap '
        'is for the details', (tester) async {
      final tapped = <HomeTile>[];
      await pump(tester,
          layout: tempLayout,
          overrides: [
            weather(WeatherState(WeatherStatus.ready,
                CurrentWeather(time: at, temperatureC: 4.6))),
          ],
          onTileTap: (t) => () => tapped.add(t));
      expect(find.text('TEMP'), findsOneWidget);
      expect(find.text('5'), findsOneWidget);
      expect(find.text('°C'), findsOneWidget);
      expect(find.text('Open-Meteo'), findsOneWidget);
      await tester.tap(find.byKey(const Key('temperatureTile')));
      expect(tapped, [HomeTile.temperature]);
    });

    testWidgets('°F with imperial units; below zero', (tester) async {
      await pump(tester,
          layout: tempLayout,
          overrides: [
            weather(WeatherState(WeatherStatus.ready,
                CurrentWeather(time: at, temperatureC: -3.4))),
          ]);
      expect(find.text('-3'), findsOneWidget);
      await container
          .read(settingsProvider.notifier)
          .update(const AppSettings(units: UnitSystem.imperial));
      await tester.pumpAndSettle();
      expect(find.text('26'), findsOneWidget); // 25.9 °F
      expect(find.text('°F'), findsOneWidget);
    });

    testWidgets('on a narrow phone the credit gets smaller, never cut',
        (tester) async {
      // Three tiles in a row of a 330 px screen; the test font draws every
      // glyph 1 em wide, so "Open-Meteo" can't fit at its size.
      tester.view.physicalSize = const Size(330, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await pump(tester,
          layout: tempLayout,
          overrides: [
            weather(WeatherState(WeatherStatus.ready,
                CurrentWeather(time: at, temperatureC: 4.6))),
          ]);
      final credit = find.descendant(
          of: find.byKey(const Key('temperatureTile')),
          matching: find.byKey(const Key('mapStatDetail')));
      final paragraph = tester.renderObject<RenderParagraph>(
          find.descendant(of: credit, matching: find.byType(RichText)));
      expect(paragraph.didExceedMaxLines, isFalse);
      final box = tester.getSize(find.ancestor(
          of: credit, matching: find.byType(FittedBox)));
      expect(paragraph.size.width, greaterThan(box.width)); // scaled down
      expect(tester.takeException(), isNull);
    });

    testWidgets('no value (yet, or too old): a dash, credit still there',
        (tester) async {
      await pump(tester,
          layout: tempLayout,
          overrides: [weather(const WeatherState(WeatherStatus.waiting))]);
      expect(find.text('—'), findsOneWidget);
      expect(find.text('°C'), findsNothing);
      expect(find.text('Open-Meteo'), findsOneWidget);
    });
  });

  testWidgets('ELEV and CLIMB show the height and the ride\'s climb',
      (tester) async {
    await pump(tester,
        layout: HomeLayout.standard
            .replace(const TilePos(bottom, 1, 1), HomeTile.elevation)
            .replace(const TilePos(bottom, 1, 2), HomeTile.climb));
    expect(find.text('ELEV'), findsOneWidget);
    expect(find.text('612'), findsOneWidget);
    expect(find.text('CLIMB'), findsOneWidget);
    expect(find.text('412'), findsOneWidget);
    expect(find.text('AVG'), findsNothing);
  });

  testWidgets('no height yet: ELEV shows a dash', (tester) async {
    await pump(tester,
        ride: const RideMetrics.zero(),
        layout: const HomeLayout(top: [
          [HomeTile.elevation]
        ], bottom: []));
    expect(find.text('—'), findsOneWidget);
  });

  group('TIME starts and stops a ride', () {
    Finder stateIcon(RideState s) => find.byKey(Key('rideState_${s.name}'));
    const green = Color(0xFF4CD964), red = Color(0xFFFF453A);
    // What the icon shows: the action a tap takes, like a button.
    (IconData?, Color?, String?) shown(WidgetTester tester) {
      final icon = tester.widget<Icon>(find.descendant(
          of: find.byKey(const Key('rideTimeTile')),
          matching: find.byType(Icon)));
      return (icon.icon, icon.color, icon.semanticLabel);
    }

    // The icon sits right of the time, not before it.
    void expectIconRightOfTime(WidgetTester tester) {
      Finder inTile(Finder f) =>
          find.descendant(of: find.byKey(const Key('rideTimeTile')), matching: f);
      final time = tester.getRect(inTile(find.textContaining(':')));
      final icon = tester.getRect(inTile(find.byType(Icon)));
      expect(icon.left, greaterThanOrEqualTo(time.right));
    }

    testWidgets('its icon shows what a tap does; a tap toggles the ride',
        (tester) async {
      await pump(tester,
          overrides: [recordingProvider.overrideWith(_Recording.new)]);
      final rec = container.read(recordingProvider.notifier) as _Recording;
      expect(stateIcon(RideState.stopped), findsOneWidget);
      expect(stateIcon(RideState.recording), findsNothing);
      expect(shown(tester), (Icons.play_arrow, green, 'Start ride'));
      expectIconRightOfTime(tester);

      await tester.tap(find.byKey(const Key('rideTimeTile')));
      await tester.pumpAndSettle();
      expect(container.read(recordingProvider), isTrue);
      // As the old button: a manual start, which may continue a ride.
      expect(rec.manual, isTrue);
      expect(stateIcon(RideState.recording), findsOneWidget);
      expect(stateIcon(RideState.stopped), findsNothing);
      expect(shown(tester), (Icons.stop, red, 'Stop ride'));
      expectIconRightOfTime(tester);

      await tester.tap(find.byKey(const Key('rideTimeTile')));
      await tester.pumpAndSettle();
      expect(container.read(recordingProvider), isFalse);
      expect(stateIcon(RideState.stopped), findsOneWidget);
      expect(shown(tester), (Icons.play_arrow, green, 'Start ride'));
    });

    testWidgets('auto-paused: amber PAUSED, and the icon still says stop',
        (tester) async {
      await pump(tester,
          ride: metrics.copyWith(paused: true),
          overrides: [recordingProvider.overrideWith(_Recording.new)]);
      // Not while stopped: a paused flag left over isn't a paused ride.
      expect(find.text('TIME'), findsOneWidget);
      expect(stateIcon(RideState.stopped), findsOneWidget);
      await tester.tap(find.byKey(const Key('rideTimeTile')));
      await tester.pumpAndSettle();
      expect(find.text('PAUSED'), findsOneWidget);
      expect(stateIcon(RideState.paused), findsOneWidget);
      // The ride resumes by itself on moving; what a tap does is stop it.
      expect(shown(tester), (Icons.stop, red, 'Stop ride'));
      // A tap stops it, paused or not.
      await tester.tap(find.byKey(const Key('rideTimeTile')));
      await tester.pumpAndSettle();
      expect(container.read(recordingProvider), isFalse);
    });

    testWidgets('a long-press edits the layout, and doesn\'t start a ride',
        (tester) async {
      await pump(tester,
          overrides: [recordingProvider.overrideWith(_Recording.new)]);
      await tester.longPress(find.byKey(const Key('rideTimeTile')));
      await tester.pumpAndSettle();
      expect(container.read(homeLayoutEditingProvider), isTrue);
      expect(container.read(recordingProvider), isFalse);
      // While editing, a tap doesn't start one either.
      await tester.tap(tileAt(top, 0, 1));
      await tester.pumpAndSettle();
      expect(container.read(recordingProvider), isFalse);
    });

    testWidgets('only TIME: the other tiles keep their own tap',
        (tester) async {
      final tapped = <HomeTile>[];
      await pump(tester,
          overrides: [recordingProvider.overrideWith(_Recording.new)],
          onTileTap: (t) => () => tapped.add(t));
      await tester.tap(tileAt(top, 0, 0));
      await tester.tap(tileAt(bottom, 1, 0));
      await tester.tap(find.byKey(const Key('rideTimeTile')));
      await tester.pumpAndSettle();
      expect(tapped, [HomeTile.speed, HomeTile.distance]);
      expect(container.read(recordingProvider), isTrue);
    });
  });

  group('editing', () {
    testWidgets('long-press starts it; tap a tile to change what it shows',
        (tester) async {
      await pump(tester);
      expect(find.byKey(const Key('homeNewRow_top_0')), findsNothing);
      await tester.longPress(tileAt(top, 0, 1));
      await tester.pumpAndSettle();
      expect(container.read(homeLayoutEditingProvider), isTrue);
      // Every sensor tile shows while editing, so it can be moved.
      expect(find.text('CAD'), findsOneWidget);
      expect(find.byKey(const Key('homeNewRow_top_0')), findsOneWidget);

      await tester.tap(tileAt(bottom, 1, 2)); // MAX
      await tester.pumpAndSettle();
      await choose(tester, 'homeTileOption_climb');
      expect(find.text('CLIMB'), findsOneWidget);
      expect(find.text('MAX'), findsNothing);
      expect((await savedLayout()).bottom[1],
          [HomeTile.distance, HomeTile.avgSpeed, HomeTile.climb]);
      // Only the active bike's layout changed.
      expect(
          (await store.load())
              .profiles
              .firstWhere((p) => p.id == 'mtb')
              .settings,
          isNull);
    });

    testWidgets('drag a tile onto another to swap them', (tester) async {
      await pump(tester);
      await tester.longPress(tileAt(top, 0, 0));
      await tester.pumpAndSettle();
      await drag(tester, tileAt(top, 0, 1), tileAt(bottom, 1, 0)); // TIME→DIST
      final saved = await savedLayout();
      expect(saved.top, [
        [HomeTile.speed, HomeTile.distance]
      ]);
      expect(saved.bottom[1],
          [HomeTile.time, HomeTile.avgSpeed, HomeTile.maxSpeed]);
    });

    testWidgets(
        'drag a tile onto the bin to remove it, onto "+ row" for a '
        'row of its own', (tester) async {
      await pump(tester);
      await tester.longPress(tileAt(top, 0, 0));
      await tester.pumpAndSettle();
      // While dragging, the bin shows in the middle.
      final g = await tester.startGesture(tester.getCenter(tileAt(top, 0, 0)));
      await g.moveBy(const Offset(0, 20));
      await tester.pump();
      expect(find.byKey(const Key('homeBin')), findsOneWidget);
      expect(find.text('Remove'), findsOneWidget);
      await g.moveTo(tester.getCenter(find.byKey(const Key('homeBin'))));
      await tester.pump();
      await g.up();
      await tester.pumpAndSettle();
      expect(find.text('SPEED'), findsNothing);
      expect(find.byKey(const Key('homeBin')), findsNothing);
      expect((await savedLayout()).top, [
        [HomeTile.time]
      ]);

      // MAX into a new row at the very top.
      await drag(tester, tileAt(bottom, 1, 2),
          find.byKey(const Key('homeNewRow_top_0')));
      final saved = await savedLayout();
      expect(saved.top, [
        [HomeTile.maxSpeed],
        [HomeTile.time],
      ]);
      expect(saved.bottom[1], [HomeTile.distance, HomeTile.avgSpeed]);
    });

    testWidgets(
        'the last TIME stays: the bin refuses it, a tap explains why — '
        'a second one can go', (tester) async {
      await pump(tester);
      await tester.longPress(tileAt(top, 0, 0));
      await tester.pumpAndSettle();
      final g = await tester.startGesture(tester.getCenter(tileAt(top, 0, 1)));
      await g.moveBy(const Offset(0, 20));
      await tester.pump();
      expect(find.text('TIME stays'), findsOneWidget);
      await g.moveTo(tester.getCenter(find.byKey(const Key('homeBin'))));
      await tester.pump();
      await g.up();
      await tester.pumpAndSettle();
      expect(find.text('TIME'), findsOneWidget);
      expect(await savedLayout(), HomeLayout.standard);

      // A tap: no picker (it would replace or remove it), a note instead.
      await tester.tap(tileAt(top, 0, 1));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('homeTileRemove')), findsNothing);
      expect(find.byKey(const Key('homeTimeStays')), findsOneWidget);

      // With a second TIME, either one can go.
      await tester.tap(find.byKey(const Key('homeRowAdd_top_0')));
      await tester.pumpAndSettle();
      await choose(tester, 'homeTileOption_time');
      expect(find.text('TIME'), findsNWidgets(2));
      await tester.tap(tileAt(top, 0, 1));
      await tester.pumpAndSettle();
      await choose(tester, 'homeTileRemove');
      expect((await savedLayout()).top, [
        [HomeTile.speed, HomeTile.time]
      ]);
    });

    testWidgets('"+" adds a tile to a row with room, "+ row" a new row',
        (tester) async {
      await pump(tester);
      await tester.longPress(tileAt(top, 0, 0));
      await tester.pumpAndSettle();
      // The top row has room for a third tile; the full bottom ones don't.
      expect(find.byKey(const Key('homeRowAdd_bottom_1')), findsNothing);
      await tester.tap(find.byKey(const Key('homeRowAdd_top_0')));
      await tester.pumpAndSettle();
      // Wide tiles need a row of their own: not offered here.
      expect(
          find.byKey(const Key('homeTileOption_ride_profile')), findsNothing);
      await choose(tester, 'homeTileOption_elev');
      expect((await savedLayout()).top.first,
          [HomeTile.speed, HomeTile.time, HomeTile.elevation]);

      await tester.tap(find.byKey(const Key('homeNewRow_bottom_2')));
      await tester.pumpAndSettle();
      await choose(tester, 'homeTileOption_ride_profile');
      expect((await savedLayout()).bottom.last, [HomeTile.rideProfile]);
      expect(find.text('RIDE'), findsOneWidget);
      expect(find.text('Starts with the ride'), findsOneWidget);
    });

    testWidgets('remove from the picker; back finishes editing',
        (tester) async {
      await pump(tester);
      await tester.longPress(tileAt(top, 0, 0));
      await tester.pumpAndSettle();
      await tester.tap(tileAt(bottom, 1, 0));
      await tester.pumpAndSettle();
      await choose(tester, 'homeTileRemove');
      expect(find.text('DIST'), findsNothing);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(container.read(homeLayoutEditingProvider), isFalse);
      expect(find.byKey(const Key('homeNewRow_top_0')), findsNothing);
      expect(find.text('CAD'), findsNothing); // the bike has no such sensor
    });
  });

  group('elevation profiles', () {
    final ride = RideMetrics.zero().copyWith(
      climbMeters: 85,
      elevationProfile: ElevationProfile([
        for (var i = 0; i <= 50; i++)
          ProfilePoint(i * 100.0, 500 + (i < 30 ? i * 3.0 : 90 - (i - 30))),
      ]),
    );
    const rideRow = HomeLayout(top: [], bottom: [
      [HomeTile.rideProfile]
    ]);

    testWidgets('the ride\'s: climb so far, lowest and highest point',
        (tester) async {
      await pump(tester, layout: rideRow, ride: ride);
      expect(find.text('RIDE'), findsOneWidget);
      expect(find.text('↑ 85 m'), findsOneWidget);
      expect(find.text('500'), findsOneWidget);
      expect(find.text('590'), findsOneWidget);
    });

    final route = FollowRoute.fromGpxPoints('Alps', [
      for (var i = 0; i <= 10; i++)
        (
          lat: 47 + i * 0.001,
          lon: 11.0,
          ele: 600.0 + (i <= 5 ? i * 20 : 100 - (i - 5) * 10),
          time: null,
        ),
    ]);
    const routeRow = HomeLayout(top: [], bottom: [
      [HomeTile.routeProfile]
    ]);

    testWidgets('the route\'s: climb and distance still ahead', (tester) async {
      final halfway = route.points[2].distanceFromStartMeters;
      await pump(tester, layout: routeRow, overrides: [
        followRouteProvider.overrideWith(() => _Following(route)),
        routeProgressProvider.overrideWithValue(RouteProgress(
          nearestSegmentIndex: 2,
          crossTrackMeters: 3,
          traveledMeters: halfway,
          remainingMeters: route.totalMeters - halfway,
          offRoute: false,
        )),
      ]);
      expect(find.text('ROUTE'), findsOneWidget);
      // 100 m of climb, 40 of it done.
      expect(find.textContaining('↑ 60 m to go'), findsOneWidget);
      expect(find.textContaining('0.89 km'), findsOneWidget);
    });

    testWidgets(
        'the route\'s is hidden when no route is followed (shown '
        'while editing)', (tester) async {
      await pump(tester, layout: routeRow);
      expect(find.text('ROUTE'), findsNothing);
      container.read(homeLayoutEditingProvider.notifier).set(true);
      await tester.pumpAndSettle();
      expect(find.text('Shown while following a route'), findsOneWidget);
    });

    testWidgets('a route without heights says so', (tester) async {
      final flat = FollowRoute.fromCoordinates(
          'Flat', const [(47.0, 11.0), (47.001, 11.0)]);
      await pump(tester, layout: routeRow, overrides: [
        followRouteProvider.overrideWith(() => _Following(flat)),
        routeProgressProvider.overrideWithValue(null),
      ]);
      expect(find.text('This route has no heights'), findsOneWidget);
    });
  });

  group('weather along the route', () {
    const weatherRow = HomeLayout(top: [], bottom: [
      [HomeTile.routeWeather]
    ]);
    final route = FollowRoute.fromCoordinates(
        'Short', const [(47.0, 11.0), (47.01, 11.0)]);

    testWidgets('hidden without a route (a hint while editing)',
        (tester) async {
      await pump(tester, layout: weatherRow);
      expect(find.text('WEATHER'), findsNothing);
      container.read(homeLayoutEditingProvider.notifier).set(true);
      await tester.pumpAndSettle();
      expect(find.text('WEATHER'), findsOneWidget);
      expect(find.text('Shown while following a route'), findsOneWidget);
    });

    testWidgets('following: shown, and a tap opens the details',
        (tester) async {
      final tapped = <HomeTile>[];
      await pump(tester,
          layout: weatherRow,
          overrides: [
            followRouteProvider.overrideWith(() => _Following(route)),
            routeWeatherProvider.overrideWithValue(null),
          ],
          onTileTap: (t) => () => tapped.add(t));
      expect(find.text('WEATHER'), findsOneWidget);
      await tester.tap(find.byKey(const Key('routeWeatherTile')));
      expect(tapped, [HomeTile.routeWeather]);
    });
  });

  group('WIND tile', () {
    final windLayout = HomeLayout.standard
        .replace(const TilePos(bottom, 1, 2), HomeTile.wind);
    final at = DateTime.utc(2026, 12, 10, 8, 0);

    Future<void> show(WidgetTester tester,
        {double? kmh = 20, double from = 90, double? heading = 90}) async {
      // A new scope each time (overrides are read once).
      await tester.pumpWidget(const SizedBox());
      await pump(tester, layout: windLayout, overrides: [
        currentWeatherProvider.overrideWith(() => _Weather(WeatherState(
            WeatherStatus.ready,
            CurrentWeather(
                time: at,
                temperatureC: 4,
                windKmh: kmh,
                windFromDegrees: kmh == null ? null : from)))),
        travelHeadingProvider.overrideWith(() => _Heading(heading)),
      ]);
    }

    Color valueColor(WidgetTester tester) => tester
        .widget<Text>(find.descendant(
            of: find.byKey(const Key('windTile')), matching: find.text('20')))
        .style!
        .color!;
    WindArrow arrow(WidgetTester tester) =>
        tester.widget<WindArrow>(find.byKey(const Key('windArrow')));

    testWidgets('riding into it: red, the arrow at the rider', (tester) async {
      await show(tester, from: 90, heading: 90);
      expect(find.text('WIND'), findsOneWidget);
      expect(find.text('km/h'), findsWidgets);
      expect(find.text('Open-Meteo'), findsOneWidget);
      expect(valueColor(tester), kHeadwindColor);
      expect(arrow(tester).degrees, 180);
      expect(arrow(tester).color, kHeadwindColor);
    });

    testWidgets('from behind green, from the side amber', (tester) async {
      await show(tester, from: 270, heading: 90);
      expect(valueColor(tester), kTailwindColor);
      expect(arrow(tester).degrees, 0);
      await show(tester, from: 0, heading: 90);
      expect(valueColor(tester), kSidewindColor);
      expect(arrow(tester).degrees, 90); // from the left, to the right
    });

    testWidgets('light wind: neutral; standing: where it comes from',
        (tester) async {
      await show(tester, kmh: 3, from: 90, heading: 90);
      expect(arrow(tester).color, kCalmWindColor);
      await show(tester, from: 266, heading: null);
      expect(find.byKey(const Key('windArrow')), findsNothing);
      expect(find.byKey(const Key('windFrom')), findsOneWidget);
      expect(find.text('W'), findsOneWidget);
      expect(valueColor(tester), kCalmWindColor);
    });

    testWidgets('no wind yet: a dash; a tap is for the details',
        (tester) async {
      final tapped = <HomeTile>[];
      await pump(tester,
          layout: windLayout,
          overrides: [
            currentWeatherProvider.overrideWith(() =>
                _Weather(const WeatherState(WeatherStatus.loading))),
            travelHeadingProvider.overrideWith(() => _Heading(null)),
          ],
          onTileTap: (t) => () => tapped.add(t));
      expect(find.descendant(
              of: find.byKey(const Key('windTile')), matching: find.text('—')),
          findsOneWidget);
      await tester.tap(find.byKey(const Key('windTile')));
      expect(tapped, [HomeTile.wind]);
    });

    testWidgets('mph with imperial units', (tester) async {
      await show(tester, kmh: 32.2);
      await container
          .read(settingsProvider.notifier)
          .update(const AppSettings(units: UnitSystem.imperial));
      await tester.pumpAndSettle();
      expect(find.descendant(
              of: find.byKey(const Key('windTile')), matching: find.text('20')),
          findsOneWidget);
    });
  });
}
