import 'package:cycle/core/db/database.dart';
import 'package:cycle/core/models/bike_profile.dart';
import 'package:cycle/core/models/chain_log.dart';
import 'package:cycle/core/models/ride_metrics.dart';
import 'package:cycle/core/services/bike_profiles/bike_profiles_state.dart';
import 'package:cycle/core/services/bike_profiles/chain_log_store.dart';
import 'package:cycle/features/chains/application/chain_providers.dart';
import 'package:cycle/features/dashboard/application/ride_providers.dart';
import 'package:cycle/features/settings/application/bike_profile_providers.dart';
import 'package:cycle/features/tracks/application/track_providers.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fakes.dart';

/// A recording state the test sets.
class _Recording extends RecordingController {
  _Recording(this.on);
  final bool on;
  @override
  bool build() => on;
}

Future<void> until(bool Function() done) async {
  for (var i = 0; i < 200 && !done(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

void main() {
  late AppDatabase db;
  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  final now = DateTime.now();
  DateTime daysAgo(int d) => now.subtract(Duration(days: d));

  Future<void> ride(double km, int ago, {String bike = 'road'}) async {
    final id = await db.createTrack(daysAgo(ago), bikeProfileId: bike);
    await db.finalizeTrack(id,
        endedAt: daysAgo(ago).add(const Duration(hours: 1)),
        distanceMeters: km * 1000,
        durationSeconds: 3600,
        avgSpeedMps: 5,
        maxSpeedMps: 9);
  }

  ChainLog onRoad({bool waxed = true}) => ChainLog(
        chains: const {
          'a': Chain(
              id: 'a',
              bikeId: 'road',
              name: 'A',
              startMeters: 1000000,
              remindAfterMeters: 100000,
              clock: '1@chain'),
        },
        events: {
          'm': ChainEvent(
              id: 'm',
              chainId: 'a',
              kind: ChainEventKind.mounted,
              at: daysAgo(30),
              clock: '1@chain'),
          if (waxed)
            'w': ChainEvent(
                id: 'w',
                chainId: 'a',
                kind: ChainEventKind.waxed,
                at: daysAgo(10),
                clock: '1@chain'),
        },
      );

  Future<ProviderContainer> build(ChainLog log,
      {bool recording = false, double rideMeters = 0, String active = 'road'}) async {
    final c = ProviderContainer(overrides: [
      appDatabaseProvider.overrideWithValue(db),
      chainLogStoreProvider.overrideWithValue(MemoryChainLogStore(log)),
      bikeProfilesStoreProvider.overrideWithValue(FakeBikeProfilesStore(
          BikeProfilesState(profiles: const [
        BikeProfile(id: 'road', name: 'Road', colorArgb: 1),
        BikeProfile(id: 'mtb', name: 'MTB', colorArgb: 2),
      ], activeId: active))),
      recordingProvider.overrideWith(() => _Recording(recording)),
      rideMetricsProvider.overrideWithValue(
          RideMetrics.zero().copyWith(distanceMeters: rideMeters)),
    ]);
    addTearDown(c.dispose);
    c.listen(activeChainTileProvider, (_, _) {});
    await until(() =>
        c.read(tracksProvider).hasValue &&
        c.read(bikeProfilesProvider).activeId != null &&
        c.read(chainLogProvider).chains.isNotEmpty);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    return c;
  }

  test('since waxing and in total, of the chain on the active bike', () async {
    await ride(40, 20); // after it was put on, before the waxing
    await ride(60, 5);
    await ride(25, 2);
    await ride(500, 3, bike: 'mtb');
    final c = await build(onRoad());
    final v = c.read(activeChainTileProvider)!;
    expect(v.chain.id, 'a');
    expect(v.sinceWaxMeters, 85000);
    expect(v.totalMeters, 1000000 + 125000);
    expect(v.checkDue, isFalse);
  });

  test('the ride being recorded counts as it goes, and can make it due',
      () async {
    await ride(60, 5);
    final c = await build(onRoad(), recording: true, rideMeters: 45000);
    final v = c.read(activeChainTileProvider)!;
    expect(v.sinceWaxMeters, 105000);
    expect(v.totalMeters, 1000000 + 105000);
    expect(v.checkDue, isTrue);
  });

  test('a ride distance from a battery test (not recording) doesn\'t count',
      () async {
    final c = await build(onRoad(), recording: false, rideMeters: 45000);
    expect(c.read(activeChainTileProvider)!.sinceWaxMeters, 0);
  });

  test('null for a bike without a chain on it', () async {
    final c = await build(onRoad(), active: 'mtb');
    expect(c.read(activeChainTileProvider), isNull);
  });
}
