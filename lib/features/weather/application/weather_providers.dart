import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/models/geo_sample.dart';
import '../../../core/weather/open_meteo.dart';
import '../../dashboard/application/app_foreground_providers.dart';
import '../../map/application/map_providers.dart';

/// Where the weather comes from. Overridable in tests.
final weatherClientProvider = Provider<OpenMeteoClient>(
  (ref) => OpenMeteoClient(),
);

/// The clock the weather uses (when to refresh, how old a value is).
/// Overridable in tests.
final weatherClockProvider = Provider<DateTime Function()>(
  (ref) => DateTime.now,
);

enum WeatherStatus {
  /// No GPS position yet.
  waiting,

  /// Asking for the first value.
  loading,

  /// [WeatherState.current] is the latest value.
  ready,

  /// The last request failed; a value shown is from before.
  offline,
}

class WeatherState {
  const WeatherState(this.status, [this.current]);

  final WeatherStatus status;

  /// The latest value, if not older than [WeatherController.maxAge].
  final CurrentWeather? current;
}

/// The current temperature and wind where the rider is, for the TEMP and
/// WIND tiles.
///
/// Alive only while something watches it — a TEMP or WIND tile on the home
/// screen —
/// and it only asks Open-Meteo while Radl is in the foreground: at once, then
/// every [refreshEvery], or after [refreshAfterMove] once the rider is in
/// another grid cell (a [WeatherPoint]: position snapped to ~2 km, height to
/// 10 m — all that leaves the phone).
final currentWeatherProvider =
    NotifierProvider.autoDispose<WeatherController, WeatherState>(
      WeatherController.new,
    );

class WeatherController extends Notifier<WeatherState> {
  /// Open-Meteo's current values come in 15-minute steps.
  static const refreshEvery = Duration(minutes: 15);

  /// In another grid cell, the value is asked for again after this.
  static const refreshAfterMove = Duration(minutes: 5);

  /// A failed request is tried again after this.
  static const retryAfter = Duration(minutes: 2);

  /// An older value isn't shown.
  static const maxAge = Duration(hours: 2);

  Timer? _timer;
  bool _disposed = false;
  GeoSample? _fix;
  WeatherPoint? _askedFor;
  DateTime? _askedAt;
  DateTime? _failedAt;
  Future<void>? _fetching;

  DateTime _now() => ref.read(weatherClockProvider)();

  /// The state, also across a rebuild (Riverpod reuses this notifier).
  WeatherState _last = const WeatherState(WeatherStatus.waiting);

  @override
  set state(WeatherState value) {
    _last = value;
    super.state = value;
  }

  @override
  WeatherState build() {
    final foreground = ref.watch(appForegroundProvider);
    _disposed = false;
    ref.onDispose(() {
      _disposed = true;
      _timer?.cancel();
      _timer = null;
    });
    ref.listen<AsyncValue<GeoSample>>(currentPositionProvider, (_, next) {
      final fix = next.value;
      if (fix == null) return;
      _fix = fix;
      // Not from inside build (fireImmediately): state can't change there.
      scheduleMicrotask(_check);
    }, fireImmediately: true);
    // Back in front: refresh if due.
    if (foreground) scheduleMicrotask(_check);
    final current = _fresh(_last.current);
    return _last = WeatherState(
      current == null && _last.status == WeatherStatus.ready
          ? WeatherStatus.loading
          : _last.status,
      current,
    );
  }

  bool get _active => !_disposed && ref.read(appForegroundProvider);

  CurrentWeather? _fresh(CurrentWeather? c) =>
      c != null && _now().difference(c.time) <= maxAge ? c : null;

  void _check() {
    if (!_active || _fetching != null) return;
    final fix = _fix;
    if (fix == null) return;
    final point = WeatherPoint.near(
      fix.latitude,
      fix.longitude,
      elevationMeters: fix.altitudeMeters,
    );
    // Not due yet: the timer is set for when it is (so a check that comes
    // early — the clock changed — doesn't end the refreshing).
    final now = _now();
    final failedAt = _failedAt;
    if (failedAt != null) {
      final wait = retryAfter - now.difference(failedAt);
      if (wait > Duration.zero) return _schedule(wait);
    }
    final askedAt = _askedAt;
    if (askedAt != null) {
      final moved = !point.sameCell(_askedFor!);
      final wait =
          (moved ? refreshAfterMove : refreshEvery) - now.difference(askedAt);
      if (wait > Duration.zero) return _schedule(wait);
    }
    unawaited(_fetch(point));
  }

  Future<void> _fetch(WeatherPoint point) =>
      _fetching ??= _doFetch(point).whenComplete(() => _fetching = null);

  Future<void> _doFetch(WeatherPoint point) async {
    if (state.current == null) {
      state = const WeatherState(WeatherStatus.loading);
    }
    try {
      final weather = await ref.read(weatherClientProvider).current(point);
      if (_disposed) return;
      _askedFor = point;
      _askedAt = _now();
      _failedAt = null;
      state = WeatherState(WeatherStatus.ready, _fresh(weather));
      _schedule(refreshEvery);
    } on WeatherUnavailable {
      if (_disposed) return;
      _failedAt = _now();
      state = WeatherState(WeatherStatus.offline, _fresh(state.current));
      _schedule(retryAfter);
    }
  }

  void _schedule(Duration after) {
    _timer?.cancel();
    _timer = Timer(after, _check);
  }
}
