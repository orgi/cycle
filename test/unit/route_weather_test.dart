import 'dart:math' as math;

import 'package:cycle/core/db/database.dart';
import 'package:cycle/core/weather/hourly_forecast.dart';
import 'package:cycle/core/weather/open_meteo.dart';
import 'package:cycle/features/routing/domain/follow_route.dart';
import 'package:cycle/features/routing/domain/route_navigator.dart';
import 'package:cycle/features/weather/application/route_weather_providers.dart';
import 'package:cycle/features/weather/domain/route_weather.dart';
import 'package:flutter_test/flutter_test.dart';

/// A straight route eastwards along 48° N, a point every km; heights rising
/// 10 m a km; with [kmh], timed at that pace.
FollowRoute east(int km, {double? kmh}) {
  final degPerKm = 1000 / (111320 * math.cos(48 * math.pi / 180));
  return FollowRoute(
    name: 'East',
    points: [
      for (var i = 0; i <= km; i++)
        RoutePoint(
          latitude: 48,
          longitude: 11 + i * degPerKm,
          distanceFromStartMeters: i * 1000.0,
          elevationMeters: 500 + i * 10.0,
          timeFromStart: kmh == null
              ? null
              : Duration(milliseconds: (i * 3600000 / kmh).round()),
        ),
    ],
  );
}

final start = DateTime.utc(2026, 12, 11, 10);

/// The same weather at every hour from an hour before [start], except where
/// [rainHours] (hours after start that end the rainy hour) say rain.
HourlyForecast steady({
  Set<int> rainHours = const {},
  bool snow = false,
  double windFrom = 90,
  double windKmh = 10,
  double temperature = 5,
  int hours = 4,
}) {
  final times = [
    for (var h = -1; h <= hours; h++) start.add(Duration(hours: h)),
  ];
  return HourlyForecast(
    times: times,
    temperatureC: [for (var h = -1; h <= hours; h++) temperature + h],
    precipitationMm: [
      for (var h = -1; h <= hours; h++) rainHours.contains(h) ? 1.2 : 0,
    ],
    snowfallCm: [
      for (var h = -1; h <= hours; h++) snow && rainHours.contains(h) ? 0.8 : 0,
    ],
    probabilityPercent: [
      for (var h = -1; h <= hours; h++) rainHours.contains(h) ? 80 : 5,
    ],
    weatherCode: [
      for (var h = -1; h <= hours; h++) rainHours.contains(h) ? 63 : 2,
    ],
    windKmh: List.filled(times.length, windKmh),
    windFromDegrees: List.filled(times.length, windFrom),
  );
}

Track ride(
  int id, {
  required double km,
  required double kmh,
  String? bike,
  bool finished = true,
  bool deleted = false,
}) => Track(
  id: id,
  name: 'Ride',
  startedAt: start.subtract(Duration(days: 100 - id)),
  endedAt: finished ? start : null,
  distanceMeters: km * 1000,
  durationSeconds: (km / kmh * 3600).round(),
  avgSpeedMps: kmh / 3.6,
  maxSpeedMps: kmh / 3.6 + 5,
  bikeProfileId: bike,
  deletedAt: deleted ? start : null,
  pointsPurged: false,
);

