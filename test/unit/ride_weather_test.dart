import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:cycle/core/weather/hourly_forecast.dart';
import 'package:cycle/core/weather/open_meteo.dart';
import 'package:cycle/core/weather/ride_weather.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

final _t0 = DateTime.utc(2026, 12, 12, 8, 20);
// Metres per degree on the haversine's sphere (R = 6371 km), along 48° N.
final _degPerMeter = 1 / (6371000 * math.pi / 180 * math.cos(48 * math.pi / 180));

/// A ride along 48° N from 11° E: [legs] of (metres, m/s) — positive metres
/// east, negative west, 0 metres = standing that many seconds; a point a
/// second.
List<RideSample> ride(List<(double, double)> legs, {double? altitude = 500}) {
  final out = <RideSample>[];
  var lon = 11.0;
  var t = _t0;
  void add() => out.add((
        time: t,
        latitude: 48.0,
        longitude: lon,
        altitude: altitude,
        speedMps: null,
      ));
  add();
  for (final (meters, mps) in legs) {
    if (meters == 0) {
      for (var s = 0; s < mps; s++) {
        t = t.add(const Duration(seconds: 1));
        add();
      }
      continue;
    }
    final steps = (meters.abs() / mps).round();
    for (var s = 0; s < steps; s++) {
      lon += meters.sign * mps * _degPerMeter;
      t = t.add(const Duration(seconds: 1));
      add();
    }
  }
  return out;
}

/// Hourly values from 08:00 for [hours] hours, the same every hour.
HourlyForecast steady({
  double temperature = 10,
  double windKmh = 20,
  double from = 90,
  double precipitation = 0,
  double gust = 30,
  int hours = 4,
}) =>
    HourlyForecast(
      times: [
        for (var h = 0; h < hours; h++) DateTime.utc(2026, 12, 12, 8 + h),
      ],
      temperatureC: List.filled(hours, temperature),
      precipitationMm: List.filled(hours, precipitation),
      snowfallCm: List.filled(hours, 0),
      probabilityPercent: List.filled(hours, null),
      weatherCode: List.filled(hours, 3),
      windKmh: List.filled(hours, windKmh),
      windFromDegrees: List.filled(hours, from),
      gustKmh: List.filled(hours, gust),
    );

RideWeather oneCell(List<RideSample> samples, HourlyForecast f) {
  final places = rideWeatherPlaces(samples);
  return RideWeather(places, [for (final _ in places) f]);
}

