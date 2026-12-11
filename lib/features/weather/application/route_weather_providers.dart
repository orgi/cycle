import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/weather/hourly_forecast.dart';
import '../../../core/weather/open_meteo.dart';
import '../../dashboard/application/app_foreground_providers.dart';
import '../../dashboard/application/ride_providers.dart';
import '../../routing/application/follow_route_providers.dart';
import '../../routing/domain/follow_route.dart';
import '../../routing/domain/route_navigator.dart';
import '../../settings/application/bike_profile_providers.dart';
import '../../tracks/application/track_providers.dart';
import '../domain/route_weather.dart';
import 'weather_providers.dart';

enum RouteForecastStatus {
  /// No route followed.
  idle,

  /// Asking for the first forecast.
  loading,

  /// [RouteForecastState.forecasts] are the latest.
  ready,

  /// The last request failed; forecasts shown are from before.
  offline,
}

/// The followed route's stops and their hourly forecasts.
class RouteForecastState {
  const RouteForecastState(
    this.status, {
    this.route,
    this.stops = const [],
    this.forecasts = const [],
    this.fetchedAt,
  });

  static const idle = RouteForecastState(RouteForecastStatus.idle);

  final RouteForecastStatus status;
  final FollowRoute? route;
  final List<RouteWeatherStop> stops;

  /// [stops]' forecasts, same order; empty before the first answer.
  final List<HourlyForecast?> forecasts;
  final DateTime? fetchedAt;
}

/// The forecast along the followed route, for the WEATHER tile and its sheet.
///
/// Alive only while one of them watches it, and it only asks Open-Meteo while
/// Radl is in the foreground: once a route is followed, then every
/// [refreshEvery]. All stops go in one request (at most
/// [kRouteWeatherMaxStops]: the route's points every 5 km, snapped to ~2 km,
/// heights to 10 m — the rider's own position isn't sent).
final routeForecastProvider =
    NotifierProvider.autoDispose<RouteForecastController, RouteForecastState>(
      RouteForecastController.new,
    );

class RouteForecastController extends Notifier<RouteForecastState> {
  /// The models run every 1-3 hours.
  static const refreshEvery = Duration(hours: 1);

  /// A failed request is tried again after this.
  static const retryAfter = Duration(minutes: 2);

  /// An older forecast isn't used.
  static const maxAge = Duration(hours: 6);

  /// From the hour before now: enough for a long ride planned for tomorrow.
  static const forecastHours = 48;

  Timer? _timer;
  bool _disposed = false;
  DateTime? _failedAt;
  Future<void>? _fetching;

  DateTime _now() => ref.read(weatherClockProvider)();

  /// The state, also across a rebuild (Riverpod reuses this notifier).
  RouteForecastState _last = RouteForecastState.idle;

  @override
  set state(RouteForecastState value) {
    _last = value;
    super.state = value;
  }

  @override
  RouteForecastState build() {
    final route = ref.watch(followRouteProvider);
    final foreground = ref.watch(appForegroundProvider);
    _disposed = false;
    ref.onDispose(() {
      _disposed = true;
      _timer?.cancel();
      _timer = null;
    });
    if (route == null) {
      _failedAt = null;
      return _last = RouteForecastState.idle;
    }
    if (_last.route?.fingerprint != route.fingerprint) {
      _failedAt = null;
      _last = RouteForecastState(
        RouteForecastStatus.loading,
        route: route,
        stops: routeWeatherStops(route),
      );
    } else if (_last.fetchedAt != null &&
        _now().difference(_last.fetchedAt!) > maxAge) {
      _last = RouteForecastState(
        RouteForecastStatus.loading,
        route: route,
        stops: _last.stops,
      );
    }
    // Not from inside build: state can't change there.
    if (foreground) scheduleMicrotask(_check);
    return _last;
  }

  bool get _active => !_disposed && ref.read(appForegroundProvider);

