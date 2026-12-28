import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/db/database.dart';
import '../../../core/weather/open_meteo.dart';
import '../../../core/weather/ride_weather.dart';
import '../../dashboard/application/app_foreground_providers.dart';
import '../../dashboard/application/ride_providers.dart';
import '../../settings/application/settings_providers.dart';
import 'weather_providers.dart';

/// A ride's recorded points as [RideSample]s.
List<RideSample> rideSamplesOf(List<TrackPoint> points) => [
      for (final p in points)
        (
          time: p.time,
          latitude: p.latitude,
          longitude: p.longitude,
          altitude: p.altitude,
          speedMps: p.speedMps,
        ),
    ];

/// A ride's stored weather: [fetched] once asked for; [weather] null when
/// Open-Meteo had nothing (or it couldn't be read).
class RideWeatherEntry {
  const RideWeatherEntry({required this.fetched, this.weather});

  static const missing = RideWeatherEntry(fetched: false);

  final bool fetched;
  final RideWeather? weather;

  static RideWeatherEntry of(RideWeatherRow? row) {
    if (row == null) return missing;
    final data = row.data;
    if (data == null) return const RideWeatherEntry(fetched: true);
    try {
      return RideWeatherEntry(
        fetched: true,
        weather: RideWeather.fromJson(jsonDecode(data) as Map<String, dynamic>),
      );
    } on FormatException {
      return const RideWeatherEntry(fetched: true);
    }
  }
}

/// A ride's weather, live (it arrives a moment after the ride ends).
final rideWeatherProvider =
    StreamProvider.autoDispose.family<RideWeatherEntry, int>(
  (ref, trackId) => ref
      .watch(appDatabaseProvider)
      .watchRideWeather(trackId)
      .map(RideWeatherEntry.of),
);

/// How the weather for rides is coming along.
class RideWeatherStatus {
  const RideWeatherStatus({this.waiting, this.failing = false});

  /// Rides still without weather; null until counted.
  final int? waiting;

  /// The last request failed (no connection, Open-Meteo failing).
  final bool failing;
}

/// How fast [RideWeatherController] goes. Overridable in tests.
class RideWeatherPacing {
  const RideWeatherPacing({
    this.hourlyBudget = 600,
    this.pause = const Duration(seconds: 3),
    this.retryAfter = const Duration(minutes: 2),
  });

  /// Places asked for an hour, at most.
  final int hourlyBudget;

  /// Between two requests.
  final Duration pause;

  /// After a failed request.
  final Duration retryAfter;
}

final rideWeatherPacingProvider =
    Provider<RideWeatherPacing>((ref) => const RideWeatherPacing());

/// Gets every finished ride its weather (`AppSettings.rideWeather`): one
/// Open-Meteo request per ride, for the places [rideWeatherPlaces] picks and
/// the ride's hours — newest rides first, so a ride just stopped comes next
/// and the past ones follow.
///
/// Only while switched on, Radl is in the foreground and no ride is being
/// recorded; at most [RideWeatherPacing.hourlyBudget] places an hour
/// (Open-Meteo's free API allows 5000 calls an hour per IP and doesn't say
/// whether a request for several places counts once or per place) and a
/// request every [RideWeatherPacing.pause].
/// Listened from `main()`; wakes on every change to the rides (a ride
/// stopped, continued, synced or imported).
final rideWeatherControllerProvider =
    NotifierProvider<RideWeatherController, RideWeatherStatus>(
        RideWeatherController.new);

class RideWeatherController extends Notifier<RideWeatherStatus> {
  /// Rides that ended this recently go to the forecast API (which has the
  /// last hours for sure), older ones to the Historical Forecast API.
  static const recentFor = Duration(days: 60);

  final List<(DateTime, int)> _sent = [];
  DateTime? _failedAt;
  DateTime? _lastRequest;
  Future<void>? _working;
  Timer? _timer;
  StreamSubscription<List<Track>>? _rides;
  bool _disposed = false;
  RideWeatherStatus _last = const RideWeatherStatus();

  DateTime _now() => ref.read(weatherClockProvider)();
  RideWeatherPacing get _pacing => ref.read(rideWeatherPacingProvider);

  @override
  set state(RideWeatherStatus value) {
    _last = value;
    super.state = value;
  }

