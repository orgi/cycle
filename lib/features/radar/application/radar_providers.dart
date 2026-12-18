import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/radar/dwd_radar_source.dart';
import '../../../core/radar/radar_frame.dart';
import '../../../core/radar/radar_raster.dart';
import '../../../core/radar/radar_source.dart';
import '../../dashboard/application/app_foreground_providers.dart';
import '../../settings/application/settings_providers.dart';

/// Where radar frames come from: DWD's composite first. Overridable in
/// tests (and the emulator GUI test, which has no business downloading real
/// radar).
final radarSourceProvider = Provider<RadarSource>((ref) => DwdRadarSource());

/// Where the radar comes from beyond DWD's reach (and while DWD's has
/// nothing): OPERA's European composite. Overridable in tests.
final radarFallbackSourceProvider = Provider<RadarSource>(
  (ref) => OperaRadarSource(),
);

/// The clock the radar uses (frame times, ages). Overridable in tests.
final radarClockProvider = Provider<DateTime Function()>((ref) => DateTime.now);

/// Draws a radar picture off the UI thread. Overridable in tests, where a
/// plain synchronous call is easier to drive than an isolate.
final radarRasterizerProvider =
    Provider<Future<RadarRaster> Function(RadarRasterJob)>(
      (ref) =>
          (job) => Isolate.run(() => rasterizeRadar(job)),
    );

enum RadarStatus {
  /// The radar overlay is switched off.
  off,

  /// Looking for the first picture.
  loading,

  /// A picture is shown (see [RadarState.shown] for its time).
  ready,

  /// The server answered, but has no recent picture.
  unavailable,

  /// The server couldn't be reached; an older picture may still show.
  offline,
}

class RadarState {
  const RadarState(
    this.status, [
    this.frame,
    this.fallback,
    this.primaryDrawn = true,
    this.forecast,
    this.forecastMinutes,
  ]);

  /// Of the picture as a whole: DWD's, or OPERA's while DWD has none.
  final RadarStatus status;

  /// DWD's newest picture, with the tiles loaded so far. Null while there's
  /// none, or the last one got older than its [RadarProvider.maxAge].
  final RadarFrame? frame;

  /// OPERA's, only while the map shows somewhere DWD's doesn't reach (or
  /// DWD has no picture).
  final RadarFrame? fallback;

  /// The last picture drawn had some of DWD's in it (false: the map shows
  /// only places beyond DWD's coverage, drawn from OPERA's).
  final bool primaryDrawn;

  /// DWD's forecast the map shows instead of the pictures (only DWD's, and
  /// only where it reaches: OPERA has none), with the tiles loaded so far.
  /// Null unless the forecast bar shows a time ahead and DWD has a picture.
  final RadarFrame? forecast;

  /// The forecast bar: null while it's closed, else how many minutes ahead
  /// of DWD's picture it shows (0: the picture itself).
  final int? forecastMinutes;

  /// The frames to draw, DWD's first.
  List<RadarFrame> get frames => [?frame, ?fallback];

  /// The frames whose pictures the map shows, DWD's first: the credit's.
  List<RadarFrame> get drawn => forecast != null
      ? [forecast!]
      : [
          if (frame != null && (primaryDrawn || fallback == null)) frame!,
          ?fallback,
        ];

  /// The picture whose time the map shows.
  RadarFrame? get shown => drawn.firstOrNull;
}

/// The rain radar shown over the home map.
///
/// While the overlay is switched on (`AppSettings.radarOverlay`) and the app
/// is in the foreground, it fetches DWD's newest picture, and the next one
/// when that should be out (every 5 minutes, 3-10 minutes after its time).
/// Only the tiles of the area the map shows ([request]) are downloaded.
/// OPERA's European picture (every 15 minutes) is fetched only while the
/// map shows somewhere beyond DWD's coverage ([coverage], from the drawn
/// picture) or DWD has none. With the forecast bar open ([openForecast]),
/// DWD's forecast for a time up to 2 hours ahead ([showForecast]) is drawn
/// instead, made from the picture shown. Nothing runs in the background or
/// while it's off.
final radarControllerProvider = NotifierProvider<RadarController, RadarState>(
  RadarController.new,
);

