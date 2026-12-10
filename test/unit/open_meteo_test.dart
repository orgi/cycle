import 'dart:io';

import 'package:cycle/core/weather/open_meteo.dart';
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
      'current': 'temperature_2m',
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
}