  @override
  RideWeatherStatus build() {
    final on = ref.watch(settingsProvider.select((s) => s.rideWeather));
    ref.watch(appForegroundProvider);
    ref.watch(recordingProvider);
    _disposed = false;
    ref.onDispose(() {
      _disposed = true;
      _timer?.cancel();
      _timer = null;
      _rides?.cancel();
      _rides = null;
    });
    if (!on) return _last = const RideWeatherStatus();
    // Any change to the rides — a stop, a continuation, a sync, an import —
    // may bring one without weather.
    _rides = ref
        .read(appDatabaseProvider)
        .watchTracks()
        .listen((_) => scheduleMicrotask(_check));
    return _last;
  }

  bool get _active =>
      !_disposed &&
      ref.read(settingsProvider).rideWeather &&
      ref.read(appForegroundProvider) &&
      !ref.read(recordingProvider);

  void _check() {
    if (!_active || _working != null) return;
    final now = _now();
    final failedAt = _failedAt;
    if (failedAt != null) {
      final wait = _pacing.retryAfter - now.difference(failedAt);
      if (wait > Duration.zero) return _schedule(wait);
    }
    final last = _lastRequest;
    if (last != null) {
      final wait = _pacing.pause - now.difference(last);
      if (wait > Duration.zero) return _schedule(wait);
    }
    _working = _next().whenComplete(() {
      _working = null;
    });
  }

  /// Fetches the weather of the newest ride without it, then looks again.
  Future<void> _next() async {
    final db = ref.read(appDatabaseProvider);
    final waiting = await db.countTracksNeedingWeather();
    if (!_active) return;
    if (waiting != _last.waiting) {
      state = RideWeatherStatus(waiting: waiting, failing: _last.failing);
    }
    if (waiting == 0) return;
    final rides = await db.tracksNeedingWeather();
    if (!_active || rides.isEmpty) return;
    final track = rides.first;
    final endedAt = track.endedAt!;
    final samples = rideSamplesOf(await db.pointsFor(track.id));
    if (!_active) return;
    if (samples.length < 2) {
      await _save(db, track.id, endedAt, null);
      return _again(db);
    }
    final places = rideWeatherPlaces(samples);
    final points = {for (final p in places) p.point}.toList();

    final now = _now();
    _sent.removeWhere((e) => now.difference(e.$1) >= const Duration(hours: 1));
    final used = _sent.fold<int>(0, (sum, e) => sum + e.$2);
    if (used > 0 && used + points.length > _pacing.hourlyBudget) {
      return _schedule(
          const Duration(hours: 1) - now.difference(_sent.first.$1));
    }
    final hours = rideWeatherHours(samples.first.time, samples.last.time);
    _sent.add((now, points.length));
    _lastRequest = now;
    try {
      final forecasts = await ref.read(weatherClientProvider).pastHourly(
            points,
            fromHour: hours.from,
            toHour: hours.to,
            recent: now.difference(endedAt) < recentFor,
          );
      if (_disposed) return;
      _failedAt = null;
      final byPoint = {
        for (var i = 0; i < points.length; i++) points[i]: forecasts[i],
      };
      final usable = forecasts
          .any((f) => f.temperatureC.any((v) => v != null));
      await _save(
        db,
        track.id,
        endedAt,
        usable
            ? jsonEncode(RideWeather(
                places,
                [for (final p in places) byPoint[p.point]!],
              ).toJson())
            : null,
      );
    } on WeatherUnavailable catch (e) {
      if (_disposed) return;
      if (e.rejected) {
        // A ride Open-Meteo has nothing for: don't ask again.
        await _save(db, track.id, endedAt, null);
      } else {
        _failedAt = _now();
        state = RideWeatherStatus(waiting: _last.waiting, failing: true);
        return _schedule(_pacing.retryAfter);
      }
    }
    return _again(db);
  }

  Future<void> _save(
      AppDatabase db, int trackId, DateTime endedAt, String? data) async {
    try {
      await db.saveRideWeather(trackId, rideEndedAt: endedAt, data: data);
    } catch (e) {
      // Erased meanwhile (a purged duplicate): nothing to keep it for.
      debugPrint('ride weather: not saved for ride $trackId: $e');
    }
  }

  Future<void> _again(AppDatabase db) async {
    final waiting = await db.countTracksNeedingWeather();
    if (_disposed) return;
    state = RideWeatherStatus(waiting: waiting);
    if (waiting > 0) _schedule(_pacing.pause);
  }

  void _schedule(Duration after) {
    _timer?.cancel();
    _timer = Timer(after, _check);
  }
}