class RadarController extends Notifier<RadarState> {
  /// A failed or empty check is retried after this.
  static const retryAfter = Duration(minutes: 2);

  /// A tile that failed isn't asked for again before this (the map asks on
  /// every move, up to once a frame).
  static const tileRetryAfter = Duration(seconds: 30);

  late final _Feed _primary = _Feed(
    this,
    () => ref.read(radarSourceProvider),
    () => _active,
  );
  late final _Feed _fallback = _Feed(
    this,
    () => ref.read(radarFallbackSourceProvider),
    () => _active && _fallbackNeeded,
  );
  RadarArea? _area;

  /// The forecast bar: null while closed, else the minutes ahead it shows.
  int? _forecastMinutes;

  /// DWD's forecast frames made from its picture of [_forecastsOf], by
  /// minutes ahead, with the tiles loaded so far.
  final Map<int, RadarFrame> _forecasts = {};
  DateTime? _forecastsOf;
  final Map<int, Future<void>> _forecastLoading = {};
  final Map<(int, RadarTileKey), DateTime> _forecastFailedAt = {};

  /// The drawn picture reached beyond DWD's coverage; it had some of DWD's.
  bool _beyondPrimary = false;
  bool _primaryDrawn = true;
  bool _disposed = false;

  DateTime _now() => ref.read(radarClockProvider)();

  @override
  RadarState build() {
    final enabled = ref.watch(settingsProvider.select((s) => s.radarOverlay));
    final foreground = ref.watch(appForegroundProvider);
    _disposed = false;
    ref.onDispose(() {
      _disposed = true;
      _primary.stop();
      _fallback.stop();
    });
    if (!enabled) {
      _primary.clear();
      _fallback.clear();
      _beyondPrimary = false;
      _primaryDrawn = true;
      _closeForecast();
      return const RadarState(RadarStatus.off);
    }
    // Back from the background (or the switch flipped): check at once; the
    // picture shown before stays until a newer one is in.
    scheduleMicrotask(() {
      if (_disposed || !foreground) return;
      unawaited(_primary.refresh());
      if (_fallbackNeeded) unawaited(_fallback.refresh());
    });
    return _compose();
  }

  bool get _active =>
      !_disposed &&
      ref.read(settingsProvider).radarOverlay &&
      ref.read(appForegroundProvider);

  /// OPERA is needed beyond DWD's coverage, and wherever DWD has failed.
  bool get _fallbackNeeded =>
      _beyondPrimary ||
      (_primary.frame == null &&
          (_primary.status == RadarStatus.offline ||
              _primary.status == RadarStatus.unavailable));

  RadarState _compose() {
    final now = _now();
    RadarFrame? fresh(RadarFrame? f) =>
        f != null && now.difference(f.time) <= f.provider.maxAge ? f : null;
    final primary = fresh(_primary.frame);
    final fallback = _fallbackNeeded ? fresh(_fallback.frame) : null;
    final status = primary != null || fallback == null
        ? _primary.status
        : _fallback.status;
    final minutes = _forecastMinutes;
    final forecast = minutes != null && minutes > 0 && primary != null
        ? _forecastFrame(primary, minutes)
        : null;
    return RadarState(
      status,
      primary,
      fallback,
      _primaryDrawn,
      forecast,
      minutes,
    );
  }

  void _publish() {
    if (_disposed || !ref.read(settingsProvider).radarOverlay) return;
    state = _compose();
    // DWD failing, or the map going beyond it, makes OPERA needed: start it
    // if it isn't running.
    if (_fallbackNeeded && _active && _fallback.idle) {
      unawaited(_fallback.refresh());
    }
    // A forecast shown, perhaps made again from a newer picture: its tiles.
    final minutes = _forecastMinutes;
    if (state.forecast != null && minutes != null) _loadForecast(minutes);
  }

