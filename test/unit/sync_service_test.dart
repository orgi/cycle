import 'dart:io';

import 'package:cycle/core/db/database.dart';
import 'package:cycle/core/metrics/chain_distance.dart';
import 'package:cycle/core/metrics/wheel_sets.dart';
import 'package:cycle/core/models/bike_profile.dart';
import 'package:cycle/core/models/bike_tyre.dart';
import 'package:cycle/core/models/chain_log.dart';
import 'package:cycle/core/models/wheel_log.dart';
import 'package:cycle/core/sensors/gatt.dart';
import 'package:cycle/core/sensors/sensor_catalog.dart';
import 'package:cycle/core/services/backup_service.dart';
import 'package:cycle/core/services/bike_profiles/bike_profiles_state.dart';
import 'package:cycle/core/services/sync/sync_store.dart';
import 'package:cycle/core/sync/profile_sync.dart';
import 'package:cycle/core/sync/ride_doc.dart';
import 'package:cycle/core/sync/sync_service.dart';
import 'package:cycle/core/sync/webdav_client.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fake_webdav_server.dart';

/// A shared fake wall clock, advanced explicitly so edit order is deterministic.
var _now = DateTime(2026, 6, 1, 12);
DateTime _tick() => _now = _now.add(const Duration(seconds: 1));

/// One simulated phone: its own DB, backups folder and bike profiles.
class Phone {
  Phone(this.tmp)
      : db = AppDatabase(NativeDatabase.memory())..now = _tick {
    backups = BackupService(db, directory: () async => tmp);
    sync = SyncService(
      db: db,
      backups: backups,
      loadProfiles: () async => profiles,
      saveProfiles: (s) async => profiles = s,
      loadSensors: () async => sensors,
      saveSensors: (c) async => sensors = c,
      loadChains: () async => chains,
      saveChains: (c) async => chains = c,
      loadWheels: () async => wheels,
      saveWheels: (w) async => wheels = w,
      probeTimeout: const Duration(seconds: 2),
    );
  }

  final Directory tmp;
  final AppDatabase db;
  late final BackupService backups;
  late final SyncService sync;
  SensorCatalog sensors = SensorCatalog.empty;
  ChainLog chains = ChainLog.empty;
  WheelLog wheels = WheelLog.empty;
  BikeProfilesState profiles = const BikeProfilesState(
    profiles: [BikeProfile(id: 'seed', name: 'Bike 1', colorArgb: 1)],
    activeId: 'seed',
  );

  Future<int> ride(DateTime start, {String name = 'Ride', int points = 3}) async {
    final id = await db.createTrack(start, name: name);
    for (var i = 0; i < points; i++) {
      await db.addPoint(TrackPointsCompanion.insert(
        trackId: id,
        time: start.add(Duration(seconds: i)),
        latitude: 47 + i / 1000,
        longitude: 11,
        heartRate: const Value(150),
        motionForward: Value(i == 0 ? null : 0.1 * i),
      ));
    }
    await db.finalizeTrack(id,
        endedAt: start.add(Duration(seconds: points)),
        distanceMeters: 100.0 * points,
        durationSeconds: points,
        avgSpeedMps: 5,
        maxSpeedMps: 9);
    return id;
  }

  Future<Track> only() async => (await db.allTracks()).single;

  /// Saves a route as following it does.
  Future<void> route(String id, {String name = 'Loop'}) => db.saveRoute(
      id: id, name: name, gpx: _routeGpx(id), distanceMeters: 1200);

  Future<List<SavedRouteInfo>> routes() => db.watchSavedRoutes().first;

  Future<List<String>> backupNames() async =>
      (await backups.listBackups()).map((b) => b.name).toList();
}

String _routeGpx(String id) => '<gpx><trk><name>$id</name></trk></gpx>';