  void _check() {
    if (!_active || _fetching != null) return;
    final current = state;
    if (current.route == null || current.stops.isEmpty) return;
    final now = _now();
    final failedAt = _failedAt;
    if (failedAt != null) {
      final wait = retryAfter - now.difference(failedAt);
      if (wait > Duration.zero) return _schedule(wait);
    }
    final fetchedAt = current.fetchedAt;
    if (fetchedAt != null) {
      final wait = refreshEvery - now.difference(fetchedAt);
      if (wait > Duration.zero) return _schedule(wait);
    }
    _fetching = _fetch(current).whenComplete(() => _fetching = null);
  }

  Future<void> _fetch(RouteForecastState asked) async {
    // Stops in the same cell at the same height are asked for once.
    final points = <WeatherPoint>[];
    final indexOf = <int>[];
    for (final stop in asked.stops) {
      final p = stop.point;
      var i = points.indexOf(p);
      if (i < 0) {
        i = points.length;
        points.add(p);
      }
      indexOf.add(i);
    }
    try {
      final answer = await ref
          .read(weatherClientProvider)
          .hourlyForecasts(points, hours: forecastHours);
      if (_disposed || state.route?.fingerprint != asked.route!.fingerprint) {
        return;
      }
      _failedAt = null;
      state = RouteForecastState(
        RouteForecastStatus.ready,
        route: asked.route,
        stops: asked.stops,
        forecasts: [for (final i in indexOf) answer[i]],
        fetchedAt: _now(),
      );
      _schedule(refreshEvery);
    } on WeatherUnavailable {
      if (_disposed || state.route?.fingerprint != asked.route!.fingerprint) {
        return;
      }
      _failedAt = _now();
      final s = state;
      // Too old to go by: dropped.
      final stale =
          s.fetchedAt != null && _now().difference(s.fetchedAt!) > maxAge;
      state = RouteForecastState(
        RouteForecastStatus.offline,
        route: s.route,
        stops: s.stops,
        forecasts: stale ? const [] : s.forecasts,
        fetchedAt: stale ? null : s.fetchedAt,
      );
      _schedule(retryAfter);
    }
  }

  void _schedule(Duration after) {
    _timer?.cancel();
    _timer = Timer(after, _check);
  }
}

/// When the rider plans to leave, for the sheet's choice.
enum DepartureChoice {
  now('Now'),
  in1h('In 1 h'),
  in2h('In 2 h'),
  in4h('In 4 h'),
  tomorrow('Tomorrow 9:00');

  const DepartureChoice(this.label);
  final String label;
}

class RouteDeparture {
  const RouteDeparture(this.choice, this.at);

  /// [choice] made at [now].
  factory RouteDeparture.of(DepartureChoice choice, DateTime now) {
    final local = now.toLocal();
    return RouteDeparture(choice, switch (choice) {
      DepartureChoice.now => now,
      DepartureChoice.in1h => now.add(const Duration(hours: 1)),
      DepartureChoice.in2h => now.add(const Duration(hours: 2)),
      DepartureChoice.in4h => now.add(const Duration(hours: 4)),
      DepartureChoice.tomorrow => DateTime(
        local.year,
        local.month,
        local.day + 1,
        9,
      ),
    });
  }

  final DepartureChoice choice;
  final DateTime at;
}

/// When the rider plans to leave (null: now). Only used while no ride is
/// recorded; a time that has passed means now. In memory only.
final routeDepartureProvider =
    NotifierProvider<RouteDepartureController, RouteDeparture?>(
      RouteDepartureController.new,
    );

class RouteDepartureController extends Notifier<RouteDeparture?> {
  @override
  RouteDeparture? build() => null;

  void choose(DepartureChoice choice) => state = choice == DepartureChoice.now
      ? null
      : RouteDeparture.of(choice, ref.read(weatherClockProvider)());
}

