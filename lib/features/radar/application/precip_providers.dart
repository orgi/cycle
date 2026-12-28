import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/weather/open_meteo.dart';
import '../../../core/weather/precip_grid.dart';
import '../../../core/weather/precip_type.dart';
import '../../dashboard/application/app_foreground_providers.dart';
import '../../settings/application/settings_providers.dart';
import '../../weather/application/weather_providers.dart';

/// A grid point's snow share and when it was fetched.
class PrecipCell {
  const PrecipCell(this.share, this.fetchedAt);

  final double share;
  final DateTime fetchedAt;
}

class PrecipState {
  const PrecipState(this.cells, this.version, {this.failing = false});

  static const empty = PrecipState({}, 0);

  /// By [PrecipPoint.key].
  final Map<int, PrecipCell> cells;

  /// Changes with every fetch: the radar draws its picture again.
  final int version;

  /// The last request failed (no connection, Open-Meteo failing).
  final bool failing;

  /// The values on [step]'s grid, for a radar picture.
  PrecipField fieldFor(int step) {
    if (cells.isEmpty) return PrecipField.empty(step);
    final shares = <int, double>{};
    cells.forEach((key, cell) {
      final p = PrecipPoint.ofKey(key);
      if (p.latIndex % step == 0 && p.lonIndex % step == 0) {
        shares[key] = cell.share;
      }
    });
    return PrecipField(step, shares);
  }
}

/// Where it snows on the rain radar: rain, sleet or snow at the weather
/// grid's points ([PrecipPoint], ~5 km) where the radar shows precipitation.
///
/// Only while the radar and its snow are switched on and Radl is in the
/// foreground; the radar overlay says which points it needs after drawing a
/// picture ([want]), and only those not fetched in the last [refreshEvery]
/// are asked for — nearest the middle of the map first, at most
/// [maxPerRequest] at a time and [hourlyBudget] an hour (Open-Meteo's free
/// API allows 5000 calls an hour per IP, and doesn't say whether a request
/// for several points counts once or per point).
final precipControllerProvider =
    NotifierProvider<PrecipController, PrecipState>(PrecipController.new);

class PrecipController extends Notifier<PrecipState> {
  /// Open-Meteo's current values come in 15-minute steps.
  static const refreshEvery = Duration(minutes: 15);

  /// An older value isn't used.
  static const maxAge = Duration(hours: 1);

  /// After a failed request, nothing is asked for this long.
  static const retryAfter = Duration(minutes: 2);

  static const maxPerRequest = 36;
  static const hourlyBudget = 1000;

  Set<int> _wanted = const {};
  double _centreLat = 0, _centreLon = 0;
  DateTime? _failedAt;
  final List<(DateTime, int)> _sent = [];
  Future<void>? _fetching;
  Timer? _timer;
  bool _disposed = false;

  DateTime _now() => ref.read(weatherClockProvider)();

  PrecipState _last = PrecipState.empty;

  @override
  set state(PrecipState value) {
    _last = value;
    super.state = value;
  }

  @override
  PrecipState build() {
    final enabled = ref.watch(
      settingsProvider.select((s) => s.radarOverlay && s.radarSnow),
    );
    ref.watch(appForegroundProvider);
    _disposed = false;
    ref.onDispose(() {
      _disposed = true;
      _timer?.cancel();
      _timer = null;
    });
    if (!enabled) {
      // Switched off: forget it all, it's old by the time it's back on.
      _wanted = const {};
      return _last = PrecipState.empty;
    }
    return _last;
  }

  bool get _active {
    if (_disposed) return false;
    final s = ref.read(settingsProvider);
    return s.radarOverlay && s.radarSnow && ref.read(appForegroundProvider);
  }

  /// The radar picture needs the snow share at [keys] ([PrecipPoint.key]);
  /// [latitude]/[longitude] is the middle of the map.
  void want(
    Iterable<int> keys, {
    required double latitude,
    required double longitude,
  }) {
    _wanted = keys.toSet();
    _centreLat = latitude;
    _centreLon = longitude;
    _check();
  }

  void _check() {
    if (!_active || _fetching != null || _wanted.isEmpty) return;
    final now = _now();
    final failedAt = _failedAt;
    if (failedAt != null) {
      final wait = retryAfter - now.difference(failedAt);
      if (wait > Duration.zero) return _schedule(wait);
    }
    final cells = state.cells;
    final due = [
      for (final key in _wanted)
        if (cells[key] case final cell
            when cell == null || now.difference(cell.fetchedAt) >= refreshEvery)
          PrecipPoint.ofKey(key),
    ];
    if (due.isEmpty) return;
    due.sort(
      (a, b) => precipDistance2(
        a,
        _centreLat,
        _centreLon,
      ).compareTo(precipDistance2(b, _centreLat, _centreLon)),
    );
    _sent.removeWhere((e) => now.difference(e.$1) >= const Duration(hours: 1));
    final left = hourlyBudget - _sent.fold<int>(0, (sum, e) => sum + e.$2);
    if (left <= 0) {
      return _schedule(
        const Duration(hours: 1) - now.difference(_sent.first.$1),
      );
    }
    final batch = due.take(math.min(maxPerRequest, left)).toList();
    _fetching = _fetch(batch).whenComplete(() {
      _fetching = null;
      // More points due (a big area, or the map moved meanwhile).
      scheduleMicrotask(_check);
    });
  }

  Future<void> _fetch(List<PrecipPoint> points) async {
    _sent.add((_now(), points.length));
    try {
      final samples = await ref
          .read(weatherClientProvider)
          .precipSamples(points);
      if (!_active) return;
      final now = _now();
      _failedAt = null;
      final cells = {
        for (final e in state.cells.entries)
          if (now.difference(e.value.fetchedAt) < maxAge) e.key: e.value,
      };
      for (var i = 0; i < points.length; i++) {
        cells[points[i].key] = PrecipCell(
          snowShareOf(classifyPrecip(samples[i])),
          now,
        );
      }
      state = PrecipState(cells, state.version + 1);
    } on WeatherUnavailable {
      if (!_active) return;
      _failedAt = _now();
      state = PrecipState(state.cells, state.version, failing: true);
      _schedule(retryAfter);
    }
  }

  void _schedule(Duration after) {
    _timer?.cancel();
    _timer = Timer(after, _check);
  }
}
