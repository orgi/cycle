import 'dart:math' as math;

import '../../../core/db/database.dart';
import '../../../core/utils/geo.dart';
import '../../../core/weather/hourly_forecast.dart';
import '../../../core/weather/open_meteo.dart';
import '../../routing/domain/follow_route.dart';
import '../../routing/domain/ghost_rider.dart';

/// Stops are this far apart along the route (the weather models' grid is
/// ~2 km; weather rarely changes faster along a road)…
const double kRouteWeatherSpacingMeters = 5000;

/// …unless the route needs more than this many; then they spread out. One
/// request holds them all.
const int kRouteWeatherMaxStops = 40;

/// A place along the route the forecast is asked for.
class RouteWeatherStop {
  const RouteWeatherStop({
    required this.distanceMeters,
    required this.latitude,
    required this.longitude,
    required this.bearingDegrees,
    this.elevationMeters,
  });

  /// From the route's start.
  final double distanceMeters;
  final double latitude;
  final double longitude;

  /// The route's direction here (for head- or tailwind).
  final double bearingDegrees;

  /// The route's height here, when the GPX has heights.
  final double? elevationMeters;

  /// What is sent for it: snapped to ~2 km, height to 10 m.
  WeatherPoint get point =>
      WeatherPoint.near(latitude, longitude, elevationMeters: elevationMeters);
}

/// The stops along [route]: its start, every [kRouteWeatherSpacingMeters]
/// (or more, at most [kRouteWeatherMaxStops]) and its end.
List<RouteWeatherStop> routeWeatherStops(FollowRoute route) {
  final total = route.totalMeters;
  if (route.points.length < 2 || total <= 0) return const [];
  final spacing = math.max(
    kRouteWeatherSpacingMeters,
    total / (kRouteWeatherMaxStops - 1),
  );
  final n = (total / spacing + 1e-9).floor();
  final distances = [for (var i = 0; i <= n; i++) i * spacing];
  if (total - distances.last > spacing / 4) {
    distances.add(total);
  } else {
    distances[distances.length - 1] = total;
  }
  const look = 300.0; // the direction over ±300 m: not a hairpin's corner
  return [
    for (final d in distances.take(kRouteWeatherMaxStops))
      () {
        final (lat, lon) = routePositionAt(route, d);
        final (lat0, lon0) = routePositionAt(route, math.max(0, d - look));
        final (lat1, lon1) = routePositionAt(route, math.min(total, d + look));
        return RouteWeatherStop(
          distanceMeters: d,
          latitude: lat,
          longitude: lon,
          bearingDegrees: bearingDegrees(lat0, lon0, lat1, lon1),
          elevationMeters: route.elevationAt(d),
        );
      }(),
  ];
}

/// Where [route] is [distanceMeters] from its start.
(double, double) routePositionAt(FollowRoute route, double distanceMeters) {
  final i = _segmentAt(route, distanceMeters);
  final a = route.points[i], b = route.points[i + 1];
  final span = b.distanceFromStartMeters - a.distanceFromStartMeters;
  final t = span <= 0
      ? 0.0
      : ((distanceMeters - a.distanceFromStartMeters) / span).clamp(0.0, 1.0);
  return (
    a.latitude + (b.latitude - a.latitude) * t,
    a.longitude + (b.longitude - a.longitude) * t,
  );
}

/// The planned time from the start to [distanceMeters], for a timed route.
Duration? routeTimeAt(FollowRoute route, double distanceMeters) {
  if (!route.isTimed) return null;
  final i = _segmentAt(route, distanceMeters);
  final a = route.points[i], b = route.points[i + 1];
  final span = b.distanceFromStartMeters - a.distanceFromStartMeters;
  final t = span <= 0
      ? 0.0
      : ((distanceMeters - a.distanceFromStartMeters) / span).clamp(0.0, 1.0);
  final ta = a.timeFromStart!.inMilliseconds;
  final tb = b.timeFromStart!.inMilliseconds;
  return Duration(milliseconds: (ta + (tb - ta) * t).round());
}

/// The index i with points[i] ≤ distance ≤ points[i + 1].
int _segmentAt(FollowRoute route, double distance) {
  final pts = route.points;
  var lo = 0, hi = pts.length - 1;
  if (distance <= pts.first.distanceFromStartMeters) return 0;
  if (distance >= pts.last.distanceFromStartMeters) return pts.length - 2;
  while (hi - lo > 1) {
    final mid = (lo + hi) >> 1;
    if (pts[mid].distanceFromStartMeters <= distance) {
      lo = mid;
    } else {
      hi = mid;
    }
  }
  return lo;
}

/// Where the arrival times come from.
enum RoutePaceSource {
  /// This ride's average so far.
  ride,

  /// The route's own times (a planned tour from Komoot & co.).
  route,

  /// The rider's recent rides on this bike.
  usual,

  /// [GhostRider.defaultTargetSpeedMps], with nothing better.
  assumed,
}

/// When the rider gets where along the route.
class RoutePace {
  RoutePace._(this.source, this._eta, [this.mps]);

  /// Leaving [fromMeters] at [start]. The first source there is wins: this
  /// ride's average ([rideAvgMps], once it means something), the route's own
  /// times, the rider's usual speed ([usualMps]), 25 km/h.
  factory RoutePace.of({
    required FollowRoute route,
    required double fromMeters,
    required DateTime start,
    double? rideAvgMps,
    double? usualMps,
  }) {
    RoutePace bySpeed(RoutePaceSource source, double mps) =>
        RoutePace._(source, (d) {
          final s = math.max(0.0, d - fromMeters) / mps;
          return start.add(Duration(milliseconds: (s * 1000).round()));
        }, mps);
    if (rideAvgMps != null && rideAvgMps >= kMinPaceMps) {
      return bySpeed(RoutePaceSource.ride, rideAvgMps);
    }
    final planned = route.totalDuration;
    if (planned != null && planned >= const Duration(minutes: 1)) {
      final from = routeTimeAt(route, fromMeters)!;
      return RoutePace._(RoutePaceSource.route, (d) {
        final ahead = routeTimeAt(route, math.max(d, fromMeters))! - from;
        return start.add(ahead);
      });
    }
    if (usualMps != null && usualMps >= kMinPaceMps) {
      return bySpeed(RoutePaceSource.usual, usualMps);
    }
    return bySpeed(RoutePaceSource.assumed, GhostRider.defaultTargetSpeedMps);
  }

