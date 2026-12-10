import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

/// Where the weather is asked for: the rider's position snapped to a grid of
/// [gridDegrees] (about 2 km — the weather models' own grid, so nothing is
/// lost) and their height rounded to 10 m. That is all that leaves the phone.
class WeatherPoint {
  const WeatherPoint._(this.latitude, this.longitude, this.elevationMeters);

  /// [elevationMeters] is the height above sea level (the GPS's); without it
  /// Open-Meteo uses the terrain height of the snapped point.
  factory WeatherPoint.near(
    double latitude,
    double longitude, {
    double? elevationMeters,
  }) {
    double snap(double v) => double.parse(
      ((v / gridDegrees).round() * gridDegrees).toStringAsFixed(2),
    );
    return WeatherPoint._(
      snap(latitude),
      snap(longitude),
      elevationMeters == null || !elevationMeters.isFinite
          ? null
          : (elevationMeters / 10).round() * 10.0,
    );
  }

  static const double gridDegrees = 0.02;

  final double latitude;
  final double longitude;
  final double? elevationMeters;

  /// Same grid cell (the height isn't compared).
  bool sameCell(WeatherPoint other) =>
      other.latitude == latitude && other.longitude == longitude;

  @override
  bool operator ==(Object other) =>
      other is WeatherPoint &&
      sameCell(other) &&
      other.elevationMeters == elevationMeters;

  @override
  int get hashCode => Object.hash(latitude, longitude, elevationMeters);

  @override
  String toString() => 'WeatherPoint($latitude, $longitude, $elevationMeters)';
}

/// The current conditions at a [WeatherPoint].
class CurrentWeather {
  const CurrentWeather({required this.time, required this.temperatureC});

  /// The moment the values are valid for (Open-Meteo's 15-minute steps).
  final DateTime time;

  /// Air temperature 2 m above ground, °C.
  final double temperatureC;
}

/// No weather now: no connection, the server failing, or an answer that
/// can't be read. Worth trying again later.
class WeatherUnavailable implements Exception {
  const WeatherUnavailable(this.reason);
  final String reason;

  @override
  String toString() => 'WeatherUnavailable: $reason';
}

/// Open-Meteo's forecast API (free for non-commercial apps, no key, data
/// CC BY 4.0 — see https://open-meteo.com/en/terms). Germany gets DWD's
/// ICON-D2 at 15-minute steps.
class OpenMeteoClient {
  OpenMeteoClient({http.Client? client, Uri? base})
    : _client = client ?? http.Client(),
      _base = base ?? defaultBase;

  static final Uri defaultBase = Uri.parse(
    'https://api.open-meteo.com/v1/forecast',
  );

  final http.Client _client;
  final Uri _base;

  static const _timeout = Duration(seconds: 15);

  /// The request for the current temperature at [point].
  Uri currentUri(WeatherPoint point) => _base.replace(
    queryParameters: {
      'latitude': point.latitude.toStringAsFixed(2),
      'longitude': point.longitude.toStringAsFixed(2),
      if (point.elevationMeters != null)
        'elevation': point.elevationMeters!.round().toString(),
      'current': 'temperature_2m',
      'timeformat': 'unixtime',
      'timezone': 'GMT',
    },
  );

  /// Throws [WeatherUnavailable] when there's no usable answer.
  Future<CurrentWeather> current(WeatherPoint point) async {
    final http.Response response;
    try {
      response = await _client.get(currentUri(point)).timeout(_timeout);
    } on TimeoutException {
      throw const WeatherUnavailable('timeout');
    } on SocketException catch (e) {
      throw WeatherUnavailable('no connection (${e.message})');
    } on HandshakeException catch (e) {
      throw WeatherUnavailable('TLS (${e.message})');
    } on http.ClientException catch (e) {
      throw WeatherUnavailable('no connection (${e.message})');
    }
    if (response.statusCode != 200) {
      throw WeatherUnavailable('HTTP ${response.statusCode}');
    }
    // UTF-8 whatever the headers say ("°C").
    return parseCurrentWeather(utf8.decode(response.bodyBytes,
        allowMalformed: true));
  }
}

/// Reads Open-Meteo's answer to [OpenMeteoClient.currentUri]. Throws
/// [WeatherUnavailable] for anything unexpected.
CurrentWeather parseCurrentWeather(String body) {
  try {
    final json = jsonDecode(body) as Map<String, dynamic>;
    final current = json['current'] as Map<String, dynamic>;
    final units = json['current_units'] as Map<String, dynamic>?;
    final unit = units?['temperature_2m'];
    if (unit != null && unit != '°C') {
      throw WeatherUnavailable('unexpected unit $unit');
    }
    final seconds = (current['time'] as num).toInt();
    final temperature = (current['temperature_2m'] as num).toDouble();
    return CurrentWeather(
      time: DateTime.fromMillisecondsSinceEpoch(seconds * 1000, isUtc: true),
      temperatureC: temperature,
    );
  } on WeatherUnavailable {
    rethrow;
  } catch (e) {
    throw WeatherUnavailable('unreadable answer ($e)');
  }
}
