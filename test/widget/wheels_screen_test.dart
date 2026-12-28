import 'package:cycle/core/db/database.dart';
import 'package:cycle/core/models/bike_kind.dart';
import 'package:cycle/core/models/bike_profile.dart';
import 'package:cycle/core/models/bike_settings.dart';
import 'package:cycle/core/models/bike_tyre.dart';
import 'package:cycle/core/models/wheel_log.dart';
import 'package:cycle/core/services/bike_profiles/bike_profiles_state.dart';
import 'package:cycle/core/services/bike_profiles/wheel_log_store.dart';
import 'package:cycle/core/services/settings/app_settings.dart';
import 'package:cycle/features/dashboard/application/ride_providers.dart';
import 'package:cycle/features/settings/application/bike_profile_providers.dart';
import 'package:cycle/features/settings/application/settings_providers.dart';
import 'package:cycle/features/settings/presentation/bike_settings_screen.dart';
import 'package:cycle/features/settings/presentation/widgets/bike_profile_picker.dart';
import 'package:cycle/features/wheels/application/wheel_providers.dart';
import 'package:cycle/features/wheels/presentation/wheels_screen.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../support/fakes.dart';

const fokus = BikeProfile(
    id: 'fokus',
    name: 'Fokus',
    colorArgb: 1,
    settings: BikeSettings(
        kind: BikeKind.gravel,
        weightKg: 10,
        tyre: BikeTyre.gravel,
        wheelCircumferenceMeters: 2.2));
const bikes = BikeProfilesState(
  profiles: [fokus, BikeProfile(id: 'cube', name: 'Cube', colorArgb: 2)],
  activeId: 'fokus',
);

final now = DateTime.now();
DateTime daysAgo(int d) => now.subtract(Duration(days: d));

const summer = WheelSet(
    id: 'summer', bikeId: 'fokus', name: 'Summer', clock: '000000000000001@w');
const winter = WheelSet(
    id: 'winter',
    bikeId: 'fokus',
    name: 'Winter',
    tyre: BikeTyre.studded,
    circumferenceMeters: 2.15,
    extraWeightKg: 0.8,
    clock: '000000000000001@w');

/// Summer wheels on 30 days ago, winter wheels 10 days ago.
WheelLog seededLog() => WheelLog.empty
    .putSet(summer)
    .putSet(winter)
    .putSet(const WheelSet(id: 'cube1', bikeId: 'cube', name: 'Race'))
    .putEvent(WheelEvent(
        id: 'e1', setId: 'summer', at: daysAgo(30), clock: '000000000000001@w'))
    .putEvent(WheelEvent(
        id: 'e2', setId: 'winter', at: daysAgo(10), clock: '000000000000001@w'));

/// A widget test that unmounts at the end, so drift's watch-stream timer is
/// cleared before the framework checks for pending timers.
void wheelTest(String description, Future<void> Function(WidgetTester) body) =>
    testWidgets(description, (tester) async {
      await body(tester);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
    });