/// Ticks every minute, so arrival times made from "now" move on without a
/// GPS fix.
final _minuteProvider = NotifierProvider.autoDispose<_MinuteTick, int>(
  _MinuteTick.new,
);

class _MinuteTick extends Notifier<int> {
  @override
  int build() {
    final timer = Timer.periodic(
      const Duration(minutes: 1),
      (_) => state = state + 1,
    );
    ref.onDispose(timer.cancel);
    return 0;
  }
}

/// Where on the route the weather is told from: the ride's place on it while
/// recording; otherwise its start — unless the rider is part-way along it
/// (on it, ≥ 1 km from either end: a loop's start is also its end).
double routeWeatherFromMeters(
  RouteProgress? progress, {
  required bool recording,
}) {
  if (progress == null) return 0;
  if (recording) return progress.traveledMeters;
  final partWay =
      progress.crossTrackMeters <= 100 &&
      progress.traveledMeters >= 1000 &&
      progress.remainingMeters >= 1000;
  return partWay ? progress.traveledMeters : 0;
}

/// The weather ahead along the followed route, as the WEATHER tile and the
/// sheet show it.
class RouteWeatherView {
  const RouteWeatherView({
    required this.status,
    required this.ahead,
    required this.summary,
    required this.paceSource,
    required this.start,
    required this.planning,
    required this.fromMeters,
    this.paceMps,
  });

  final RouteForecastStatus status;
  final List<StopWeather> ahead;
  final RouteWeatherSummary summary;
  final RoutePaceSource paceSource;

  /// The speed the times are made with (null: the route's own times).
  final double? paceMps;

  /// Where on the route the first entry is (0: its start).
  final double fromMeters;

  /// When the rider leaves (or left: now) the first entry's place.
  final DateTime start;

  /// No ride: the times are for a departure ([routeDepartureProvider]).
  final bool planning;
}

/// This ride's average, once it has gone far enough to mean something.
const double kRidePaceAfterMeters = 3000;

final routeWeatherProvider = Provider.autoDispose<RouteWeatherView?>((ref) {
  final forecast = ref.watch(routeForecastProvider);
  final route = forecast.route;
  if (route == null || forecast.stops.isEmpty) return null;
  ref.watch(_minuteProvider);
  final recording = ref.watch(recordingProvider);
  // To 100 m: not a new view on every fix.
  final from =
      ref.watch(
        routeProgressProvider.select(
          (p) =>
              (routeWeatherFromMeters(p, recording: recording) / 100).round(),
        ),
      ) *
      100.0;
  final rideAvg = ref.watch(
    rideMetricsProvider.select(
      (m) => recording && m.distanceMeters >= kRidePaceAfterMeters
          ? (m.avgSpeedMps * 10).round() / 10
          : null,
    ),
  );
  final bike = ref.watch(bikeProfilesProvider.select((s) => s.activeId));
  final usual = usualSpeedMps(
    ref.watch(tracksProvider).value ?? const [],
    bikeId: bike,
  );
  final now = ref.read(weatherClockProvider)();
  final departure = recording ? null : ref.watch(routeDepartureProvider)?.at;
  final start = departure != null && departure.isAfter(now) ? departure : now;
  final pace = RoutePace.of(
    route: route,
    fromMeters: math.min(from, route.totalMeters),
    start: start,
    rideAvgMps: rideAvg,
    usualMps: usual,
  );
  final ahead = routeWeatherAhead(
    stops: forecast.stops,
    forecasts: forecast.forecasts.isEmpty
        ? List.filled(forecast.stops.length, null)
        : forecast.forecasts,
    fromMeters: math.min(from, route.totalMeters),
    pace: pace,
  );
  return RouteWeatherView(
    status: forecast.status,
    ahead: ahead,
    summary: RouteWeatherSummary.of(ahead),
    paceSource: pace.source,
    paceMps: pace.mps,
    start: start,
    planning: !recording,
    fromMeters: math.min(from, route.totalMeters),
  );
});