  final RoutePaceSource source;
  final DateTime Function(double meters) _eta;

  /// The speed the times are made with (null: the route's own times).
  final double? mps;

  /// When the rider is [meters] from the route's start.
  DateTime etaAt(double meters) => _eta(meters);
}

/// Slower than this (walking pace) isn't a speed to plan with.
const double kMinPaceMps = 1.5;

/// The rider's usual speed: the distance over the moving time of the last
/// [count] finished rides of at least 5 km — of [bikeId] if it has any.
double? usualSpeedMps(List<Track> tracks, {String? bikeId, int count = 10}) {
  Iterable<Track> rides = tracks.where(
    (t) =>
        t.endedAt != null &&
        t.deletedAt == null &&
        t.distanceMeters >= 5000 &&
        t.avgSpeedMps >= kMinPaceMps,
  );
  final own = rides.where((t) => t.bikeProfileId == bikeId);
  if (bikeId != null && own.isNotEmpty) rides = own;
  final recent = rides.toList()
    ..sort((a, b) => b.startedAt.compareTo(a.startedAt));
  var meters = 0.0, seconds = 0.0;
  for (final t in recent.take(count)) {
    meters += t.distanceMeters;
    seconds += t.distanceMeters / t.avgSpeedMps;
  }
  return seconds <= 0 ? null : meters / seconds;
}

/// The weather where the rider will be, at a stop ahead.
class StopWeather {
  const StopWeather({
    required this.stop,
    required this.aheadMeters,
    required this.eta,
    this.weather,
  });

  final RouteWeatherStop stop;

  /// From the rider's place on the route (0: here).
  final double aheadMeters;
  final DateTime eta;

  /// Null where the forecast doesn't reach (or isn't there yet).
  final WeatherAt? weather;

  /// Into the face (positive) or from behind (negative), along the route.
  double? get headwindKmh => weather?.headwindKmh(stop.bearingDegrees);
}

/// The weather ahead of [fromMeters]: here (the nearest stop's forecast), then
/// every stop further along. [forecasts] are [stops]' (same order; null =
/// none yet).
List<StopWeather> routeWeatherAhead({
  required List<RouteWeatherStop> stops,
  required List<HourlyForecast?> forecasts,
  required double fromMeters,
  required RoutePace pace,
}) {
  if (stops.isEmpty) return const [];
  assert(forecasts.length == stops.length);
  var nearest = 0;
  for (var i = 1; i < stops.length; i++) {
    if ((stops[i].distanceMeters - fromMeters).abs() <
        (stops[nearest].distanceMeters - fromMeters).abs()) {
      nearest = i;
    }
  }
  StopWeather at(int i, double meters) {
    final eta = pace.etaAt(meters);
    return StopWeather(
      stop: stops[i],
      aheadMeters: math.max(0, meters - fromMeters),
      eta: eta,
      weather: forecasts[i]?.at(eta),
    );
  }

  // A stop closer than a quarter spacing ahead is "here" already.
  final spacing = stops.length < 2
      ? kRouteWeatherSpacingMeters
      : stops[1].distanceMeters - stops[0].distanceMeters;
  return [
    at(nearest, fromMeters),
    for (var i = 0; i < stops.length; i++)
      if (stops[i].distanceMeters > fromMeters + spacing / 4)
        at(i, stops[i].distanceMeters),
  ];
}

/// What the WEATHER tile says in one line.
class RouteWeatherSummary {
  const RouteWeatherSummary._({
    required this.wetNow,
    this.firstWet,
    this.dryAgain,
    this.minC,
    this.maxC,
    this.meanHeadwindKmh,
  });

  factory RouteWeatherSummary.of(List<StopWeather> ahead) {
    final known = [
      for (final s in ahead)
        if (s.weather != null) s,
    ];
    if (known.isEmpty) return const RouteWeatherSummary._(wetNow: false);
    final wetNow = ahead.first.weather?.wet ?? false;
    StopWeather? firstWet, dryAgain;
    if (wetNow) {
      dryAgain = known.skip(1).where((s) => !s.weather!.wet).firstOrNull;
    } else {
      firstWet = known.where((s) => s.weather!.wet).firstOrNull;
    }
    final temps = [for (final s in known) s.weather!.temperatureC];
    final winds = [for (final s in known) s.headwindKmh!];
    return RouteWeatherSummary._(
      wetNow: wetNow,
      firstWet: firstWet,
      dryAgain: dryAgain,
      minC: temps.reduce(math.min),
      maxC: temps.reduce(math.max),
      meanHeadwindKmh: winds.reduce((a, b) => a + b) / winds.length,
    );
  }

  /// Raining (or snowing) where the rider is now.
  final bool wetNow;

  /// While dry here: the first stop ahead where it's wet.
  final StopWeather? firstWet;

  /// While wet here: the first stop ahead where it's dry.
  final StopWeather? dryAgain;

  /// The temperatures along the way; null without a forecast.
  final double? minC;
  final double? maxC;

  /// The wind along the route on average: positive against the rider.
  final double? meanHeadwindKmh;

  bool get known => minC != null;
}