void main() {
  late AppDatabase db;
  late MemoryWheelLogStore store;

  Future<void> ride(double km, int ago, {String bike = 'fokus'}) async {
    final start = daysAgo(ago);
    final id = await db.createTrack(start, bikeProfileId: bike);
    await db.finalizeTrack(id,
        endedAt: start.add(const Duration(hours: 2)),
        distanceMeters: km * 1000,
        durationSeconds: 7200,
        avgSpeedMps: 7,
        maxSpeedMps: 12);
  }

  Future<void> pump(WidgetTester tester,
      {WheelLog? log,
      AppSettings settings = const AppSettings(),
      Widget? home}) async {
    tester.view.physicalSize = const Size(1080, 2600);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    store = MemoryWheelLogStore(log ?? seededLog());
    await tester.pumpWidget(ProviderScope(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        wheelLogStoreProvider.overrideWithValue(store),
        bikeProfilesStoreProvider.overrideWithValue(FakeBikeProfilesStore(bikes)),
        settingsStoreProvider.overrideWithValue(FakeSettingsStore(settings)),
      ],
      child: MaterialApp(home: home ?? const WheelsScreen(bikeId: 'fokus')),
    ));
    await tester.pumpAndSettle();
  }

  String text(WidgetTester tester, String key) =>
      tester.widget<Text>(find.byKey(Key(key))).data!;

  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  wheelTest('each set with its values, its distance and which one is on',
      (tester) async {
    await tester.runAsync(() async {
      await ride(40, 20); // summer
      await ride(25, 5); // winter
      await ride(12, 2); // winter
      await ride(99, 3, bike: 'cube');
    });
    await pump(tester);

    expect(text(tester, 'wheelSetTitle_winter'), 'Winter · on the bike');
    expect(text(tester, 'wheelSetTitle_summer'), 'Summer');
    expect(find.byKey(const Key('wheelSet_cube1')), findsNothing);
    expect(text(tester, 'wheelSetSummary_winter'),
        'Spikes · 2150 mm · +0.8 kg · 37 km');
    expect(text(tester, 'wheelSetSummary_summer'),
        'The bike\'s tyres (gravel) · the bike\'s wheel size · 40 km');
    // Only the set that isn't on can be put on.
    expect(find.byKey(const Key('wheelSetPutOn_winter')), findsNothing);
    expect(find.byKey(const Key('wheelSetPutOn_summer')), findsOneWidget);
    // The switches, newest first.
    expect(find.text('Winter put on'), findsOneWidget);
    expect(find.text('Summer put on'), findsOneWidget);
  });

  wheelTest('in imperial units: miles and pounds', (tester) async {
    await pump(tester, settings: const AppSettings(units: UnitSystem.imperial));
    expect(text(tester, 'wheelSetSummary_winter'),
        'Spikes · 2150 mm · +1.8 lb · 0 mi');
  });

  wheelTest('put on with one tap, and undone', (tester) async {
    await pump(tester);
    await tester.tap(find.byKey(const Key('wheelSetPutOn_summer')));
    await tester.pumpAndSettle();
    expect(find.text('Summer on Fokus now'), findsOneWidget);
    expect(text(tester, 'wheelSetTitle_summer'), 'Summer · on the bike');
    expect(store.log.liveEvents.last.setId, 'summer');

    await tester.tap(find.byKey(const Key('wheelSetPutOnUndo')));
    await tester.pumpAndSettle();
    expect(text(tester, 'wheelSetTitle_winter'), 'Winter · on the bike');
    expect(store.log.liveEvents.last.setId, 'winter');
  });

  wheelTest('a new set: name, tyres, wheel size, extra weight, on the bike',
      (tester) async {
    await pump(tester, log: WheelLog.empty);
    await tester.tap(find.byKey(const Key('wheelSetAdd')));
    await tester.pumpAndSettle();
    // The first set goes on the bike unless unticked.
    expect(
        tester
            .widget<CheckboxListTile>(find.byKey(const Key('wheelSetPutOnNow')))
            .value,
        isTrue);
    await tester.enterText(find.byKey(const Key('wheelSetName')), 'Winter');
    await tester.tap(find.byKey(const Key('wheelSetTyre')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('wheelSetTyre_studded')).last);
    await tester.pumpAndSettle();
    await tester.enterText(
        find.byKey(const Key('wheelSetCircumference')), '2150');
    await tester.enterText(find.byKey(const Key('wheelSetExtraWeight')), '0,8');
    await tester.tap(find.byKey(const Key('wheelSetSave')));
    await tester.pumpAndSettle();

    final s = store.log.sets.values.single;
    expect(s.name, 'Winter');
    expect(s.tyre, BikeTyre.studded);
    expect(s.circumferenceMeters, 2.15);
    expect(s.extraWeightKg, closeTo(0.8, 1e-9));
    expect(store.log.liveEvents.single.setId, s.id);
    expect(text(tester, 'wheelSetTitle_${s.id}'), 'Winter · on the bike');
  });

  wheelTest('a wheel size or weight out of range is refused', (tester) async {
    await pump(tester, log: WheelLog.empty);
    await tester.tap(find.byKey(const Key('wheelSetAdd')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('wheelSetCircumference')), '21');
    await tester.tap(find.byKey(const Key('wheelSetSave')));
    await tester.pumpAndSettle();
    expect(text(tester, 'wheelSetError'), 'Wheel size: between 500 and 4000 mm');
    await tester.enterText(find.byKey(const Key('wheelSetCircumference')), '');
    await tester.enterText(find.byKey(const Key('wheelSetExtraWeight')), '50');
    await tester.tap(find.byKey(const Key('wheelSetSave')));
    await tester.pumpAndSettle();
    expect(text(tester, 'wheelSetError'),
        'Extra weight: between -10 and 20 kg');
    expect(store.log.sets, isEmpty);

    // Empty fields: the bike's own; no name: numbered.
    await tester.enterText(find.byKey(const Key('wheelSetExtraWeight')), '');
    await tester.tap(find.byKey(const Key('wheelSetSave')));
    await tester.pumpAndSettle();
    final s = store.log.sets.values.single;
    expect(s.name, 'Wheels 1');
    expect(s.tyre, isNull);
    expect(s.circumferenceMeters, isNull);
    expect(s.extraWeightKg, 0);
  });

  wheelTest('editing a set: back to the bike\'s tyres', (tester) async {
    await pump(tester);
    await tester.tap(find.byKey(const Key('wheelSet_winter')));
    await tester.pumpAndSettle();
    expect(find.text('Winter'), findsWidgets); // the name preset
    await tester.tap(find.byKey(const Key('wheelSetTyre')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('The bike\'s (gravel)').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('wheelSetSave')));
    await tester.pumpAndSettle();
    final s = store.log.sets['winter']!;
    expect(s.tyre, isNull);
    expect(s.circumferenceMeters, 2.15); // unchanged
    expect(s.extraWeightKg, closeTo(0.8, 1e-9));
    expect(s.clock, isNot(winter.clock));
  });

  wheelTest('a set and a switch can be deleted, and brought back',
      (tester) async {
    await pump(tester);
    await tester.tap(find.byKey(const Key('wheelEventDelete_e2')));
    await tester.pumpAndSettle();
    expect(text(tester, 'wheelSetTitle_summer'), 'Summer · on the bike');
    await tester.tap(find.byKey(const Key('wheelEventDeleteUndo')));
    await tester.pumpAndSettle();
    expect(text(tester, 'wheelSetTitle_winter'), 'Winter · on the bike');

    await tester.tap(find.byKey(const Key('wheelSetDelete_summer')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('wheelSet_summer')), findsNothing);
    expect(store.log.sets['summer']!.removed, isTrue);
    await tester.tap(find.byKey(const Key('wheelSetDeleteUndo')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('wheelSet_summer')), findsOneWidget);
    expect(store.log.sets['summer']!.removed, isFalse);
  });

  wheelTest('the bike\'s settings: the set on the bike, and its values',
      (tester) async {
    final router = GoRouter(routes: [
      GoRoute(
          path: '/',
          builder: (_, _) => const BikeSettingsScreen(bikeId: 'fokus')),
      GoRoute(
          path: '/bike-profiles/:id/wheels',
          builder: (_, s) => WheelsScreen(bikeId: s.pathParameters['id']!)),
    ]);
    tester.view.physicalSize = const Size(1080, 4000);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    store = MemoryWheelLogStore(seededLog());
    await tester.pumpWidget(ProviderScope(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        wheelLogStoreProvider.overrideWithValue(store),
        bikeProfilesStoreProvider.overrideWithValue(FakeBikeProfilesStore(bikes)),
        settingsStoreProvider.overrideWithValue(FakeSettingsStore()),
      ],
      child: MaterialApp.router(routerConfig: router),
    ));
    await tester.pumpAndSettle();

    expect(find.text('Winter on the bike · 0 km'), findsOneWidget);
    expect(find.text('Spikes — Winter are on the bike'), findsOneWidget);
    expect(find.text('2150 mm — Winter are on the bike'), findsOneWidget);
    expect(find.textContaining('+0.8 kg with Winter'), findsOneWidget);

    // The tyres row opens the wheel sets (the bike's own tyres aren't used).
    await tester.tap(find.byKey(const Key('bikeTyreTile')));
    await tester.pumpAndSettle();
    expect(find.byType(WheelsScreen), findsOneWidget);
  });

  testWidgets('the bike chip\'s sheet switches wheels with one tap',
      (tester) async {
    WheelSet? picked;
    String? result = 'unset';
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () async {
            result = await showBikeProfilePicker(context,
                profiles: bikes.profiles,
                currentId: 'fokus',
                wheelSets: const [summer, winter],
                wheelsOnId: 'winter',
                onWheels: (s) => picked = s);
          },
          child: const Text('open'),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('Wheels'), findsOneWidget);
    // The set on the bike is checked.
    expect(
        find.descendant(
            of: find.byKey(const Key('wheelSetOption_winter')),
            matching: find.byIcon(Icons.check)),
        findsOneWidget);
    expect(find.text('Spikes'), findsOneWidget);

    // Tapping the set already on changes nothing.
    await tester.tap(find.byKey(const Key('wheelSetOption_winter')));
    await tester.pumpAndSettle();
    expect(picked, isNull);
    expect(result, isNull);

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('wheelSetOption_summer')));
    await tester.pumpAndSettle();
    expect(picked, summer);
    expect(result, isNull); // no bike picked
  });

  testWidgets('without wheel sets (or for a past ride) no wheels section',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () => showBikeProfilePicker(context,
              profiles: bikes.profiles, currentId: 'fokus'),
          child: const Text('open'),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('Wheels'), findsNothing);
    expect(find.byKey(const Key('bikeProfileOption_cube')), findsOneWidget);
  });
}