  /// Looks for pictures newer than the ones shown and loads them with the
  /// tiles of the last requested area.
  Future<void> refresh() async {
    await _primary.refresh();
    if (_fallbackNeeded) await _fallback.refresh();
  }

  /// The overlay shows [area]: load the current pictures' tiles for it.
  void request(RadarArea area) {
    _area = area;
    if (!_active) return;
    _primary.requestTiles(area);
    if (_fallbackNeeded) _fallback.requestTiles(area);
    final minutes = _forecastMinutes;
    if (minutes != null && minutes > 0) _loadForecast(minutes);
  }

  /// The forecast's steps (minutes ahead of DWD's picture) and how far it
  /// goes: every 5 minutes up to 2 hours.
  static final int forecastStepMinutes = RadarProvider.dwd.interval.inMinutes;
  static final int forecastRangeMinutes =
      RadarProvider.dwd.forecastRange.inMinutes;

  /// Opens the forecast bar, at the picture itself (0 minutes ahead).
  void openForecast() {
    _forecastMinutes = 0;
    _publish();
  }

  /// Closes the forecast bar: the map shows the pictures again, and the
  /// forecast's tiles are forgotten.
  void closeForecast() {
    _closeForecast();
    _publish();
  }

  void _closeForecast() {
    _forecastMinutes = null;
    _forecasts.clear();
    _forecastsOf = null;
    _forecastFailedAt.clear();
  }

  /// The forecast bar shows the forecast [minutes] ahead of DWD's picture
  /// (to its 5-minute steps, at most 2 hours; 0 = the picture itself).
  void showForecast(int minutes) {
    final step = forecastStepMinutes;
    final m = ((minutes / step).round() * step).clamp(0, forecastRangeMinutes);
    if (_forecastMinutes == m) return;
    _forecastMinutes = m;
    _publish();
  }

  /// Whether the forecast [minutes] ahead has its tiles for the area shown
  /// (or they failed just now): for playing it without blank frames.
  bool forecastReady(int minutes) {
    final base = state.frame, area = _area;
    if (minutes <= 0 || base == null || area == null) return true;
    final f = _forecastFrame(base, minutes);
    final (:level, :tiles) = f.tilesFor(area);
    final now = _now();
    return tiles.every((i) {
      final key = RadarTileKey(level, i);
      return f.tiles.containsKey(key) || _failedRecently(minutes, key, now);
    });
  }

  /// Loads every step's tiles for the area shown, in the order playing
  /// shows them: from the step after the one shown to 2 hours, then from
  /// the start. Stops when the bar closes.
  Future<void> preloadForecast() async {
    final step = forecastStepMinutes, range = forecastRangeMinutes;
    final from = (_forecastMinutes ?? 0) >= range ? 0 : _forecastMinutes ?? 0;
    for (var i = 1; i <= range ~/ step; i++) {
      if (_forecastMinutes == null || !_active || state.frame == null) return;
      await _loadForecast((from + i * step - step) % range + step);
    }
  }

  bool _failedRecently(int minutes, RadarTileKey key, DateTime now) =>
      _forecastFailedAt[(minutes, key)]
          ?.add(tileRetryAfter)
          .isAfter(now) ??
      false;

  /// The forecast [minutes] ahead made from [base] (a new picture makes them
  /// all anew).
  RadarFrame _forecastFrame(RadarFrame base, int minutes) {
    if (_forecastsOf != base.time) {
      _forecasts.clear();
      _forecastFailedAt.clear();
      _forecastsOf = base.time;
    }
    return _forecasts[minutes] ??= RadarFrame(
      time: base.time.add(Duration(minutes: minutes)),
      image: base.image,
      provider: base.provider,
      issued: base.time,
    );
  }

  /// Loads the forecast [minutes] ahead's missing tiles for the area shown.
  /// Single-flight per step; again if the map moved on meanwhile.
  Future<void> _loadForecast(int minutes) =>
      _forecastLoading[minutes] ??= _loadForecastTiles(minutes).whenComplete(
        // A block, not `=> remove(…)`: that returns this very future, and
        // whenComplete would wait for it — forever.
        () {
          _forecastLoading.remove(minutes);
        },
      );

