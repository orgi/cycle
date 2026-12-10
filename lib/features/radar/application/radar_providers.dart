import 'dart:async';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/radar/radar_frame.dart';
import '../../../core/radar/radar_raster.dart';
import '../../../core/radar/radar_source.dart';
import '../../settings/application/settings_providers.dart';

/// Where radar frames come from. Overridable in tests (and the emulator GUI
/// test, which has no business downloading real radar).
final radarSourceProvider = Provider<RadarSource>((ref) => OperaRadarSource());

/// The clock the radar uses (frame times, ages). Overridable in tests.
final radarClockProvider = Provider<DateTime Function()>((ref) => DateTime.now);

/// Draws a radar picture off the UI thread. Overridable in tests, where a
/// plain synchronous call is easier to drive than an isolate.
final radarRasterizerProvider =
    Provider<Future<Uint8List> Function(RadarRasterJob)>(
      (ref) =>
          (job) => Isolate.run(() => rasterizeRadar(job)),
    );

/// Whether the app is in the foreground. The radar only downloads then.
/// Overridable in tests.
final radarForegroundProvider = NotifierProvider<RadarForeground, bool>(
  RadarForeground.new,
);

class RadarForeground extends Notifier<bool> {
  @override
  bool build() {
    final listener = AppLifecycleListener(
      onStateChange: (s) {
        state =
            s == AppLifecycleState.resumed || s == AppLifecycleState.inactive;
      },
    );
    ref.onDispose(listener.dispose);
    final now = WidgetsBinding.instance.lifecycleState;
    return now == null ||
        now == AppLifecycleState.resumed ||
        now == AppLifecycleState.inactive;
  }

  void set(bool foreground) => state = foreground;
}

enum RadarStatus {
  /// The radar overlay is switched off.
  off,

  /// Looking for the first picture.
  loading,

  /// A picture is shown (see [RadarState.frame] for its time).
  ready,

  /// The server answered, but has no recent picture.
  unavailable,

  /// The server couldn't be reached; an older picture may still show.
  offline,
}

class RadarState {
  const RadarState(this.status, [this.frame]);

  final RadarStatus status;

  /// The newest picture, with the tiles loaded so far. Null while there's
  /// none, or the last one got older than [RadarController.maxAge].
  final RadarFrame? frame;
}

/// The rain radar shown over the home map.
///
/// While the overlay is switched on (`AppSettings.radarOverlay`) and the app
/// is in the foreground, it fetches the newest OPERA picture, and the next
/// one when that should be out (every 5 minutes, ~4-5 minutes after its
/// observation time). Only the tiles of the area the map shows
/// ([request]) are downloaded. Nothing runs in the background or while it's
/// off.
final radarControllerProvider = NotifierProvider<RadarController, RadarState>(
  RadarController.new,
);

class RadarController extends Notifier<RadarState> {
  /// Pictures come every 5 minutes.
  static const interval = Duration(minutes: 5);

  /// How long after its observation time a picture is reliably out.
  static const publishDelay = Duration(minutes: 5);

  /// A failed or empty check is retried after this.
  static const retryAfter = Duration(minutes: 2);

  /// Rain moves 30-60 km/h: an older picture isn't shown at all.
  static const maxAge = Duration(minutes: 45);

  /// The age from which the picture's time is shown as stale.
  static const staleAfter = Duration(minutes: 15);

  /// A tile that failed isn't asked for again before this (the map asks on
  /// every move, up to once a frame).
  static const tileRetryAfter = Duration(seconds: 30);

  Timer? _timer;
  final Map<RadarTileKey, DateTime> _failedAt = {};
  Future<void>? _refreshing;
  Future<void>? _loadingTiles;
  RadarArea? _area;
  bool _disposed = false;

  RadarSource get _source => ref.read(radarSourceProvider);
  DateTime _now() => ref.read(radarClockProvider)();

  @override
  RadarState build() {
    final enabled = ref.watch(settingsProvider.select((s) => s.radarOverlay));
    final foreground = ref.watch(radarForegroundProvider);
    _disposed = false;
    ref.onDispose(() {
      _disposed = true;
      _timer?.cancel();
      _timer = null;
    });
    if (!enabled) return _last = const RadarState(RadarStatus.off);
    // Back from the background (or the switch flipped): check at once; the
    // picture shown before stays until a newer one is in.
    scheduleMicrotask(() {
      if (!_disposed && foreground) unawaited(refresh());
    });
    final previous = _last;
    return _last = previous.frame != null
        ? previous
        : const RadarState(RadarStatus.loading);
  }

