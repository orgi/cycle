import 'dart:convert';
import 'dart:io';

import 'package:cycle/core/weather/open_meteo.dart';
import 'package:cycle/core/weather/precip_grid.dart';
import 'package:cycle/core/weather/precip_type.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// A real answer (Munich, 2026-12-10 07:15 UTC).
const _answer = '{"latitude":48.12743,"longitude":11.576928,'
    '"generationtime_ms":0.028,"utc_offset_seconds":0,"timezone":"GMT",'
    '"timezone_abbreviation":"GMT","elevation":520.0,'
    '"current_units":{"time":"unixtime","interval":"seconds",'
    '"temperature_2m":"°C"},'
    '"current":{"time":1796886900,"interval":900,"temperature_2m":4.6}}';

void main() {
  group('WeatherPoint', () {
    test('snaps the position to the ~2 km grid and the height to 10 m', () {
      final p = WeatherPoint.near(48.13721, 11.57549, elevationMeters: 523.4);
      expect(p.latitude, 48.14);
      expect(p.longitude, 11.58);
      expect(p.elevationMeters, 520);
      final south = WeatherPoint.near(-33.8688, 151.2093);
      expect(south.latitude, -33.86);
      expect(south.longitude, 151.2);
      expect(south.elevationMeters, isNull);
      expect(
          WeatherPoint.near(1, 2, elevationMeters: double.nan).elevationMeters,
          isNull);
    });

    test('a cell is the snapped position; the height is not part of it', () {
      final a = WeatherPoint.near(48.131, 11.571, elevationMeters: 500);
      final b = WeatherPoint.near(48.139, 11.589, elevationMeters: 900);
      final c = WeatherPoint.near(48.151, 11.571, elevationMeters: 500);
      expect(a.sameCell(b), isTrue);
      expect(a == b, isFalse);
      expect(a.sameCell(c), isFalse);
    });
  });

  test('asks only for the snapped position and height', () {
    final client = OpenMeteoClient(client: MockClient((_) async => throw 0));
    final uri = client.currentUri(
        WeatherPoint.near(48.13721, 11.57549, elevationMeters: 523.4));
    expect(uri.host, 'api.open-meteo.com');
    expect(uri.path, '/v1/forecast');
    expect(uri.queryParameters, {
      'latitude': '48.14',
      'longitude': '11.58',
      'elevation': '520',
      'current':
          'temperature_2m,wind_speed_10m,wind_direction_10m,wind_gusts_10m',
      'timeformat': 'unixtime',
      'timezone': 'GMT',
    });
    expect(uri.toString(), isNot(contains('48.137')));
    // Without a height, Open-Meteo uses the terrain's.
    expect(
        client
            .currentUri(WeatherPoint.near(48.13721, 11.57549))
            .queryParameters
            .containsKey('elevation'),
        isFalse);
  });

  test('reads the current temperature and its time', () async {
    final requests = <Uri>[];
    // The body has "°C": UTF-8, as Open-Meteo sends it.
    final real = OpenMeteoClient(
        client: MockClient((r) async {
      requests.add(r.url);
      return http.Response(_answer, 200,
          headers: {'content-type': 'application/json; charset=utf-8'});
    }));
    final point = WeatherPoint.near(48.14, 11.58, elevationMeters: 520);
    final w = await real.current(point);
    expect(w.temperatureC, 4.6);
    expect(w.time, DateTime.utc(2026, 12, 10, 7, 15));
    expect(requests.single, real.currentUri(point));
  });

  group('no usable answer: WeatherUnavailable', () {
    Future<Object?> failureOf(http.Client c) async {
      try {
        await OpenMeteoClient(client: c).current(WeatherPoint.near(48, 11));
        return null;
      } catch (e) {
        return e;
      }
    }

    test('an HTTP error', () async {
      final e = await failureOf(MockClient((_) async => http.Response(
          '{"error":true,"reason":"Latitude must be in range"}', 400)));
      expect(e, isA<WeatherUnavailable>());
      expect((e as WeatherUnavailable).reason, 'HTTP 400');
      expect(
          await failureOf(MockClient((_) async => http.Response('', 503))),
          isA<WeatherUnavailable>());
    });

    test('no connection', () async {
      expect(
          await failureOf(
              MockClient((_) async => throw const SocketException('down'))),
          isA<WeatherUnavailable>());
      expect(
          await failureOf(
              MockClient((_) async => throw http.ClientException('reset'))),
          isA<WeatherUnavailable>());
    });

    test('an answer that isn\'t what was asked for', () {
      for (final body in [
        'not json',
        '{}',
        '{"current":{"time":1796886900}}',
        '{"current_units":{"temperature_2m":"°F"},'
            '"current":{"time":1796886900,"temperature_2m":40.3}}',
      ]) {
        expect(() => parseCurrentWeather(body),
            throwsA(isA<WeatherUnavailable>()),
            reason: body);
      }
    });
  });

  group('rain or snow at grid points', () {
    const points = [PrecipPoint(940, 216), PrecipPoint(945, 228)];

    test('one request for all points: only the points, no height', () {
      final uri =
          OpenMeteoClient(client: MockClient((_) async => throw 0))
              .precipUri(points);
      expect(uri.queryParameters['latitude'], '47.00,47.25');
      expect(uri.queryParameters['longitude'], '10.80,11.40');
      expect(uri.queryParameters['current'],
          'temperature_2m,dew_point_2m,rain,showers,snowfall,weather_code');
      expect(uri.queryParameters.containsKey('elevation'), isFalse);
      // Six variables: one call each (more than 10 count more).
      expect(uri.queryParameters['current']!.split(','), hasLength(6));
    });

    test("reads a real answer: a list, one entry per point, in order",
        () async {
      final body = File('test/fixtures/open_meteo/precip_two_points.json')
          .readAsBytesSync();
      Uri? asked;
      final client = OpenMeteoClient(
        client: MockClient((r) async {
          asked = r.url;
          return http.Response.bytes(body, 200);
        }),
      );
      final samples = await client.precipSamples(points);
      expect(asked!.queryParameters['latitude'], '47.00,47.25');
      expect(samples, hasLength(2));
      // 3022 m: -14.9 °C, dry; Innsbruck: 0.5 °C, dew point -3.3 °C.
      expect(samples[0].temperatureC, -14.9);
      expect(samples[0].weatherCode, 77);
      expect(samples[1].temperatureC, 0.5);
      expect(samples[1].dewPointC, -3.3);
      expect(samples[1].rainMm, 0);
      expect(samples[1].snowfallCm, 0);
      // Where the radar sees something: snow at both (wet bulb -0.8 °C).
      expect(classifyPrecip(samples[1]), PrecipType.snow);
      expect(await client.precipSamples(const []), isEmpty);
    });

    test('rain and showers add up; one point answers with an object', () {
      const one = '{"current_units":{"temperature_2m":"°C","rain":"mm",'
          '"showers":"mm","snowfall":"cm","dew_point_2m":"°C"},'
          '"current":{"time":1796990400,"temperature_2m":4.0,'
          '"dew_point_2m":2.5,"rain":0.1,"showers":0.2,"snowfall":0.0,'
          '"weather_code":61}}';
      final s = parsePrecipSamples(one, 1).single;
      expect(s.rainMm, closeTo(0.3, 1e-9));
      expect(classifyPrecip(s), PrecipType.rain);
    });

    test('an answer that does not fit: WeatherUnavailable', () {
      const entry = '{"current":{"temperature_2m":1,"dew_point_2m":0,'
          '"rain":0,"showers":0,"snowfall":0}}';
      expect(() => parsePrecipSamples('[$entry]', 2),
          throwsA(isA<WeatherUnavailable>()));
      expect(() => parsePrecipSamples('{"error":true}', 1),
          throwsA(isA<WeatherUnavailable>()));
      expect(
        () => parsePrecipSamples(
          '[{"current_units":{"snowfall":"inch"},"current":'
          '{"temperature_2m":1,"dew_point_2m":0,"snowfall":1}}]',
          1,
        ),
        throwsA(isA<WeatherUnavailable>()),
      );
    });
  });

  group('the hourly forecast along a route', () {
    final client = OpenMeteoClient(client: MockClient((_) async => throw 1));

    test('one request for all points, with heights only if all have one', () {
      final uri = client.forecastUri([
        WeatherPoint.near(47.26, 11.40, elevationMeters: 583),
        WeatherPoint.near(48.13, 11.58, elevationMeters: 524),
      ], hours: 48);
      final q = uri.queryParameters;
      expect(uri.host, 'api.open-meteo.com');
      expect(q['latitude'], '47.26,48.14');
      expect(q['longitude'], '11.40,11.58');
      expect(q['elevation'], '580,520');
      expect(q['hourly'], OpenMeteoClient.forecastVariables);
      expect(OpenMeteoClient.forecastVariables.split(','), hasLength(7));
      expect(q['past_hours'], '1');
      expect(q['forecast_hours'], '48');
      expect(q['timeformat'], 'unixtime');
      final without = client.forecastUri([
        WeatherPoint.near(47.26, 11.40, elevationMeters: 583),
        WeatherPoint.near(48.13, 11.58),
      ], hours: 48);
      expect(without.queryParameters.containsKey('elevation'), isFalse);
    });

    test('reads a real two-point answer', () {
      final body = utf8.decode(
        File('test/fixtures/open_meteo/route_two_points.json')
            .readAsBytesSync(),
      );
      final f = parseHourlyForecasts(body, 2);
      expect(f, hasLength(2));
      final munich = f[1];
      expect(munich.times, hasLength(4));
      expect(munich.times.first,
          DateTime.fromMillisecondsSinceEpoch(1797012000000, isUtc: true));
      expect(munich.temperatureC.first, 2.4);
      expect(munich.probabilityPercent, [30, 83, 78, 50]);
      expect(munich.weatherCode.last, 71);
      expect(munich.windKmh.first, 18.2);
      expect(munich.windFromDegrees.first, 252);
      // Half past the first hour: the hour ending at the second entry.
      final w = munich.at(munich.times.first.add(const Duration(minutes: 30)))!;
      expect(w.precipitationMm, 0.1);
      expect(w.probabilityPercent, 83);
      expect(w.temperatureC, closeTo(2.3, 1e-9));
    });

    test('a single point answers with one object', () {
      final body = jsonEncode(
        (jsonDecode(utf8.decode(
          File('test/fixtures/open_meteo/route_two_points.json')
              .readAsBytesSync(),
        )) as List).first,
      );
      expect(parseHourlyForecasts(body, 1), hasLength(1));
    });

    test('anything unexpected is "unavailable", not a wrong forecast', () {
      final body = utf8.decode(
        File('test/fixtures/open_meteo/route_two_points.json')
            .readAsBytesSync(),
      );
      expect(() => parseHourlyForecasts(body, 3),
          throwsA(isA<WeatherUnavailable>()));
      expect(() => parseHourlyForecasts(body.replaceAll('km/h', 'mp/h'), 2),
          throwsA(isA<WeatherUnavailable>()));
      expect(() => parseHourlyForecasts('{"error":true}', 1),
          throwsA(isA<WeatherUnavailable>()));
      expect(
        () => parseHourlyForecasts(
            body.replaceFirst('"temperature_2m":[0.8,1.0,0.5,0.1]',
                '"temperature_2m":[0.8]'),
            2),
        throwsA(isA<WeatherUnavailable>()),
      );
    });

    test('gaps beyond the horizon are null, and read as no weather', () {
      final body = utf8.decode(
        File('test/fixtures/open_meteo/route_two_points.json')
            .readAsBytesSync(),
      ).replaceFirst('"temperature_2m":[0.8,1.0,0.5,0.1]',
          '"temperature_2m":[0.8,1.0,null,null]');
      final f = parseHourlyForecasts(body, 2).first;
      expect(f.temperatureC, [0.8, 1.0, null, null]);
      expect(f.at(f.times[0].add(const Duration(minutes: 30))), isNotNull);
      expect(f.at(f.times[2].add(const Duration(minutes: 30))), isNull);
    });

    test('asks once and reads the answer', () async {
      final asked = <Uri>[];
      final body = File('test/fixtures/open_meteo/route_two_points.json')
          .readAsBytesSync();
      final c = OpenMeteoClient(client: MockClient((r) async {
        asked.add(r.url);
        return http.Response.bytes(body, 200);
      }));
      final f = await c.hourlyForecasts([
        WeatherPoint.near(47.26, 11.40),
        WeatherPoint.near(48.13, 11.58),
      ], hours: 3);
      expect(f, hasLength(2));
      expect(asked, hasLength(1));
      expect(await c.hourlyForecasts(const [], hours: 3), isEmpty);
      expect(asked, hasLength(1));
    });
  });

  group('the wind with the temperature', () {
    test('a real answer: the wind, from where, its gusts', () {
      final body = utf8.decode(
          File('test/fixtures/open_meteo/current_wind.json').readAsBytesSync());
      final w = parseCurrentWeather(body);
      expect(w.temperatureC, 2.1);
      expect(w.windKmh, 20.6);
      expect(w.windFromDegrees, 266);
      expect(w.gustKmh, 46.1);
    });

    test('without wind in the answer: no wind, the temperature still', () {
      final w = parseCurrentWeather(_answer);
      expect(w.temperatureC, 4.6);
      expect(w.windKmh, isNull);
      expect(w.windFromDegrees, isNull);
    });

    test('wind in other units is unavailable, not wrong', () {
      final body = utf8.decode(
          File('test/fixtures/open_meteo/current_wind.json').readAsBytesSync());
      expect(
          () => parseCurrentWeather(
              body.replaceFirst('"wind_speed_10m":"km/h"', '"wind_speed_10m":"mp/h"')),
          throwsA(isA<WeatherUnavailable>()));
    });
  });
}
