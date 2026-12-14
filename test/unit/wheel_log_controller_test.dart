import 'package:cycle/core/db/database.dart';
import 'package:cycle/core/models/bike_kind.dart';
import 'package:cycle/core/models/bike_profile.dart';
import 'package:cycle/core/models/bike_settings.dart';
import 'package:cycle/core/models/bike_tyre.dart';
import 'package:cycle/core/models/wheel_log.dart';
import 'package:cycle/core/services/bike_profiles/bike_profiles_state.dart';
import 'package:cycle/core/services/bike_profiles/wheel_log_store.dart';
import 'package:cycle/core/sync/sync_clock.dart';
import 'package:cycle/features/dashboard/application/ride_providers.dart';
import 'package:cycle/features/settings/application/bike_profile_providers.dart';
import 'package:cycle/features/settings/application/settings_providers.dart';
import 'package:cycle/features/wheels/application/wheel_providers.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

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
const cube = BikeProfile(id: 'cube', name: 'Cube', colorArgb: 2);

/// Waits until [done] holds (async work the code under test doesn't await).
Future<void> until(bool Function() done) async {
  for (var i = 0; i < 200 && !done(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

void main() {
  late AppDatabase db;
  late MemoryWheelLogStore store;
  late ProviderContainer container;

  ProviderContainer build(
      {WheelLog log = WheelLog.empty, String activeId = 'fokus'}) {
    store = MemoryWheelLogStore(log);
    return ProviderContainer(overrides: [
      wheelLogStoreProvider.overrideWithValue(store),
      appDatabaseProvider.overrideWithValue(db),
      bikeProfilesStoreProvider.overrideWithValue(FakeBikeProfilesStore(
          BikeProfilesState(
              profiles: const [fokus, cube], activeId: activeId))),
      settingsStoreProvider.overrideWithValue(FakeSettingsStore()),
    ]);
  }

  /// A finished ride of [km] on [bike] ending at [end].
  Future<int> pastRide(double km, DateTime end, {String? bike = 'fokus'}) async {
    final start = end.subtract(const Duration(hours: 1));
    final id = await db.createTrack(start, bikeProfileId: bike);
    await db.finalizeTrack(id,
        endedAt: end,
        distanceMeters: km * 1000,
        durationSeconds: 3600,
        avgSpeedMps: 5,
        maxSpeedMps: 10);
    return id;
  }

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    container = build();
  });

  tearDown(() async {
    container.dispose();
    await db.close();
  });

  group('WheelLogController', () {
    test('adds a set, put on the bike, and saves it', () async {
      final notifier = container.read(wheelLogProvider.notifier);
      final at = DateTime(2026, 12, 1, 9);
      final s = await notifier.addSet(
          bikeId: 'fokus',
          name: '  Winter ',
          tyre: BikeTyre.studded,
          circumferenceMeters: 2.15,
          extraWeightKg: 0.8,
          putOnAt: at);
      final log = container.read(wheelLogProvider);
      expect(log.sets[s.id]!.name, 'Winter');
      expect(log.sets[s.id]!.tyre, BikeTyre.studded);
      expect(log.sets[s.id]!.clock, isNotNull);
      final e = log.events.values.single;
      expect(e.setId, s.id);
      expect(e.at, at);
      expect(store.log, log);
    });

    test('an edit before the stored log has loaded keeps the stored sets',
        () async {
      container.dispose();
      container = build(
          log: const WheelLog(sets: {
        'old': WheelSet(id: 'old', bikeId: 'fokus', name: 'Old', clock: '1@x'),
      }));
      await container.read(wheelLogProvider.notifier)
          .addSet(bikeId: 'fokus', name: 'New');
      expect(container.read(wheelLogProvider).sets.values.map((s) => s.name),
          unorderedEquals(['Old', 'New']));
      expect(store.log.sets, hasLength(2));
    });

    test('every edit gets a newer clock, even within a millisecond', () async {
      final notifier = container.read(wheelLogProvider.notifier);
      final s = await notifier.addSet(bikeId: 'fokus', name: 'A');
      await notifier.updateSet(s.copyWith(name: 'B'));
      final after = container.read(wheelLogProvider).sets[s.id]!;
      expect(SyncClock.compare(after.clock, s.clock), greaterThan(0));
      expect(after.name, 'B');
    });

    test('switches can be moved, deleted and brought back; sets deleted',
        () async {
      final notifier = container.read(wheelLogProvider.notifier);
      final s = await notifier.addSet(bikeId: 'fokus', name: 'A');
      final e = await notifier.putOn(s.id, DateTime(2026, 12, 2));
      await notifier.editEvent(e.id, DateTime(2026, 12, 1));
      expect(container.read(wheelLogProvider).events[e.id]!.at,
          DateTime(2026, 12, 1));
      await notifier.removeEvent(e.id);
      expect(container.read(wheelLogProvider).liveEvents, isEmpty);
      await notifier.removeEvent(e.id, removed: false);
      expect(container.read(wheelLogProvider).liveEvents, hasLength(1));
      await notifier.removeSet(s.id);
      expect(container.read(wheelLogProvider).sets[s.id]!.removed, isTrue);
      expect(container.read(wheelLogProvider).setsOf('fokus'), isEmpty);
    });

    test('sync merges its log over this one: an edit made meanwhile stays',
        () async {
      final notifier = container.read(wheelLogProvider.notifier);
      final mine = await notifier.addSet(bikeId: 'fokus', name: 'Mine');
      const theirs = WheelSet(
          id: 'theirs', bikeId: 'fokus', name: 'Theirs', clock: '1@phone2');
      await notifier.replaceFromSync(WheelLog.empty.putSet(theirs));
      final log = container.read(wheelLogProvider);
      expect(log.sets.keys, unorderedEquals([mine.id, 'theirs']));
      expect(store.log, log);
    });
  });

  test('wheelRidesOf: finished rides not in the trash', () {
    Track t(int id, {DateTime? ended, DateTime? deleted}) => Track(
          id: id,
          name: 'R',
          startedAt: DateTime(2026, 12, 1),
          endedAt: ended,
          deletedAt: deleted,
          distanceMeters: 1000.0 * id,
          durationSeconds: 60,
          avgSpeedMps: 5,
          maxSpeedMps: 6,
          bikeProfileId: 'fokus',
          pointsPurged: false,
        );
    final rides = wheelRidesOf([
      t(1, ended: DateTime(2026, 12, 1, 2)),
      t(2), // still recording
      t(3, ended: DateTime(2026, 12, 1, 2), deleted: DateTime(2026, 12, 2)),
    ]);
    expect(rides.map((r) => r.meters), [1000]);
    expect(rides.single.endedAt, DateTime(2026, 12, 1, 2));
    expect(rides.single.bikeId, 'fokus');
  });

  group('providers', () {
    test('the active bike with its wheel set; a switch applies at once',
        () async {
      container.listen(activeBikeSetupProvider, (_, _) {});
      await until(
          () => container.read(bikeProfilesProvider).activeId == 'fokus');
      expect(container.read(activeBikeSetupProvider).wheels, isNull);
      expect(container.read(activeBikeSetupProvider).tyre, BikeTyre.gravel);

      final notifier = container.read(wheelLogProvider.notifier);
      final winter = await notifier.addSet(
          bikeId: 'fokus',
          name: 'Winter',
          tyre: BikeTyre.studded,
          extraWeightKg: 1,
          putOnAt: DateTime.now());
      final setup = container.read(activeBikeSetupProvider);
      expect(setup.wheels!.id, winter.id);
      expect(setup.crr, BikeTyre.studded.crr);
      expect(setup.bikeWeightKg, 11);
      expect(setup.wheelCircumferenceMeters, 2.2); // none of its own

      // Another bike: its own wheels (none).
      await container.read(bikeProfilesProvider.notifier).setActive('cube');
      expect(container.read(activeBikeSetupProvider).wheels, isNull);
    });

    test('a ride\'s bike as it was when the ride ended', () async {
      container.read(bikeSetupLookupProvider);
      await until(
          () => container.read(bikeProfilesProvider).activeId == 'fokus');
      final notifier = container.read(wheelLogProvider.notifier);
      final winter = await notifier.addSet(
          bikeId: 'fokus', name: 'Winter', tyre: BikeTyre.studded);
      await notifier.putOn(winter.id, DateTime(2026, 12, 1));
      final lookup = container.read(bikeSetupLookupProvider);
      expect(lookup('fokus', at: DateTime(2026, 11, 30)).tyre, BikeTyre.gravel);
      expect(lookup('fokus', at: DateTime(2026, 12, 2)).tyre, BikeTyre.studded);
      // No bike (an import): the active bike's.
      expect(lookup(null, at: DateTime(2026, 12, 2)).wheels!.id, winter.id);
      expect(lookup('cube', at: DateTime(2026, 12, 2)).wheels, isNull);
    });

    test('distances from the rides list', () async {
      container.listen(wheelStatsProvider, (_, _) {});
      final notifier = container.read(wheelLogProvider.notifier);
      final summer = await notifier.addSet(
          bikeId: 'fokus', name: 'Summer', putOnAt: DateTime(2026, 6, 1));
      final winter = await notifier.addSet(
          bikeId: 'fokus', name: 'Winter', putOnAt: DateTime(2026, 12, 1));
      await pastRide(30, DateTime(2026, 7, 1));
      await pastRide(20, DateTime(2026, 12, 3));
      await pastRide(99, DateTime(2026, 12, 3), bike: 'cube');
      final trashed = await pastRide(99, DateTime(2026, 12, 4));
      await db.deleteTrack(trashed);
      await until(() =>
          (container.read(wheelStatsProvider)[winter.id]?.meters ?? 0) > 0);
      final stats = container.read(wheelStatsProvider);
      expect(stats[summer.id]!.meters, 30000);
      expect(stats[winter.id]!.meters, 20000);
      expect(stats[winter.id]!.onBike, isTrue);
      expect(stats[summer.id]!.onBike, isFalse);
    });
  });
}