void main() {
  group('stops', () {
    List<double> at(FollowRoute r) => [
      for (final s in routeWeatherStops(r)) s.distanceMeters,
    ];

    test('every 5 km, and the end', () {
      expect(at(east(23)), [0, 5000, 10000, 15000, 20000, 23000]);
      // An end close after the last stop takes its place.
      expect(at(east(21)), [0, 5000, 10000, 15000, 21000]);
      expect(at(east(3)), [0, 3000]);
    });

    test('a long route: at most 40, spread evenly', () {
      final d = at(east(400));
      expect(d, hasLength(kRouteWeatherMaxStops));
      expect(d.last, 400000);
      expect(d[1], closeTo(400000 / 39, 1e-6));
    });

    test('direction, height and what is sent', () {
      final stops = routeWeatherStops(east(23));
      expect(stops.first.bearingDegrees, closeTo(90, 0.5));
      expect(stops[2].elevationMeters, closeTo(600, 1e-9));
      final p = stops[2].point;
      expect(
        ((p.latitude / WeatherPoint.gridDegrees) % 1).abs(),
        anyOf(lessThan(1e-6), greaterThan(1 - 1e-6)),
      );
      expect(p.elevationMeters, 600);
      expect(stops[2].longitude, greaterThan(stops[1].longitude));
    });
  });

  group('arrival times', () {
    test("this ride's average first", () {
      final pace = RoutePace.of(
        route: east(30, kmh: 30),
        fromMeters: 5000,
        start: start,
        rideAvgMps: 5,
        usualMps: 7,
      );
      expect(pace.source, RoutePaceSource.ride);
      expect(pace.mps, 5);
      expect(pace.etaAt(14000), start.add(const Duration(minutes: 30)));
      // Behind the rider: now.
      expect(pace.etaAt(1000), start);
    });

    test("then the route's own times (from where the rider is)", () {
      final pace = RoutePace.of(
        route: east(30, kmh: 20),
        fromMeters: 5000,
        start: start,
        rideAvgMps: 1, // walking pace: not a speed to plan with
        usualMps: 7,
      );
      expect(pace.source, RoutePaceSource.route);
      expect(pace.mps, isNull);
      expect(pace.etaAt(15000), start.add(const Duration(minutes: 30)));
      expect(
        pace.etaAt(15500),
        start.add(const Duration(minutes: 31, seconds: 30)),
      );
    });

    test('then the usual speed, then 25 km/h', () {
      final usual = RoutePace.of(
        route: east(30),
        fromMeters: 0,
        start: start,
        usualMps: 6,
      );
      expect(usual.source, RoutePaceSource.usual);
      expect(usual.etaAt(3600), start.add(const Duration(minutes: 10)));
      final assumed = RoutePace.of(
        route: east(30),
        fromMeters: 0,
        start: start,
      );
      expect(assumed.source, RoutePaceSource.assumed);
      expect(assumed.etaAt(25000), start.add(const Duration(hours: 1)));
    });

    test('the usual speed: recent finished rides, of this bike if any', () {
      expect(usualSpeedMps(const []), isNull);
      final rides = [
        ride(1, km: 30, kmh: 20, bike: 'a'),
        ride(2, km: 60, kmh: 30, bike: 'a'),
        ride(3, km: 40, kmh: 15, bike: 'b'),
        ride(4, km: 3, kmh: 40, bike: 'a'), // too short
        ride(5, km: 50, kmh: 40, bike: 'a', finished: false),
        ride(6, km: 50, kmh: 40, bike: 'a', deleted: true),
      ];
      // 90 km in 1.5 + 2 h.
      expect(usualSpeedMps(rides, bikeId: 'a')! * 3.6, closeTo(90 / 3.5, 1e-9));
      expect(usualSpeedMps(rides, bikeId: 'b')! * 3.6, closeTo(15, 1e-9));
      // A bike without rides: everyone's.
      expect(
        usualSpeedMps(rides, bikeId: 'c')! * 3.6,
        closeTo(130 / (1.5 + 2 + 40 / 15), 1e-9),
      );
      // Only the last ten.
      final many = [
        ride(1, km: 10, kmh: 10),
        for (var i = 2; i <= 11; i++) ride(i, km: 10, kmh: 20),
      ];
      expect(usualSpeedMps(many)! * 3.6, closeTo(20, 1e-9));
    });
  });

  group('the weather ahead', () {
    final stops = routeWeatherStops(east(23));
    RoutePace pace(double from) => RoutePace.of(
      route: east(23),
      fromMeters: from,
      start: start,
      usualMps: 5, // 18 km/h
    );

    test('here, then each stop further along, at its time', () {
      final ahead = routeWeatherAhead(
        stops: stops,
        forecasts: List.filled(stops.length, steady()),
        fromMeters: 7000,
        pace: pace(7000),
      );
      // Here: the nearest stop's forecast (5 km), now.
      expect(ahead.first.stop.distanceMeters, 5000);
      expect(ahead.first.aheadMeters, 0);
      expect(ahead.first.eta, start);
      expect(
        [for (final s in ahead.skip(1)) s.stop.distanceMeters],
        [10000, 15000, 20000, 23000],
      );
      expect(ahead[1].aheadMeters, 3000);
      expect(ahead[1].eta, start.add(const Duration(minutes: 10)));
      // 5 °C at the start, a degree more an hour.
      expect(ahead[1].weather!.temperatureC, closeTo(5 + 10 / 60, 1e-9));
      // Wind from the east, riding east: all against.
      expect(ahead[1].headwindKmh, closeTo(10, 1e-6));

      // Just short of a stop: it is "here", not also ahead.
      final near = routeWeatherAhead(
        stops: stops,
        forecasts: List.filled(stops.length, steady()),
        fromMeters: 9000,
        pace: pace(9000),
      );
      expect(near.first.stop.distanceMeters, 10000);
      expect(
        [for (final s in near.skip(1)) s.stop.distanceMeters],
        [15000, 20000, 23000],
      );
    });

    test('dry, rain ahead, rain now — and snow', () {
      RouteWeatherSummary sum(HourlyForecast f) => RouteWeatherSummary.of(
        routeWeatherAhead(
          stops: stops,
          forecasts: List.filled(stops.length, f),
          fromMeters: 0,
          pace: pace(0),
        ),
      );
      final dry = sum(steady());
      expect(dry.known, isTrue);
      expect(dry.wetNow, isFalse);
      expect(dry.firstWet, isNull);
      expect(dry.minC, closeTo(5, 1e-9));
      expect(dry.maxC, closeTo(5 + 23 / 18, 1e-6));
      expect(dry.meanHeadwindKmh, closeTo(10, 1e-6));

      // Rain from an hour on: 20 km is at 66.7 min.
      final later = sum(steady(rainHours: {2}));
      expect(later.firstWet!.stop.distanceMeters, 20000);
      expect(later.firstWet!.weather!.snowy, isFalse);

      final now = sum(steady(rainHours: {0, 1}, snow: true));
      expect(now.wetNow, isTrue);
      expect(now.dryAgain!.stop.distanceMeters, 20000);
      expect(now.firstWet, isNull);

      final tailwind = sum(steady(windFrom: 270));
      expect(tailwind.meanHeadwindKmh, closeTo(-10, 1e-6));
    });

    test('no forecast (yet, or that far): nothing to say', () {
      final none = routeWeatherAhead(
        stops: stops,
        forecasts: List.filled(stops.length, null),
        fromMeters: 0,
        pace: pace(0),
      );
      expect(none, hasLength(stops.length));
      expect(none.every((s) => s.weather == null), isTrue);
      expect(RouteWeatherSummary.of(none).known, isFalse);
      // Leaving tomorrow: beyond a 4-hour forecast.
      final tomorrow = routeWeatherAhead(
        stops: stops,
        forecasts: List.filled(stops.length, steady()),
        fromMeters: 0,
        pace: RoutePace.of(
          route: east(23),
          fromMeters: 0,
          start: start.add(const Duration(days: 1)),
        ),
      );
      expect(tomorrow.every((s) => s.weather == null), isTrue);
    });
  });

  group('where the weather is told from', () {
    RouteProgress at(
      double traveled, {
      double cross = 10,
      double total = 50000,
    }) => RouteProgress(
      nearestSegmentIndex: 0,
      crossTrackMeters: cross,
      traveledMeters: traveled,
      remainingMeters: total - traveled,
      offRoute: cross > 30,
    );

    test('riding: the place on the route', () {
      expect(routeWeatherFromMeters(at(12000), recording: true), 12000);
      expect(
        routeWeatherFromMeters(at(12000, cross: 900), recording: true),
        12000,
      );
      expect(routeWeatherFromMeters(null, recording: true), 0);
    });

    test('not riding: the start, unless part-way along it', () {
      expect(routeWeatherFromMeters(null, recording: false), 0);
      expect(routeWeatherFromMeters(at(12000), recording: false), 12000);
      // Away from the route: from its start.
      expect(
        routeWeatherFromMeters(at(12000, cross: 900), recording: false),
        0,
      );
      // At a loop's start, which is also its end.
      expect(routeWeatherFromMeters(at(49800), recording: false), 0);
      expect(routeWeatherFromMeters(at(200), recording: false), 0);
    });
  });
}