void main() {
  late FakeWebDavServer server;
  late Directory tmp;
  late SyncConfig config;
  var phoneCount = 0;

  Phone newPhone() {
    final dir = Directory('${tmp.path}/phone${phoneCount++}')..createSync();
    final p = Phone(dir);
    addTearDown(p.db.close);
    return p;
  }

  final start = DateTime.utc(2026, 5, 30, 7, 15, 0);

  setUp(() async {
    server = await FakeWebDavServer.start();
    tmp = await Directory.systemTemp.createTemp('cycle_sync');
    config = SyncConfig(
      primaryUrl: server.url,
      username: 'alice',
      password: 'app-pass',
      allowHttp: true,
    );
  });
  tearDown(() async {
    await server.close();
    await tmp.delete(recursive: true);
  });

  test('a ride recorded on one phone arrives complete on another', () async {
    final a = newPhone(), b = newPhone();
    final id = await a.ride(start, name: 'Morning');
    await a.db.setTrackBikeProfile(id, 'seed');

    final ra = await a.sync.sync(config);
    expect(ra.uploaded, 1);
    expect(server.filesIn('Cycle/rides/'), hasLength(1));

    final rb = await b.sync.sync(config);
    expect(rb.downloaded, 1);
    final t = await b.only();
    expect(t.name, 'Morning');
    expect(t.startedAt.toUtc(), start);
    expect(t.distanceMeters, 300);
    final pts = await b.db.pointsFor(t.id);
    expect(pts, hasLength(3));
    expect(pts.first.heartRate, 150);
    expect(pts.map((p) => p.motionForward), [null, 0.1, 0.2]);

    // Both took a full backup before their first sync.
    expect((await a.backupNames()).any((n) => n.contains('pre_first_sync')), isTrue);
    expect((await b.backupNames()).any((n) => n.contains('pre_first_sync')), isTrue);
  });

  test('a second round with nothing new transfers nothing', () async {
    final a = newPhone(), b = newPhone();
    await a.ride(start);
    await a.sync.sync(config);
    await b.sync.sync(config);
    server.log.clear();

    final r = await b.sync.sync(config);
    expect(r.downloaded, 0);
    expect(r.uploaded, 0);
    expect(server.log.where((l) => l.startsWith('GET') && l.contains('/rides/')), isEmpty);
    expect(server.log.where((l) => l.startsWith('PUT') && l.contains('/rides/')), isEmpty);
  });

  test('rename on one phone + bike change on the other: both kept everywhere',
      () async {
    final a = newPhone(), b = newPhone();
    await a.ride(start);
    await a.sync.sync(config);
    await b.sync.sync(config);

    await a.db.renameTrack((await a.only()).id, 'Lake loop');
    await b.db.setTrackBikeProfile((await b.only()).id, 'gravel');
    await a.sync.sync(config);
    await b.sync.sync(config);
    await a.sync.sync(config);

    for (final p in [a, b]) {
      final t = await p.only();
      expect(t.name, 'Lake loop');
      expect(t.bikeProfileId, 'gravel');
    }
    // Converged: one file per ride left on the server.
    expect(server.filesIn('Cycle/rides/'), hasLength(1));
  });

  test('a deletion goes to the trash on the other phone, after a safety backup;'
      ' a restore there brings it back everywhere', () async {
    final a = newPhone(), b = newPhone();
    await a.ride(start);
    await a.sync.sync(config);
    await b.sync.sync(config);

    await a.db.deleteTrack((await a.only()).id);
    await a.sync.sync(config);
    await b.sync.sync(config);

    expect(await b.db.allTracks(), isEmpty);
    final trashed = (await b.db.watchDeletedTracks().first).single;
    expect(await b.db.pointsFor(trashed.id), hasLength(3)); // still restorable
    expect((await b.backupNames()).any((n) => n.startsWith('cycle_backup_auto_')), isTrue);

    await b.db.restoreTrack(trashed.id);
    await b.sync.sync(config);
    await a.sync.sync(config);
    expect(await a.db.allTracks(), hasLength(1));
    expect(await a.db.pointsFor((await a.only()).id), hasLength(3));
  });

  test('a purge spreads and the server keeps only a points-less marker', () async {
    final a = newPhone(), b = newPhone();
    await a.ride(start);
    await a.sync.sync(config);
    await b.sync.sync(config);

    final id = (await a.only()).id;
    await a.db.deleteTrack(id);
    await a.db.purgeTrack(id);
    await a.sync.sync(config);
    await b.sync.sync(config);

    final marker = (await b.db.allTracksIncludingDeleted()).single;
    expect(marker.pointsPurged, isTrue);
    expect(await b.db.pointsFor(marker.id), isEmpty);
    final files = server.filesIn('Cycle/rides/');
    expect(files, hasLength(1));
    final remote = RideDoc.decode(server.files[files.single]!);
    expect(remote.geometry.points, isEmpty);
    expect(remote.isDeleted, isTrue);
  });

  test('a phone that was offline catches up, then the other converges', () async {
    final a = newPhone(), b = newPhone();
    await a.ride(start, name: 'A1');
    await a.sync.sync(config);

    server.online = false;
    await b.ride(start.add(const Duration(days: 1)), name: 'B1');
    await expectLater(b.sync.sync(config), throwsA(isA<SyncUnreachable>()));

    server.online = true;
    await b.sync.sync(config);
    await a.sync.sync(config);
    for (final p in [a, b]) {
      expect((await p.db.allTracks()).map((t) => t.name).toSet(), {'A1', 'B1'});
    }
  });

  test('the second address is used when the first does not answer', () async {
    final a = newPhone();
    await a.ride(start);
    final dead = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final deadUrl = 'http://127.0.0.1:${dead.port}/dav/';
    await dead.close();

    final r = await a.sync.sync(SyncConfig(
      primaryUrl: deadUrl,
      fallbackUrl: server.url,
      username: 'alice',
      password: 'app-pass',
      allowHttp: true,
    ));
    expect(r.address, server.url);
    expect(r.uploaded, 1);
  });

  test('http is refused unless allowed', () async {
    final a = newPhone();
    await expectLater(
      a.sync.sync(SyncConfig(primaryUrl: server.url, username: 'alice', password: 'app-pass')),
      throwsA(isA<SyncUnreachable>()),
    );
  });

  test('wrong credentials are reported, not treated as unreachable', () async {
    final a = newPhone();
    await expectLater(
      a.sync.sync(SyncConfig(
          primaryUrl: server.url, username: 'alice', password: 'nope', allowHttp: true)),
      throwsA(isA<WebDavException>().having((e) => e.statusCode, 'status', 401)),
    );
  });

  test('the ride being recorded is not synced', () async {
    final a = newPhone();
    await a.db.createTrack(start); // never finalised
    final r = await a.sync.sync(config);
    expect(r.uploaded, 0);
    expect(server.filesIn('Cycle/rides/'), isEmpty);
  });

  test('a synced ride reopened to continue it is left alone until it stops',
      () async {
    final a = newPhone(), b = newPhone();
    final id = await a.ride(start);
    await a.sync.sync(config);
    await b.sync.sync(config);
    // A manual start on A continues the ride (and the app dies before it
    // stops again) while B renames it: B's copy must not come back to A as a
    // second ride meanwhile.
    await a.db.reopenTrack(id);
    await b.db.renameTrack((await b.only()).id, 'Renamed on B');
    await b.sync.sync(config);
    final r = await a.sync.sync(config);
    expect(r.downloaded, 0);
    expect(await a.db.allTracksIncludingDeleted(), hasLength(1));

    // Finished again (stopped, or recovered at the next launch): B's rename
    // arrives, still one ride, and A's longer ride reaches B.
    await a.db.finalizeTrack(id,
        endedAt: start.add(const Duration(minutes: 5)),
        distanceMeters: 900,
        durationSeconds: 300,
        avgSpeedMps: 3,
        maxSpeedMps: 9);
    await a.sync.sync(config);
    final ra = await a.only();
    expect(ra.name, 'Renamed on B');
    expect(ra.distanceMeters, 900);
    await b.sync.sync(config);
    expect((await b.only()).distanceMeters, 900);
  });

  test('a fresh phone adopts the existing bikes instead of adding "Bike 1"', () async {
    final a = newPhone(), b = newPhone();
    a.profiles = const BikeProfilesState(
      profiles: [
        BikeProfile(id: 'road', name: 'Road', colorArgb: 1, clock: '000000000000005@x'),
        BikeProfile(id: 'mtb', name: 'MTB', colorArgb: 2, clock: '000000000000006@x'),
      ],
      activeId: 'road',
    );
    await a.sync.sync(config);
    await b.sync.sync(config);

    expect(b.profiles.profiles.map((p) => p.name).toSet(), {'Road', 'MTB'});
    expect(b.profiles.activeId, isNotNull);
    await a.sync.sync(config);
    expect(a.profiles.profiles.map((p) => p.name).toSet(), {'Road', 'MTB'});
  });

  test('a copy changed meanwhile on the server is never pruned', () async {
    final a = newPhone();
    await a.ride(start);
    await a.sync.sync(config);
    final path = server.filesIn('Cycle/rides/').single;
    final client = WebDavClient(
        baseUrl: Uri.parse(server.url), username: 'alice', password: 'app-pass');
    addTearDown(client.close);
    final staleEtag = server.etags[path];
    server.etags[path] = 'changed';
    expect(await client.delete(path, ifMatch: staleEtag), isFalse);
    expect(server.files.containsKey(path), isTrue);
  });

  test('delete on one phone vs a later rename on another: the ride stays, '
      'and both phones and the server converge', () async {
    final a = newPhone(), b = newPhone();
    await a.ride(start);
    await a.sync.sync(config);
    await b.sync.sync(config);

    await a.db.deleteTrack((await a.only()).id);
    await b.db.renameTrack((await b.only()).id, 'Still riding this');
    await a.sync.sync(config);
    await b.sync.sync(config);
    await a.sync.sync(config);
    await b.sync.sync(config);

    for (final p in [a, b]) {
      expect((await p.only()).name, 'Still riding this');
    }
    expect(server.filesIn('Cycle/rides/'), hasLength(1));
  });

  test('three phones editing different rides converge round-robin', () async {
    final phones = [newPhone(), newPhone(), newPhone()];
    for (var i = 0; i < 3; i++) {
      await phones[i].ride(start.add(Duration(days: i)), name: 'P$i');
    }
    for (var round = 0; round < 2; round++) {
      for (final p in phones) {
        await p.sync.sync(config);
      }
    }
    await phones[0].db.renameTrack(
        (await phones[0].db.allTracks()).firstWhere((t) => t.name == 'P2').id,
        'P2 renamed on 0');
    await phones[2].db.deleteTrack(
        (await phones[2].db.allTracks()).firstWhere((t) => t.name == 'P1').id);
    for (var round = 0; round < 2; round++) {
      for (final p in phones) {
        await p.sync.sync(config);
      }
    }
    for (final p in phones) {
      expect((await p.db.allTracks()).map((t) => t.name).toSet(),
          {'P0', 'P2 renamed on 0'});
    }
    expect(server.filesIn('Cycle/rides/'), hasLength(3));
  });

  test('the same bikes created on two phones end up once, with every ride '
      'on the surviving bike, and stay quiet afterwards', () async {
    final a = newPhone(), b = newPhone();
    a.profiles = const BikeProfilesState(profiles: [
      BikeProfile(id: '1700000000001', name: 'Road', colorArgb: 1, clock: '000000000000005@a'),
      BikeProfile(id: '1700000000002', name: 'Gravel', colorArgb: 2, clock: '000000000000005@a'),
    ], activeId: '1700000000001');
    b.profiles = const BikeProfilesState(profiles: [
      BikeProfile(id: '1800000000001', name: 'Road', colorArgb: 3, clock: '000000000000007@b'),
      BikeProfile(id: '1800000000002', name: 'Gravel', colorArgb: 4, clock: '000000000000007@b'),
    ], activeId: '1800000000002');
    final ra = await a.ride(start, name: 'A road ride');
    await a.db.setTrackBikeProfile(ra, '1700000000001');
    final rb = await b.ride(start.add(const Duration(days: 1)), name: 'B gravel ride');
    await b.db.setTrackBikeProfile(rb, '1800000000002');

    for (final p in [a, b, a, b]) {
      await p.sync.sync(config);
    }

    for (final p in [a, b]) {
      expect(p.profiles.profiles.map((x) => x.name).toList()..sort(), ['Gravel', 'Road']);
      final bikes = {
        for (final t in await p.db.allTracks()) t.name: t.bikeProfileId,
      };
      expect(bikes, {
        'A road ride': '1700000000001',
        'B gravel ride': '1700000000002',
      });
    }
    expect(b.profiles.activeId, '1700000000002'); // B's active bike, merged

    final quiet = await b.sync.sync(config);
    expect((quiet.downloaded, quiet.uploaded), (0, 0));
    expect(server.filesIn('Cycle/rides/'), hasLength(2));
  });

  test('the sensor list and each bike\'s sensor choice reach the other phone',
      () async {
    final a = newPhone(), b = newPhone();
    a.profiles = const BikeProfilesState(profiles: [
      BikeProfile(id: 'road', name: 'Road', colorArgb: 1, clock: '000000000000005@a',
          sensorKeys: {'hrm-pro:123456', 'spd-77'}, sensorsClock: '000000000000006@a'),
    ], activeId: 'road');
    a.sensors = const SensorCatalog()
        .put(const KnownSensor(name: 'HRM-Pro:123456', kinds: {SensorKind.heartRate},
            address: 'AA:BB:CC:00:00:01', clock: '000000000000006@a'))
        .put(const KnownSensor(name: 'SPD-77', kinds: {SensorKind.speedCadence},
            clock: '000000000000006@a'));
    b.profiles = const BikeProfilesState(profiles: [
      BikeProfile(id: 'road2', name: 'road', colorArgb: 3, clock: '000000000000004@b'),
    ], activeId: 'road2');

    for (final p in [a, b, a]) {
      await p.sync.sync(config);
    }
    for (final p in [a, b]) {
      expect(p.sensors.active.map((s) => s.name).toSet(), {'HRM-Pro:123456', 'SPD-77'});
      final road = p.profiles.profiles.single;
      expect(road.sensorKeys, {'hrm-pro:123456', 'spd-77'});
    }
    expect(b.sensors['hrm-pro:123456']!.address, 'AA:BB:CC:00:00:01');
  });

  test('chains and their log reach the other phone; edits on both phones '
      'converge, on the merged bike', () async {
    final a = newPhone(), b = newPhone();
    a.profiles = const BikeProfilesState(profiles: [
      BikeProfile(id: 'road', name: 'Road', colorArgb: 1, clock: '000000000000005@a'),
    ], activeId: 'road');
    // The same bike, created separately on B: merged into A's id.
    b.profiles = const BikeProfilesState(profiles: [
      BikeProfile(id: 'road2', name: 'Road', colorArgb: 2, clock: '000000000000004@b'),
    ], activeId: 'road2');
    final mounted = DateTime(2026, 5, 1);
    a.chains = ChainLog(
      chains: const {
        'c1': Chain(id: 'c1', bikeId: 'road', name: 'Chain A',
            remindAfterMeters: 300000, clock: '000000000000006@chain'),
      },
      events: {
        'e1': ChainEvent(id: 'e1', chainId: 'c1', kind: ChainEventKind.mounted,
            at: mounted, clock: '000000000000006@chain'),
      },
    );
    await a.sync.sync(config);
    await b.sync.sync(config);
    expect(b.chains, a.chains);

    // Meanwhile: A renames the chain, B logs a waxing and adds a spare.
    a.chains = a.chains.putChain(a.chains.chains['c1']!
        .copyWith(name: 'Blue', clock: '000000000000009@chain'));
    b.chains = b.chains
        .putEvent(ChainEvent(id: 'e2', chainId: 'c1', kind: ChainEventKind.waxed,
            at: DateTime(2026, 5, 20), clock: '000000000000008@chain'))
        .putChain(const Chain(id: 'c2', bikeId: 'road2', name: 'Spare',
            clock: '000000000000008@chain'));
    for (final p in [a, b, a]) {
      await p.sync.sync(config);
    }
    expect(b.chains, a.chains);
    expect(a.chains.chains['c1']!.name, 'Blue');
    expect(a.chains.events.keys, unorderedEquals(['e1', 'e2']));

    // B's bike id is an alias now: its chain and its rides count on 'road'.
    String? resolve(String? id) => ProfilesDoc.resolve(a.profiles.aliases, id);
    expect(a.chains.chainsOf('road', resolveBike: resolve).map((c) => c.name),
        ['Blue', 'Spare']);
    final stats = computeChainStats(a.chains, [
      ChainRide(bikeId: 'road2', startedAt: DateTime(2026, 5, 10), meters: 40000),
      ChainRide(bikeId: 'road', startedAt: DateTime(2026, 5, 25), meters: 30000),
    ], resolveBike: resolve);
    expect(stats['c1']!.totalMeters, 70000);
    expect(stats['c1']!.sinceWaxMeters, 30000);
  });

  test('wheel sets and their switches reach the other phone; edits on both '
      'phones converge, on the merged bike', () async {
    final a = newPhone(), b = newPhone();
    a.profiles = const BikeProfilesState(profiles: [
      BikeProfile(id: 'fokus', name: 'Fokus', colorArgb: 1, clock: '000000000000005@a'),
    ], activeId: 'fokus');
    b.profiles = const BikeProfilesState(profiles: [
      BikeProfile(id: 'fokus2', name: 'Fokus', colorArgb: 2, clock: '000000000000004@b'),
    ], activeId: 'fokus2');
    a.wheels = WheelLog.empty
        .putSet(const WheelSet(id: 'w1', bikeId: 'fokus', name: 'Winter',
            tyre: BikeTyre.studded, extraWeightKg: 0.8,
            clock: '000000000000006@wheel'))
        .putEvent(WheelEvent(id: 'e1', setId: 'w1', at: DateTime(2026, 11, 20),
            clock: '000000000000006@wheel'));
    await a.sync.sync(config);
    await b.sync.sync(config);
    expect(b.wheels, a.wheels);

    // Meanwhile: A gives the set its wheel size, B adds the summer wheels
    // (on its own id for the bike) and puts them on.
    a.wheels = a.wheels.putSet(a.wheels.sets['w1']!
        .copyWith(circumferenceMeters: 2.15, clock: '000000000000009@wheel'));
    b.wheels = b.wheels
        .putSet(const WheelSet(id: 'w2', bikeId: 'fokus2', name: 'Summer',
            clock: '000000000000008@wheel'))
        .putEvent(WheelEvent(id: 'e2', setId: 'w2', at: DateTime(2026, 12, 1),
            clock: '000000000000008@wheel'));
    for (final p in [a, b, a]) {
      await p.sync.sync(config);
    }
    expect(b.wheels, a.wheels);
    expect(a.wheels.sets['w1']!.circumferenceMeters, 2.15);
    expect(a.wheels.sets['w1']!.tyre, BikeTyre.studded);

    // B's bike id is an alias now: its set and its switch count on 'fokus'.
    String? resolve(String? id) => ProfilesDoc.resolve(a.profiles.aliases, id);
    expect(a.wheels.setsOf('fokus', resolveBike: resolve).map((s) => s.name),
        ['Winter', 'Summer']);
    expect(wheelSetOnBike(a.wheels, 'fokus', resolveBike: resolve)!.name,
        'Summer');
    expect(
        wheelSetAt(a.wheels, 'fokus', DateTime(2026, 11, 25),
                resolveBike: resolve)!
            .name,
        'Winter');
  });

  group('saved routes', () {
    test('a saved route reaches the other phone with its GPX; an unchanged '
        'round moves nothing', () async {
      final a = newPhone(), b = newPhone();
      await a.route('r1', name: 'Lake loop');

      final ra = await a.sync.sync(config);
      expect(ra.routesSent, 1);
      expect(server.filesIn('Cycle/routes/gpx/'), ['Cycle/routes/gpx/r1.gpx.gz']);

      final rb = await b.sync.sync(config);
      expect(rb.routesReceived, 1);
      final got = (await b.routes()).single;
      expect(got.name, 'Lake loop');
      expect(await b.db.savedRouteGpx('r1'), _routeGpx('r1'));
      expect(got.distanceMeters, 1200);

      server.log.clear();
      final again = await b.sync.sync(config);
      expect(again.routesReceived + again.routesSent, 0);
      // Index files are small and read every round; GPX moves only when needed.
      expect(server.log.where((l) => l.startsWith('GET') && l.contains('/routes/gpx/')),
          isEmpty);
      expect(server.log.where((l) => l.startsWith('PUT') || l.startsWith('DELETE')),
          isEmpty);
    });

    test('a rename reaches the other phone; a deletion removes the route '
        'everywhere, its GPX from the server too', () async {
      final a = newPhone(), b = newPhone();
      await a.route('r1');
      await a.sync.sync(config);
      await b.sync.sync(config);

      await b.db.renameRoute('r1', 'Harbour loop');
      await b.sync.sync(config);
      await a.sync.sync(config);
      expect((await a.routes()).single.name, 'Harbour loop');
      expect(await a.db.savedRouteGpx('r1'), _routeGpx('r1')); // GPX kept

      await a.db.deleteRoute('r1');
      await a.sync.sync(config);
      expect(server.filesIn('Cycle/routes/gpx/'), isEmpty);
      await b.sync.sync(config);
      expect(await b.routes(), isEmpty);
      expect((await b.backupNames()).any((n) => n.startsWith('cycle_backup_auto_')),
          isTrue); // a safety backup before the GPX went
      final marker = (await b.db.savedRoute('r1'))!;
      expect(marker.deletedAt, isNotNull);
      expect(marker.gpx, isNull);
    });

    test('importing a route again after another phone deleted it brings it '
        'back everywhere', () async {
      final a = newPhone(), b = newPhone();
      await a.route('r1');
      await a.sync.sync(config);
      await b.sync.sync(config);

      await a.db.deleteRoute('r1');
      await a.sync.sync(config); // GPX gone from the server
      await b.route('r1'); // later, before b has heard of the deletion
      final rb = await b.sync.sync(config);
      expect(rb.routesSent, 1); // b puts the GPX back
      await a.sync.sync(config);

      for (final p in [a, b]) {
        expect(await p.routes(), hasLength(1));
        expect(await p.db.savedRouteGpx('r1'), _routeGpx('r1'));
      }
    });

    test('the same route imported on two phones ends up once', () async {
      final a = newPhone(), b = newPhone();
      await a.route('r1', name: 'From Komoot');
      await b.route('r1', name: 'Shared by a friend');
      for (final p in [a, b, a]) {
        await p.sync.sync(config);
      }
      final names = {for (final p in [a, b]) (await p.routes()).single.name};
      expect(names, hasLength(1));
      expect(server.filesIn('Cycle/routes/gpx/'), hasLength(1));
    });

    test('a route whose GPX is not on the server yet arrives in a later round',
        () async {
      final a = newPhone(), b = newPhone();
      await a.route('r1');
      await a.sync.sync(config);
      server.files.remove('Cycle/routes/gpx/r1.gpx.gz'); // e.g. upload lost

      await b.sync.sync(config);
      expect(await b.routes(), isEmpty); // listed, but nothing to follow yet
      await a.sync.sync(config); // a notices and uploads it again
      await b.sync.sync(config);
      expect(await b.routes(), hasLength(1));
      expect(await b.db.savedRouteGpx('r1'), _routeGpx('r1'));
    });
  });
}