  Future<void> _loadForecastTiles(int minutes) async {
    while (true) {
      final base = state.frame, area = _area;
      if (base == null || area == null || !_active) return;
      if (_forecastMinutes == null) return;
      final f = _forecastFrame(base, minutes);
      final (:level, :tiles) = f.tilesFor(area);
      final now = _now();
      final missing = [
        for (final i in tiles)
          if (!f.tiles.containsKey(RadarTileKey(level, i)) &&
              !_failedRecently(minutes, RadarTileKey(level, i), now))
            RadarTileKey(level, i),
      ];
      if (missing.isEmpty) return;
      final source = ref.read(radarSourceProvider);
      final loaded = <RadarTileKey, Uint8List>{};
      await Future.wait(
        missing.map((key) async {
          try {
            loaded[key] = await source.tile(
              f.time,
              f.image,
              key,
              issued: f.issued,
            );
          } on RadarUnreachable {
            _forecastFailedAt[(minutes, key)] = _now();
          } on FormatException {
            _forecastFailedAt[(minutes, key)] = _now();
          }
        }),
      );
      // Only into the forecasts of the same picture (a newer one makes them
      // anew), and only while the bar is open.
      if (_forecastMinutes == null || _forecastsOf != f.issued) return;
      if (loaded.isNotEmpty) {
        _forecasts[minutes] = _forecasts[minutes]!.withTiles(loaded);
        if (_forecastMinutes == minutes) _publish();
      }
      if (identical(_area, area)) return;
    }
  }

  /// What the overlay's picture found: whether some of it is beyond DWD's
  /// coverage, where OPERA's picture is drawn instead, and whether any of it
  /// is DWD's.
  void coverage({required bool beyondPrimary, bool primaryDrawn = true}) {
    if (beyondPrimary == _beyondPrimary && primaryDrawn == _primaryDrawn) {
      return;
    }
    _beyondPrimary = beyondPrimary;
    _primaryDrawn = primaryDrawn;
    if (!_fallbackNeeded) _fallback.stop();
    _publish();
  }
}

/// One radar's pictures: the newest frame, its tiles, and when to look for
/// the next one.
class _Feed {
  _Feed(this.owner, this._sourceOf, this._isActive);

  final RadarController owner;
  final RadarSource Function() _sourceOf;
  final bool Function() _isActive;

  RadarFrame? frame;
  RadarStatus status = RadarStatus.loading;
  Timer? _timer;
  DateTime? _dueAt;
  final Map<RadarTileKey, DateTime> _failedAt = {};
  Future<void>? _refreshing;
  Future<void>? _loadingTiles;

  RadarSource get _source => _sourceOf();
  DateTime _now() => owner._now();
  bool get _active => _isActive();

  /// Neither checking nor waiting to check.
  bool get idle => _refreshing == null && !(_timer?.isActive ?? false);

  /// A newer picture should be out by now.
  bool get _due => _dueAt == null || !_now().isBefore(_dueAt!);

  void stop() {
    _timer?.cancel();
    _timer = null;
  }

  void clear() {
    stop();
    frame = null;
    status = RadarStatus.loading;
    _dueAt = null;
    _failedAt.clear();
  }

  /// Looks for a picture newer than the one shown and loads it with the
  /// tiles of the last requested area. Single-flight.
  Future<void> refresh() => _refreshing ??= _refresh().whenComplete(() {
    _refreshing = null;
  });