void main() {
  group('places', () {
    test('a short ride: its start and its end', () {
      final places = rideWeatherPlaces(ride([(9000, 10)]));
      expect(places.map((p) => p.atMeters.round() ~/ 100),
          [0, 90]); // 0 and 9 km
    });

    test('every 10 km, and the end', () {
      final places = rideWeatherPlaces(ride([(24000, 10)]));
      expect(places.map((p) => (p.atMeters / 1000).round()), [0, 10, 20, 24]);
    });

    test('an end close to the last place takes its spot', () {
      final places = rideWeatherPlaces(ride([(21000, 10)]));
      expect(places.map((p) => (p.atMeters / 1000).round()), [0, 10, 21]);
    });

    test('a long ride spreads at most 12', () {
      final places = rideWeatherPlaces(ride([(200000, 20)]));
      expect(places, hasLength(lessThanOrEqualTo(12)));
      expect(places.first.atMeters, 0);
      expect(places.last.atMeters, closeTo(200000, 50));
    });

    test('snapped to the weather grid with the height to 10 m', () {
      final places = rideWeatherPlaces(ride([(9000, 10)], altitude: 523.4));
      expect(places.first.point, WeatherPoint.near(48, 11, elevationMeters: 520));
      expect(places.first.point.elevationMeters, 520);
    });
  });

  test('hours around the ride', () {
    DateTime at(int h, int m) => DateTime.utc(2026, 12, 12, h, m);
    var r = rideWeatherHours(at(8, 20), at(9, 40));
    expect([r.from, r.to], [at(8, 0), at(10, 0)]);
    r = rideWeatherHours(at(8, 0), at(9, 0));
    expect([r.from, r.to], [at(8, 0), at(9, 0)]);
    r = rideWeatherHours(at(8, 10), at(8, 20));
    expect([r.from, r.to], [at(8, 0), at(9, 0)]);
  });

  test('stored and read back unchanged', () {
    final samples = ride([(24000, 10)]);
    final w = oneCell(samples, steady(temperature: 7.5, from: 300));
    final back = RideWeather.fromJson(
        jsonDecode(jsonEncode(w.toJson())) as Map<String, dynamic>);
    expect(back.places.map((p) => p.point), w.places.map((p) => p.point));
    expect(back.places.map((p) => p.atMeters),
        w.places.map((p) => (p.atMeters * 10).round() / 10));
    final at = back.at(5000, DateTime.utc(2026, 12, 12, 9, 30))!;
    expect(at.temperatureC, 7.5);
    expect(at.windFromDegrees, closeTo(300, 1e-9));
    expect(at.gustKmh, 30);
  });

  test('between two places: blended, the wind as a vector', () {
    final a = RideWeatherPlace(WeatherPoint.near(48, 11), 0);
    final b = RideWeatherPlace(WeatherPoint.near(48, 11.2), 10000);
    final w = RideWeather([a, b], [
      steady(temperature: 4, windKmh: 10, from: 350),
      steady(temperature: 8, windKmh: 10, from: 10),
    ]);
    final mid = w.at(5000, DateTime.utc(2026, 12, 12, 9))!;
    expect(mid.temperatureC, closeTo(6, 1e-9));
    expect(mid.windFromDegrees % 360, anyOf(closeTo(0, 1e-6), closeTo(360, 1e-6)));
    expect(mid.windKmh, closeTo(10, 1e-9));
    // Beyond the last place: the last place's.
    expect(w.at(12000, DateTime.utc(2026, 12, 12, 9))!.temperatureC, 8);
    // Outside the hours: nothing.
    expect(w.at(5000, DateTime.utc(2026, 12, 12, 14)), isNull);
  });

  group('summary', () {
    // 5 km east and back at 25 km/h with 20 km/h from the east.
    final samples = ride([(5000, 25 / 3.6), (-5000, 25 / 3.6)]);

    test('against the wind out, with it back', () {
      final s = RideWeatherSummary.of(samples, oneCell(samples, steady()))!;
      expect(s.headShare, closeTo(0.5, 0.02));
      expect(s.tailShare, closeTo(0.5, 0.02));
      expect(s.sideShare, closeTo(0, 0.02));
      expect(s.avgHeadwindKmh, closeTo(0, 0.5));
      expect(s.avgWindKmh, closeTo(20, 1e-9));
      expect(s.windFromDegrees, closeTo(90, 1e-6));
      expect(s.maxGustKmh, 30);
      expect(s.minTemperatureC, 10);
      expect(s.maxTemperatureC, 10);
    });

    test('only out: all against, its full strength', () {
      final out = ride([(5000, 25 / 3.6)]);
      final s = RideWeatherSummary.of(out, oneCell(out, steady()))!;
      expect(s.headShare, closeTo(1, 0.01));
      expect(s.avgHeadwindKmh, closeTo(20, 0.1));
    });

    test('a north wind is across an east–west ride', () {
      final s =
          RideWeatherSummary.of(samples, oneCell(samples, steady(from: 0)))!;
      expect(s.sideShare, closeTo(1, 0.01));
      expect(s.avgHeadwindKmh!.abs(), lessThan(0.5));
    });

    test('standing still counts for the weather, not for the sides', () {
      final stop = ride([(3000, 25 / 3.6), (0, 300), (3000, 25 / 3.6)]);
      final s = RideWeatherSummary.of(stop, oneCell(stop, steady()))!;
      // ~864 s moving of ~1164 s.
      expect(s.movingSeconds, closeTo(864, 10));
      expect(s.headShare, closeTo(1, 0.01));
    });

    test('rain: the hour\'s amount for the time ridden in it', () {
      final s = RideWeatherSummary.of(
          samples, oneCell(samples, steady(precipitation: 1)))!;
      // 10 km at 25 km/h = 24 min = 0.4 h of 1 mm/h.
      expect(s.precipitationMm, closeTo(0.4, 0.01));
      expect(s.snow, isFalse);
    });

    test('temperature over time, low and high', () {
      final f = HourlyForecast(
        times: [for (var h = 8; h <= 10; h++) DateTime.utc(2026, 12, 12, h)],
        temperatureC: [8, 12, 12],
        precipitationMm: [0, 0, 0],
        snowfallCm: [0, 0, 0],
        probabilityPercent: [null, null, null],
        weatherCode: [3, 3, 3],
        windKmh: [5, 5, 5],
        windFromDegrees: [90, 90, 90],
      );
      final s = RideWeatherSummary.of(samples, oneCell(samples, f))!;
      // 08:20 → 9.33 °C, 08:44 → 10.93 °C.
      expect(s.minTemperatureC, closeTo(9.33, 0.02));
      expect(s.maxTemperatureC, closeTo(10.93, 0.02));
      expect(s.avgTemperatureC, closeTo(10.13, 0.05));
      expect(s.maxGustKmh, isNull);
    });

    test('nothing for a ride outside the hours', () {
      final late = HourlyForecast(
        times: [DateTime.utc(2026, 12, 12, 14), DateTime.utc(2026, 12, 12, 15)],
        temperatureC: [1, 1],
        precipitationMm: [0, 0],
        snowfallCm: [0, 0],
        probabilityPercent: [null, null],
        weatherCode: [3, 3],
        windKmh: [5, 5],
        windFromDegrees: [90, 90],
      );
      expect(RideWeatherSummary.of(samples, oneCell(samples, late)), isNull);
    });
  });

  group('arrows along the ride', () {
    final samples = ride([(5100, 25 / 3.6), (-5100, 25 / 3.6)]);
    final weather = oneCell(samples, steady());

    test('every spacing, against the rider out and pushing back', () {
      final arrows = rideWindArrows(samples, weather, spacingMeters: 1000);
      expect(arrows, hasLength(10));
      for (final a in arrows.take(4)) {
        expect(a.headwindKmh, closeTo(20, 0.1));
      }
      for (final a in arrows.skip(6)) {
        expect(a.headwindKmh, closeTo(-20, 0.1));
      }
      expect(arrows.every((a) => a.windFromDegrees == 90), isTrue);
      expect(arrows.first.longitude, closeTo(11 + 1000 * _degPerMeter, 1e-6));
    });

    test('half the spacing keeps every arrow and adds one between', () {
      String key(RideWindArrow a) =>
          '${a.latitude.toStringAsFixed(7)},${a.longitude.toStringAsFixed(7)}';
      final coarse = rideWindArrows(samples, weather, spacingMeters: 1000);
      final fine = rideWindArrows(samples, weather, spacingMeters: 500);
      expect(fine.map(key).toSet().containsAll(coarse.map(key)), isTrue);
      expect(fine.length, coarse.length * 2);
    });

    test('none where it is calm', () {
      final calm = oneCell(samples, steady(windKmh: 0.5));
      expect(rideWindArrows(samples, calm, spacingMeters: 1000), isEmpty);
    });

  });

  group('request', () {
    final client = OpenMeteoClient();
    final points = [
      WeatherPoint.near(48.14, 11.58, elevationMeters: 520),
      WeatherPoint.near(48.2, 11.7, elevationMeters: 510),
    ];

    test('recent rides from the forecast API, older from the archive', () {
      final from = DateTime.utc(2026, 12, 12, 8), to = DateTime.utc(2026, 12, 12, 11);
      final recent = client.pastUri(points, fromHour: from, toHour: to, recent: true);
      final past = client.pastUri(points, fromHour: from, toHour: to);
      expect(recent.host, 'api.open-meteo.com');
      expect(past.host, 'historical-forecast-api.open-meteo.com');
      for (final u in [recent, past]) {
        final q = u.queryParameters;
        expect(q['latitude'], '48.14,48.20');
        expect(q['longitude'], '11.58,11.70');
        expect(q['elevation'], '520,510');
        expect(q['start_hour'], '2026-12-12T08:00');
        expect(q['end_hour'], '2026-12-12T11:00');
        expect(q['hourly']!.split(','), hasLength(lessThanOrEqualTo(10)));
        expect(q['hourly'], contains('wind_gusts_10m'));
      }
    });

    test('no heights unless every place has one', () {
      final u = client.pastUri(
        [points.first, WeatherPoint.near(48.2, 11.7)],
        fromHour: DateTime.utc(2026, 12, 12, 8),
        toHour: DateTime.utc(2026, 12, 12, 9),
      );
      expect(u.queryParameters.containsKey('elevation'), isFalse);
    });

    test('a real answer: two places with their gusts', () {
      final body =
          File('test/fixtures/open_meteo/past_two_points.json').readAsStringSync();
      final f = parseHourlyForecasts(body, 2);
      expect(f[0].times.first, DateTime.utc(2026, 12, 12, 8));
      final at = f[0].at(DateTime.utc(2026, 12, 12, 8, 30))!;
      expect(at.temperatureC, closeTo(2.05, 1e-9));
      // The gust of the hour ending at 09:00.
      expect(at.gustKmh, 33.8);
      expect(f[1].gustKmh.first, 36.7);
    });

    test('a refused request is told apart from a failing server', () async {
      Future<WeatherUnavailable> failure(int status) async {
        final c = OpenMeteoClient(
            client: MockClient((_) async => http.Response('{}', status)));
        try {
          await c.pastHourly(points,
              fromHour: DateTime.utc(2026, 12, 12, 8),
              toHour: DateTime.utc(2026, 12, 12, 9));
        } on WeatherUnavailable catch (e) {
          return e;
        }
        fail('no error');
      }

      expect((await failure(400)).rejected, isTrue);
      expect((await failure(429)).rejected, isFalse);
      expect((await failure(502)).rejected, isFalse);
    });
  });
}