  /// The state, also across a rebuild (Riverpod reuses this notifier).
  RadarState _last = const RadarState(RadarStatus.off);

  @override
  set state(RadarState value) {
    _last = value;
    super.state = value;
  }

  bool get _active =>
      !_disposed &&
      ref.read(settingsProvider).radarOverlay &&
      ref.read(radarForegroundProvider);

  /// Looks for a picture newer than the one shown and loads it with the
  /// tiles of the last requested area. Single-flight.
  Future<void> refresh() => _refreshing ??= _refresh().whenComplete(() {
    _refreshing = null;
  });

  Future<void> _refresh() async {
    _timer?.cancel();
    if (!_active) return;
    final current = state.frame;
    try {
      for (final time in radarCandidateTimes(_now())) {
        if (current != null && !time.isAfter(current.time)) break;
        final image = await _source.header(time);
        if (!_active) return;
        if (image == null) continue;
        _failedAt.clear();
        var frame = RadarFrame(time: time, image: image);
        final area = _area;
        if (area != null) frame = await _withTilesFor(frame, area);
        if (!_active) return;
        state = RadarState(RadarStatus.ready, frame);
        _schedule(time.add(interval + publishDelay).difference(_now()));
        return;
      }
      // Nothing newer.
      _keepOrDrop(
        current == null ? RadarStatus.unavailable : RadarStatus.ready,
      );
    } on RadarUnreachable {
      _keepOrDrop(RadarStatus.offline);
    } on FormatException {
      _keepOrDrop(RadarStatus.unavailable);
    }
  }

  /// Keeps the current picture (unless it's too old) and tries again later.
  void _keepOrDrop(RadarStatus status) {
    if (!_active) return;
    final frame = state.frame;
    final fresh = frame != null && _now().difference(frame.time) <= maxAge;
    state = RadarState(
      fresh && status == RadarStatus.ready ? RadarStatus.ready : status,
      fresh ? frame : null,
    );
    _schedule(retryAfter);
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
  void request(RadarArea area) {
    _area = area;
    final frame = state.frame;
    if (frame == null || !_active) return;
    final (:level, :tiles) = radarTilesFor(frame.image, area);
    final now = _now();
    if (tiles.every((i) {
      final key = RadarTileKey(level, i);
      return frame.tiles.containsKey(key) ||
          (_failedAt[key]?.add(tileRetryAfter).isAfter(now) ?? false);
    })) {
      return;
    }
    _loadingTiles ??= _loadTiles().whenComplete(() => _loadingTiles = null);
  }

  Future<void> _loadTiles() async {
    // Loop: the map may have moved on while tiles were loading.
    while (true) {
      final frame = state.frame, area = _area;
      if (frame == null || area == null || !_active) return;
      final loaded = await _withTilesFor(frame, area);
      if (!_active) return;
      // Only if no newer picture replaced it meanwhile.
      if (identical(state.frame, frame)) {
        if (identical(loaded, frame)) return;
        state = RadarState(state.status, loaded);
      }
      if (_area == area) return;
    }
  }

  /// [frame] plus its missing tiles for [area]. A tile that fails to load is
  /// left out (drawn as nothing) and tried again on the next request.
  Future<RadarFrame> _withTilesFor(RadarFrame frame, RadarArea area) async {
    final (:level, :tiles) = radarTilesFor(frame.image, area);
    final now = _now();
    final missing = [
      for (final i in tiles)
        if (!frame.tiles.containsKey(RadarTileKey(level, i)) &&
            !(_failedAt[RadarTileKey(level, i)]
                    ?.add(tileRetryAfter)
                    .isAfter(now) ??
                false))
          RadarTileKey(level, i),
    ];
    if (missing.isEmpty) return frame;
    final loaded = <RadarTileKey, Uint8List>{};
    await Future.wait(
      missing.map((key) async {
        try {
          loaded[key] = await _source.tile(frame.time, frame.image, key);
          _failedAt.remove(key);
        } on RadarUnreachable {
          _failedAt[key] = _now();
        } on FormatException {
          _failedAt[key] = _now();
        }
      }),
    );
    return loaded.isEmpty ? frame : frame.withTiles(loaded);
  }
}