  Future<void> _refresh() async {
    stop();
    if (!_active) return;
    final source = _source;
    final provider = source.provider;
    final current = frame;
    if (current != null && !_due) {
      // The next isn't out yet: just the tiles, and wait for it.
      final area = owner._area;
      if (area != null) requestTiles(area);
      _schedule(_dueAt!.difference(_now()));
      return;
    }
    try {
      final found = await source.newest(_now(), after: current?.time);
      if (!_active) return;
      if (found == null || _now().difference(found.time) > provider.maxAge) {
        // Nothing newer (yet), or nothing recent at all.
        _keepOrDrop(
          current == null ? RadarStatus.unavailable : RadarStatus.ready,
          provider,
          retry: provider.notYetRetry,
        );
        return;
      }
      _failedAt.clear();
      var next = RadarFrame(
        time: found.time,
        image: found.grid,
        provider: provider,
      );
      final area = owner._area;
      if (area != null) next = await _withTilesFor(next, area);
      if (!_active) return;
      frame = next;
      status = RadarStatus.ready;
      _dueAt = found.time.add(provider.interval + provider.publishDelay);
      owner._publish();
      _schedule(_dueAt!.difference(_now()));
    } on RadarUnreachable {
      _keepOrDrop(RadarStatus.offline, provider);
    } on FormatException {
      _keepOrDrop(RadarStatus.unavailable, provider);
    }
  }

  /// Keeps the current picture (unless it's too old) and tries again later.
  void _keepOrDrop(
    RadarStatus next,
    RadarProvider provider, {
    Duration retry = RadarController.retryAfter,
  }) {
    if (!_active) return;
    final shown = frame;
    final fresh =
        shown != null && _now().difference(shown.time) <= provider.maxAge;
    status = fresh && next == RadarStatus.ready ? RadarStatus.ready : next;
    frame = fresh ? shown : null;
    owner._publish();
    _schedule(retry);
  }

  void _schedule(Duration delay) {
    _timer?.cancel();
    if (!_active) return;
    final wait = delay < const Duration(minutes: 1)
        ? const Duration(minutes: 1)
        : delay;
    _timer = Timer(wait, () => unawaited(refresh()));
  }

  /// The overlay shows [area]: load the current picture's tiles for it.
  void requestTiles(RadarArea area) {
    final shown = frame;
    if (shown == null || !_active) return;
    final (:level, :tiles) = shown.tilesFor(area);
    final now = _now();
    if (tiles.every((i) {
      final key = RadarTileKey(level, i);
      return shown.tiles.containsKey(key) ||
          (_failedAt[key]?.add(RadarController.tileRetryAfter).isAfter(now) ??
              false);
    })) {
      return;
    }
    _loadingTiles ??= _loadTiles().whenComplete(() => _loadingTiles = null);
  }

  Future<void> _loadTiles() async {
    // Loop: the map may have moved on while tiles were loading.
    while (true) {
      final shown = frame, area = owner._area;
      if (shown == null || area == null || !_active) return;
      final loaded = await _withTilesFor(shown, area);
      if (!_active) return;
      // Only if no newer picture replaced it meanwhile.
      if (identical(frame, shown)) {
        if (identical(loaded, shown)) return;
        frame = loaded;
        owner._publish();
      }
      if (owner._area == area) return;
    }
  }

  /// [shown] plus its missing tiles for [area]. A tile that fails to load is
  /// left out (drawn as nothing) and tried again on the next request.
  Future<RadarFrame> _withTilesFor(RadarFrame shown, RadarArea area) async {
    final (:level, :tiles) = shown.tilesFor(area);
    final now = _now();
    final missing = [
      for (final i in tiles)
        if (!shown.tiles.containsKey(RadarTileKey(level, i)) &&
            !(_failedAt[RadarTileKey(level, i)]
                    ?.add(RadarController.tileRetryAfter)
                    .isAfter(now) ??
                false))
          RadarTileKey(level, i),
    ];
    if (missing.isEmpty) return shown;
    final source = _source;
    final loaded = <RadarTileKey, Uint8List>{};
    await Future.wait(
      missing.map((key) async {
        try {
          loaded[key] = await source.tile(shown.time, shown.image, key);
          _failedAt.remove(key);
        } on RadarUnreachable {
          _failedAt[key] = _now();
        } on FormatException {
          _failedAt[key] = _now();
        }
      }),
    );
    return loaded.isEmpty ? shown : shown.withTiles(loaded);
  }
}
