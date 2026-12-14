import 'dart:convert';

import 'bike_tyre.dart';

/// Separates the fields of a comparison key; sorts below every character a
/// clock can contain, so a missing clock ('') orders before any real one.
const _sep = '\u0001';

/// The extra weights a wheel set takes (kg; lighter wheels are negative).
const double kMinWheelExtraKg = -10, kMaxWheelExtraKg = 20;

/// One set of wheels of a bike (e.g. summer wheels with gravel tyres, winter
/// wheels with spikes). A bike can have several and swap between them; which
/// one is on the bike at a time comes from the [WheelEvent]s of all its sets.
/// While a set is on, its values replace the bike's own for the power
/// estimate and the speed sensor; an empty value is the bike's own.
///
/// Synced as one record: the newest edit ([clock]) wins as a whole, a removal
/// included. Immutable.
class WheelSet {
  const WheelSet({
    required this.id,
    required this.bikeId,
    required this.name,
    this.tyre,
    this.circumferenceMeters,
    this.extraWeightKg = 0,
    this.clock,
    this.removed = false,
  });

  final String id;

  /// The `BikeProfile.id` it belongs to (read through the bikes' merge
  /// aliases, `ProfilesDoc.resolve`).
  final String bikeId;
  final String name;

  /// Its tyres; null = the bike's own (`BikeSettings.tyre`).
  final BikeTyre? tyre;

  /// Its wheel circumference, for a speed sensor; null = the bike's own.
  final double? circumferenceMeters;

  /// How much heavier the bike is with these wheels than its own weight
  /// (`BikeSettings.weightKg`), e.g. spikes; lighter wheels are negative.
  final double extraWeightKg;

  /// Sync edit clock (`SyncClock`); null is the oldest.
  final String? clock;

  /// Deleted — kept as a marker so other phones delete it too. Its switch
  /// entries still mark the time it was on the bike, so its rides keep its
  /// tyres and never move to another set.
  final bool removed;

  /// [clearTyre] / [clearCircumference] go back to the bike's own (`null`
  /// alone means "unchanged").
  WheelSet copyWith({
    String? bikeId,
    String? name,
    BikeTyre? tyre,
    bool clearTyre = false,
    double? circumferenceMeters,
    bool clearCircumference = false,
    double? extraWeightKg,
    String? clock,
    bool? removed,
  }) => WheelSet(
    id: id,
    bikeId: bikeId ?? this.bikeId,
    name: name ?? this.name,
    tyre: clearTyre ? null : (tyre ?? this.tyre),
    circumferenceMeters: clearCircumference
        ? null
        : (circumferenceMeters ?? this.circumferenceMeters),
    extraWeightKg: extraWeightKg ?? this.extraWeightKg,
    clock: clock ?? this.clock,
    removed: removed ?? this.removed,
  );

  /// Total order for "newest wins": clock, then a removal (it beats a live
  /// copy with the same clock), then content (deterministic ties).
  String get orderKey =>
      '${clock ?? ''}$_sep${removed ? 1 : 0}$_sep'
      '$bikeId$_sep$name$_sep${tyre?.id ?? ''}$_sep'
      '${circumferenceMeters ?? ''}$_sep$extraWeightKg';

  Map<String, dynamic> toJson() => {
    'id': id,
    'bike': bikeId,
    'name': name,
    if (tyre != null) 'tyre': tyre!.id,
    if (circumferenceMeters != null) 'circumference_m': circumferenceMeters,
    if (extraWeightKg != 0) 'extra_kg': extraWeightKg,
    if (clock != null) 'clock': clock,
    if (removed) 'removed': true,
  };

