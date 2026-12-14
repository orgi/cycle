import '../models/wheel_log.dart';

/// What a ride contributes to its bike's wheels: on which bike (null = none
/// assigned), when it ended and how far it went.
class WheelRide {
  const WheelRide({
    required this.bikeId,
    required this.endedAt,
    required this.meters,
  });

  final String? bikeId;
  final DateTime endedAt;
  final double meters;
}

/// How far a wheel set has been ridden ([computeWheelStats]).
class WheelStats {
  const WheelStats({required this.meters, this.onBikeSince});

  /// Every ride on its bike while it was on.
  final double meters;

  /// When it was put on its bike, if it's the set on the bike now.
  final DateTime? onBikeSince;

  bool get onBike => onBikeSince != null;
}

/// Per bike (resolved): the times its sets were put on, in time order.
Map<String, List<WheelEvent>> _timelines(
  WheelLog log,
  String? Function(String? id) bikeOf,
) {
  final out = <String, List<WheelEvent>>{};
  for (final e in log.liveEvents) {
    final set = log.sets[e.setId];
    if (set == null) continue;
    (out[bikeOf(set.bikeId) ?? set.bikeId] ??= []).add(e);
  }
  return out;
}

/// The entry of [sorted] (by time) with the latest time not after [t]; the
/// last one for no [t].
WheelEvent? _lastAtOrBefore(List<WheelEvent> sorted, DateTime? t) {
  if (t == null) return sorted.isEmpty ? null : sorted.last;
  var lo = 0, hi = sorted.length; // first index with at > t
  while (lo < hi) {
    final mid = (lo + hi) >> 1;
    if (sorted[mid].at.isAfter(t)) {
      hi = mid;
    } else {
      lo = mid + 1;
    }
  }
  return lo == 0 ? null : sorted[lo - 1];
}

/// The wheel set [bikeId] rode on at [at] (null = now: the one put on
/// last): the set of that bike put on last at or before it — a deleted one
/// too, it still holds the bike for the time it was on. Null before the
/// bike's first switch (or with no bike): then the bike's own settings
/// apply. A ride uses the set on its bike when it **ended**, so a switch
/// logged a minute into a ride (it started by itself) still counts for it.
WheelSet? wheelSetAt(
  WheelLog log,
  String? bikeId,
  DateTime? at, {
  String? Function(String? bikeId)? resolveBike,
}) {
  String? bikeOf(String? id) => resolveBike == null ? id : resolveBike(id);
  final bike = bikeOf(bikeId);
  if (bike == null || log.events.isEmpty) return null;
  final timeline = _timelines(log, bikeOf)[bike];
  final e = timeline == null ? null : _lastAtOrBefore(timeline, at);
  return e == null ? null : log.sets[e.setId];
}

/// The set on [bikeId] now, for showing it: like [wheelSetAt] now, but none
/// if that set was deleted.
WheelSet? wheelSetOnBike(
  WheelLog log,
  String bikeId, {
  String? Function(String? bikeId)? resolveBike,
}) {
  final s = wheelSetAt(log, bikeId, null, resolveBike: resolveBike);
  return s == null || s.removed ? null : s;
}

/// Every wheel set's distance (not deleted ones), from the rides ridden on
/// it ([wheelSetAt] at each ride's end). Derived, so a ride recalculated,
/// moved to another bike, deleted or synced in counts right away.
Map<String, WheelStats> computeWheelStats(
  WheelLog log,
  Iterable<WheelRide> rides, {
  String? Function(String? bikeId)? resolveBike,
}) {
  String? bikeOf(String? id) => resolveBike == null ? id : resolveBike(id);
  final timelines = _timelines(log, bikeOf);
  final ridden = <String, double>{};
  for (final r in rides) {
    final bike = bikeOf(r.bikeId);
    final timeline = bike == null ? null : timelines[bike];
    final e = timeline == null ? null : _lastAtOrBefore(timeline, r.endedAt);
    if (e != null) ridden[e.setId] = (ridden[e.setId] ?? 0) + r.meters;
  }
  final onBike = <String, DateTime>{
    for (final timeline in timelines.values)
      timeline.last.setId: timeline.last.at,
  };
  return {
    for (final s in log.sets.values)
      if (!s.removed)
        s.id: WheelStats(meters: ridden[s.id] ?? 0, onBikeSince: onBike[s.id]),
  };
}
