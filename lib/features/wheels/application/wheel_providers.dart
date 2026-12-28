import 'dart:math';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/db/database.dart';
import '../../../core/metrics/wheel_sets.dart';
import '../../../core/models/bike_settings.dart';
import '../../../core/models/bike_setup.dart';
import '../../../core/models/bike_tyre.dart';
import '../../../core/models/wheel_log.dart';
import '../../../core/services/bike_profiles/wheel_log_store.dart';
import '../../../core/sync/profile_sync.dart';
import '../../../core/sync/sync_clock.dart';
import '../../settings/application/bike_profile_providers.dart';
import '../../tracks/application/track_providers.dart';

/// Persists the wheel sets and their switches. Overridable in tests.
final wheelLogStoreProvider = Provider<WheelLogStore>(
  (ref) => SharedPrefsWheelLogStore(),
);

/// Every bike's wheel sets and when each was put on. Loaded asynchronously
/// (empty until then); synced with the bike profiles.
final wheelLogProvider = NotifierProvider<WheelLogController, WheelLog>(
  WheelLogController.new,
);

class WheelLogController extends Notifier<WheelLog> {
  late final Future<WheelLog> _loaded;
  int _lastClockMs = 0;

  @override
  WheelLog build() {
    _loaded = ref.read(wheelLogStoreProvider).load().then((stored) {
      // Keep anything changed in the meantime (merged over the stored log).
      state = WheelLog.merge(stored, state);
      return state;
    }, onError: (Object _) => state);
    return WheelLog.empty;
  }

  /// The log once loaded from storage (sync must not read the empty
  /// placeholder and overwrite the stored one).
  Future<WheelLog> ensureLoaded() async {
    await _loaded;
    return state;
  }

  /// Edit clock, strictly increasing on this phone so two quick edits never
  /// tie (like the chains').
  String _stamp() {
    final ms = max(DateTime.now().millisecondsSinceEpoch, _lastClockMs + 1);
    _lastClockMs = ms;
    return SyncClock.format(DateTime.fromMillisecondsSinceEpoch(ms), 'wheel');
  }

  Future<void> _update(WheelLog Function(WheelLog log) edit) async {
    await _loaded;
    state = edit(state);
    await ref.read(wheelLogStoreProvider).save(state);
  }

  /// A new wheel set of [bikeId]; with [putOnAt] it's put on the bike then.
  Future<WheelSet> addSet({
    required String bikeId,
    required String name,
    BikeTyre? tyre,
    double? circumferenceMeters,
    double extraWeightKg = 0,
    DateTime? putOnAt,
  }) async {
    final set = WheelSet(
      id: newId('wheels'),
      bikeId: bikeId,
      name: name.trim(),
      tyre: tyre,
      circumferenceMeters: circumferenceMeters,
      extraWeightKg: extraWeightKg,
      clock: _stamp(),
    );
    await _update((log) => log.putSet(set));
    if (putOnAt != null) await putOn(set.id, putOnAt);
    return set;
  }

  /// Saves an edited set (name, tyres, wheel size, extra weight).
  Future<void> updateSet(WheelSet set) =>
      _update((log) => log.putSet(set.copyWith(clock: _stamp())));

  Future<void> removeSet(String id) => _update((log) {
    final s = log.sets[id];
    return s == null
        ? log
        : log.putSet(s.copyWith(removed: true, clock: _stamp()));
  });

  /// Logs that wheel set [setId] was put on its bike at [at].
  Future<WheelEvent> putOn(String setId, DateTime at) async {
    final e = WheelEvent(
      id: newId('wev'),
      setId: setId,
      at: at,
      clock: _stamp(),
    );
    await _update((log) => log.putEvent(e));
    return e;
  }

  /// Changes when a switch happened.
  Future<void> editEvent(String id, DateTime at) => _update((log) {
    final e = log.events[id];
    return e == null ? log : log.putEvent(e.copyWith(at: at, clock: _stamp()));
  });

  /// Deletes a switch, or with [removed] false brings it back (undo).
  Future<void> removeEvent(String id, {bool removed = true}) => _update((log) {
    final e = log.events[id];
    return e == null
        ? log
        : log.putEvent(e.copyWith(removed: removed, clock: _stamp()));
  });

  /// Takes the log merged by sync. Merged over the current one rather than
  /// replacing it, so an edit made while the round ran isn't lost.
  Future<void> replaceFromSync(WheelLog next) =>
      _update((log) => WheelLog.merge(log, next));

  /// A fresh id, unique across phones (time + random).
  static String newId(String prefix) {
    final r = Random();
    final tail = List.generate(
      4,
      (_) => r.nextInt(36).toRadixString(36),
    ).join();
    return '$prefix-${DateTime.now().microsecondsSinceEpoch}-$tail';
  }
}

/// The rides as the wheels see them: finished, not in the trash.
List<WheelRide> wheelRidesOf(Iterable<Track> tracks) => [
  for (final t in tracks)
    if (t.endedAt != null && t.deletedAt == null)
      WheelRide(
        bikeId: t.bikeProfileId,
        endedAt: t.endedAt!,
        meters: t.distanceMeters,
      ),
];

/// Every wheel set's distance (not deleted ones), from the rides list.
final wheelStatsProvider = Provider<Map<String, WheelStats>>((ref) {
  final log = ref.watch(wheelLogProvider);
  final aliases = ref.watch(bikeProfilesProvider.select((b) => b.aliases));
  final tracks = ref.watch(tracksProvider).value ?? const <Track>[];
  return computeWheelStats(
    log,
    wheelRidesOf(tracks),
    resolveBike: (id) => ProfilesDoc.resolve(aliases, id),
  );
});

/// The bike a ride was ridden on (`bikeProfileId`, null = the active bike)
/// as it was when the ride ended ([at]; null = now): its settings with the
/// wheel set on it then.
typedef BikeSetupLookup =
    BikeSetup Function(String? bikeProfileId, {DateTime? at});

final bikeSetupLookupProvider = Provider<BikeSetupLookup>((ref) {
  final settingsOf = ref.watch(bikeSettingsLookupProvider);
  final bikes = ref.watch(bikeProfilesProvider);
  final log = ref.watch(wheelLogProvider);
  return (id, {at}) {
    final BikeSettings settings = settingsOf(id);
    return BikeSetup(
      settings,
      wheels: wheelSetAt(
        log,
        id ?? bikes.activeId,
        at,
        resolveBike: (b) => ProfilesDoc.resolve(bikes.aliases, b),
      ),
    );
  };
});

/// The active bike with the wheel set on it now: the tyres, weight and wheel
/// size the live power estimate and the speed sensor use.
final activeBikeSetupProvider = Provider<BikeSetup>((ref) {
  final settings = ref.watch(activeBikeSettingsProvider);
  final bikes = ref.watch(bikeProfilesProvider);
  final log = ref.watch(wheelLogProvider);
  return BikeSetup(
    settings,
    wheels: wheelSetAt(
      log,
      bikes.activeId,
      null,
      resolveBike: (b) => ProfilesDoc.resolve(bikes.aliases, b),
    ),
  );
});