  /// Null for an entry that isn't usable (a newer app's format, garbage). An
  /// unknown tyre (a newer app's) is the bike's own.
  static WheelSet? fromJson(Map<String, dynamic> j) {
    final id = j['id'], bike = j['bike'], name = j['name'];
    if (id is! String || bike is! String || name is! String) return null;
    final circ = j['circumference_m'], extra = j['extra_kg'];
    final clock = j['clock'];
    return WheelSet(
      id: id,
      bikeId: bike,
      name: name,
      tyre: BikeTyre.fromId(j['tyre']),
      circumferenceMeters: circ is num && circ > 0.5 && circ < 4
          ? circ.toDouble()
          : null,
      extraWeightKg:
          extra is num && extra >= kMinWheelExtraKg && extra <= kMaxWheelExtraKg
          ? extra.toDouble()
          : 0,
      clock: clock is String ? clock : null,
      removed: j['removed'] == true,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is WheelSet && other.id == id && other.orderKey == orderKey;

  @override
  int get hashCode => Object.hash(id, orderKey);

  @override
  String toString() => 'WheelSet(${toJson()})';
}

/// A wheel set put on its bike at [at]: from then on the bike rides on it
/// until another of its sets is put on. The rider can change [at] (logged
/// later than it happened) or delete the entry (a wrong switch); like a
/// [WheelSet] it syncs as one record, newest [clock] wins.
class WheelEvent {
  const WheelEvent({
    required this.id,
    required this.setId,
    required this.at,
    this.clock,
    this.removed = false,
  });

  final String id;
  final String setId;
  final DateTime at;
  final String? clock;
  final bool removed;

  WheelEvent copyWith({DateTime? at, String? clock, bool? removed}) =>
      WheelEvent(
        id: id,
        setId: setId,
        at: at ?? this.at,
        clock: clock ?? this.clock,
        removed: removed ?? this.removed,
      );

  String get orderKey =>
      '${clock ?? ''}$_sep${removed ? 1 : 0}$_sep'
      '$setId$_sep${at.millisecondsSinceEpoch}';

  Map<String, dynamic> toJson() => {
    'id': id,
    'set': setId,
    'at': at.millisecondsSinceEpoch,
    if (clock != null) 'clock': clock,
    if (removed) 'removed': true,
  };

  static WheelEvent? fromJson(Map<String, dynamic> j) {
    final id = j['id'], set = j['set'], at = j['at'], clock = j['clock'];
    if (id is! String || set is! String || at is! int) return null;
    return WheelEvent(
      id: id,
      setId: set,
      at: DateTime.fromMillisecondsSinceEpoch(at),
      clock: clock is String ? clock : null,
      removed: j['removed'] == true,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is WheelEvent && other.id == id && other.orderKey == orderKey;

  @override
  int get hashCode => Object.hash(id, orderKey);

  @override
  String toString() => 'WheelEvent(${toJson()})';
}

/// Every wheel set of every bike and when each was put on, as known on this
/// phone. Synced inside the bike profiles file (`ProfilesDoc`), merged per
/// record — like the chains (`ChainLog`).
class WheelLog {
  const WheelLog({this.sets = const {}, this.events = const {}});

  static const empty = WheelLog();

  final Map<String, WheelSet> sets;
  final Map<String, WheelEvent> events;

  bool get isEmpty => sets.isEmpty && events.isEmpty;

  WheelLog putSet(WheelSet s) =>
      WheelLog(sets: {...sets, s.id: s}, events: events);

  WheelLog putEvent(WheelEvent e) =>
      WheelLog(sets: sets, events: {...events, e.id: e});

  /// The newest version of each set and entry wins. Commutative,
  /// associative and idempotent, so phones converge in any order.
  static WheelLog merge(WheelLog a, WheelLog b) {
    Map<String, T> newest<T>(
      Map<String, T> x,
      Map<String, T> y,
      String Function(T) key,
    ) {
      final out = <String, T>{...x};
      y.forEach((id, v) {
        final current = out[id];
        if (current == null || key(v).compareTo(key(current)) > 0) out[id] = v;
      });
      return out;
    }

    return WheelLog(
      sets: newest(a.sets, b.sets, (WheelSet s) => s.orderKey),
      events: newest(a.events, b.events, (WheelEvent e) => e.orderKey),
    );
  }

  /// The sets of [bikeId] not deleted, oldest first ([resolveBike] follows
  /// the bikes' merge aliases, `ProfilesDoc.resolve`).
  List<WheelSet> setsOf(
    String bikeId, {
    String? Function(String? bikeId)? resolveBike,
  }) => [
    for (final s in sets.values)
      if (!s.removed && (resolveBike?.call(s.bikeId) ?? s.bikeId) == bikeId) s,
  ]..sort((x, y) => x.id.compareTo(y.id));

  /// The entries not deleted, oldest first.
  List<WheelEvent> get liveEvents =>
      events.values.where((e) => !e.removed).toList()
        ..sort((x, y) => x.at.compareTo(y.at));

  /// Equal content ⇔ equal signature.
  String get signature => jsonEncode([
    for (final id in sets.keys.toList()..sort()) sets[id]!.orderKey,
    for (final id in events.keys.toList()..sort())
      '$id=${events[id]!.orderKey}',
  ]);

  Map<String, dynamic> toJson() => {
    'sets': [for (final s in sets.values) s.toJson()],
    'events': [for (final e in events.values) e.toJson()],
  };

  /// Unusable entries are skipped; anything but a map is an empty log.
  factory WheelLog.fromJson(Object? json) {
    if (json is! Map) return empty;
    final sets = <String, WheelSet>{};
    for (final raw in (json['sets'] is List ? json['sets'] as List : [])) {
      if (raw is! Map) continue;
      final s = WheelSet.fromJson(raw.cast<String, dynamic>());
      if (s != null) sets[s.id] = s;
    }
    final events = <String, WheelEvent>{};
    for (final raw in (json['events'] is List ? json['events'] as List : [])) {
      if (raw is! Map) continue;
      final e = WheelEvent.fromJson(raw.cast<String, dynamic>());
      if (e != null) events[e.id] = e;
    }
    return WheelLog(sets: sets, events: events);
  }

  @override
  bool operator ==(Object other) =>
      other is WheelLog && other.signature == signature;

  @override
  int get hashCode => signature.hashCode;
}
