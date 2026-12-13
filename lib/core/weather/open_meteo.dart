import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import 'hourly_forecast.dart';
import 'precip_grid.dart';
import 'precip_type.dart';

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
  const CurrentWeather({
    required this.time,
    required this.temperatureC,
    this.windKmh,
    this.windFromDegrees,
    this.gustKmh,
  });

  /// The moment the values are valid for (Open-Meteo's 15-minute steps).
  final DateTime time;

  /// Air temperature 2 m above ground, °C.
  final double temperatureC;

  /// Wind 10 m above ground (less near the ground); null if not in the
  /// answer.
  final double? windKmh;

  /// Where the wind comes from, degrees clockwise from north.
  final double? windFromDegrees;

  /// The strongest gusts.
  final double? gustKmh;
}

/// No weather now: no connection, the server failing, or an answer that
/// can't be read. Worth trying again later.
class WeatherUnavailable implements Exception {
  const WeatherUnavailable(this.reason, {this.rejected = false});
  final String reason;

  /// Open-Meteo refused the request itself (HTTP 400: e.g. a date it has no
  /// data for) — asking again won't help, unlike a lost connection.
  final bool rejected;

  @override
  String toString() => 'WeatherUnavailable: $reason';
}

/// Open-Meteo's forecast API (free for non-commercial apps, no key, data
/// CC BY 4.0 — see https://open-meteo.com/en/terms). Germany gets DWD's
/// ICON-D2 at 15-minute steps.
class OpenMeteoClient {
  OpenMeteoClient({http.Client? client, Uri? base, Uri? pastBase})
    : _client = client ?? http.Client(),
      _base = base ?? defaultBase,
      _pastBase = pastBase ?? defaultPastBase;

  static final Uri defaultBase = Uri.parse(
    'https://api.open-meteo.com/v1/forecast',
  );

  /// The Historical Forecast API: the same models' archived hours, from 2021
  /// up to the last few hours (checked 2026-12) — for a ride's weather.
  static final Uri defaultPastBase = Uri.parse(
    'https://historical-forecast-api.open-meteo.com/v1/forecast',
  );

  final http.Client _client;
  final Uri _base;
  final Uri _pastBase;

  static const _timeout = Duration(seconds: 15);

  /// The request for the current temperature at [point].
  Uri currentUri(WeatherPoint point) => _base.replace(
    queryParameters: {
      'latitude': point.latitude.toStringAsFixed(2),
      'longitude': point.longitude.toStringAsFixed(2),
      if (point.elevationMeters != null)
        'elevation': point.elevationMeters!.round().toString(),
      'current': currentVariables,
      'timeformat': 'unixtime',
      'timezone': 'GMT',
    },
  );

  /// What TEMP and WIND show — one call (≤ 10 variables).
  static const currentVariables =
      'temperature_2m,wind_speed_10m,wind_direction_10m,wind_gusts_10m';

  /// Throws [WeatherUnavailable] when there's no usable answer.
  Future<CurrentWeather> current(WeatherPoint point) async =>
      parseCurrentWeather(await _get(currentUri(point)));

  /// The request for what's falling now at [points] — one request for all
  /// of them; Open-Meteo answers with a list, one entry per point, in order.
  /// Only the points are sent (no height: the terrain's of each point).
  Uri precipUri(List<PrecipPoint> points) => _base.replace(
    queryParameters: {
      'latitude': points.map((p) => p.latitudeText).join(','),
      'longitude': points.map((p) => p.longitudeText).join(','),
      'current':
          'temperature_2m,dew_point_2m,rain,showers,snowfall,weather_code',
      'timeformat': 'unixtime',
      'timezone': 'GMT',
    },
  );

  /// The current weather at [points], in the same order, as far as the
  /// precipitation's type needs it. Throws [WeatherUnavailable] when there's
  /// no usable answer.
  Future<List<PrecipSample>> precipSamples(List<PrecipPoint> points) async {
    if (points.isEmpty) return const [];
    return parsePrecipSamples(await _get(precipUri(points)), points.length);
  }

  /// The request for the hourly forecast at [points] (one request, a list
  /// answer in order): from the hour before now for [hours] hours. With the
  /// points' heights only if every point has one (the lists must match).
  Uri forecastUri(List<WeatherPoint> points, {required int hours}) {
    final heights = points.every((p) => p.elevationMeters != null);
    return _base.replace(
      queryParameters: {
        'latitude': points.map((p) => p.latitude.toStringAsFixed(2)).join(','),
        'longitude':
            points.map((p) => p.longitude.toStringAsFixed(2)).join(','),
        if (heights)
          'elevation':
              points.map((p) => p.elevationMeters!.round().toString()).join(','),
        'hourly': forecastVariables,
        'past_hours': '1',
        'forecast_hours': '$hours',
        'timeformat': 'unixtime',
        'timezone': 'GMT',
      },
    );
  }

  /// 7 variables (more than 10 would count as more than one call).
  static const forecastVariables =
      'temperature_2m,precipitation,precipitation_probability,snowfall,'
      'weather_code,wind_speed_10m,wind_direction_10m';

  /// The hourly forecasts at [points], in the same order. Throws
  /// [WeatherUnavailable] when there's no usable answer.
  Future<List<HourlyForecast>> hourlyForecasts(
    List<WeatherPoint> points, {
    required int hours,
  }) async {
    if (points.isEmpty) return const [];
    return parseHourlyForecasts(
      await _get(forecastUri(points, hours: hours)),
      points.length,
    );
  }

  /// The request for the hourly weather at [points] from [fromHour] to
  /// [toHour] (whole UTC hours, both included) — one request, a list answer
  /// in order. With the points' heights only if every point has one.
  ///
  /// [recent] (the last weeks; the forecast API keeps 92 days) asks the
  /// forecast API, which surely has the last hours; older ones go to the
  /// Historical Forecast API.
  Uri pastUri(
    List<WeatherPoint> points, {
    required DateTime fromHour,
    required DateTime toHour,
    bool recent = false,
  }) {
    final heights = points.every((p) => p.elevationMeters != null);
    String hour(DateTime t) {
      final u = t.toUtc();
      String two(int v) => v.toString().padLeft(2, '0');
      return '${u.year}-${two(u.month)}-${two(u.day)}T${two(u.hour)}:00';
    }

    return (recent ? _base : _pastBase).replace(
      queryParameters: {
        'latitude': points.map((p) => p.latitude.toStringAsFixed(2)).join(','),
        'longitude':
            points.map((p) => p.longitude.toStringAsFixed(2)).join(','),
        if (heights)
          'elevation':
              points.map((p) => p.elevationMeters!.round().toString()).join(','),
        'hourly': pastVariables,
        'start_hour': hour(fromHour),
        'end_hour': hour(toHour),
        'timeformat': 'unixtime',
        'timezone': 'GMT',
      },
    );
  }

  /// 7 variables (more than 10 would count as more than one call).
  static const pastVariables =
      'temperature_2m,precipitation,snowfall,weather_code,wind_speed_10m,'
      'wind_direction_10m,wind_gusts_10m';

  /// The hourly weather at [points] between two whole hours, in the same
  /// order. Throws [WeatherUnavailable] when there's no usable answer.
  Future<List<HourlyForecast>> pastHourly(
    List<WeatherPoint> points, {
    required DateTime fromHour,
    required DateTime toHour,
    bool recent = false,
  }) async {
    if (points.isEmpty) return const [];
    return parseHourlyForecasts(
      await _get(pastUri(points,
          fromHour: fromHour, toHour: toHour, recent: recent)),
      points.length,
    );
  }

  /// The answer's body, read as UTF-8 whatever the headers say ("°C").
  Future<String> _get(Uri uri) async {
    final http.Response response;
    try {
      response = await _client.get(uri).timeout(_timeout);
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
      throw WeatherUnavailable(
        'HTTP ${response.statusCode}',
        rejected: response.statusCode == 400,
      );
    }
    return utf8.decode(response.bodyBytes, allowMalformed: true);
  }
}

/// Reads Open-Meteo's answer to [OpenMeteoClient.precipUri] for [count]
/// points: a list, or one object for a single point. Throws
/// [WeatherUnavailable] for anything unexpected.
List<PrecipSample> parsePrecipSamples(String body, int count) {
  try {
    final json = jsonDecode(body);
    final entries = json is List ? json : [json];
    if (entries.length != count) {
      throw WeatherUnavailable('${entries.length} answers for $count points');
    }
    return [
      for (final e in entries.cast<Map<String, dynamic>>())
        _precipSampleOf(e),
    ];
  } on WeatherUnavailable {
    rethrow;
  } catch (e) {
    throw WeatherUnavailable('unreadable answer ($e)');
  }
}

PrecipSample _precipSampleOf(Map<String, dynamic> entry) {
  final current = entry['current'] as Map<String, dynamic>;
  final units = entry['current_units'] as Map<String, dynamic>?;
  for (final (name, unit) in [
    ('temperature_2m', '°C'),
    ('dew_point_2m', '°C'),
    ('rain', 'mm'),
    ('showers', 'mm'),
    ('snowfall', 'cm'),
  ]) {
    final got = units?[name];
    if (got != null && got != unit) {
      throw WeatherUnavailable('unexpected unit $got for $name');
    }
  }
  double value(String name) => (current[name] as num?)?.toDouble() ?? 0;
  return PrecipSample(
    rainMm: value('rain') + value('showers'),
    snowfallCm: value('snowfall'),
    temperatureC: (current['temperature_2m'] as num).toDouble(),
    dewPointC: (current['dew_point_2m'] as num).toDouble(),
    weatherCode: (current['weather_code'] as num?)?.toInt(),
  );
}

/// Reads Open-Meteo's answer to [OpenMeteoClient.forecastUri] for [count]
/// points: a list, or one object for a single point. Throws
/// [WeatherUnavailable] for anything unexpected.
List<HourlyForecast> parseHourlyForecasts(String body, int count) {
  try {
    final json = jsonDecode(body);
    final entries = json is List ? json : [json];
    if (entries.length != count) {
      throw WeatherUnavailable('${entries.length} answers for $count points');
    }
    return [
      for (final e in entries.cast<Map<String, dynamic>>()) _hourlyOf(e),
    ];
  } on WeatherUnavailable {
    rethrow;
  } catch (e) {
    throw WeatherUnavailable('unreadable answer ($e)');
  }
}

HourlyForecast _hourlyOf(Map<String, dynamic> entry) {
  final hourly = entry['hourly'] as Map<String, dynamic>;
  final units = entry['hourly_units'] as Map<String, dynamic>?;
  for (final (name, unit) in [
    ('temperature_2m', '°C'),
    ('precipitation', 'mm'),
    ('snowfall', 'cm'),
    ('wind_speed_10m', 'km/h'),
    ('wind_gusts_10m', 'km/h'),
  ]) {
    final got = units?[name];
    if (got != null && got != unit) {
      throw WeatherUnavailable('unexpected unit $got for $name');
    }
  }
  final times = [
    for (final t in hourly['time'] as List)
      DateTime.fromMillisecondsSinceEpoch((t as num).toInt() * 1000,
          isUtc: true),
  ];
  List<double?> doubles(String name) {
    final list = hourly[name] as List?;
    if (list == null) return List.filled(times.length, null);
    if (list.length != times.length) {
      throw WeatherUnavailable('$name: ${list.length} for ${times.length}');
    }
    return [for (final v in list) (v as num?)?.toDouble()];
  }

  List<int?> ints(String name) =>
      [for (final v in doubles(name)) v?.round()];
  return HourlyForecast(
    times: times,
    temperatureC: doubles('temperature_2m'),
    precipitationMm: doubles('precipitation'),
    snowfallCm: doubles('snowfall'),
    probabilityPercent: ints('precipitation_probability'),
    weatherCode: ints('weather_code'),
    windKmh: doubles('wind_speed_10m'),
    windFromDegrees: doubles('wind_direction_10m'),
    gustKmh: doubles('wind_gusts_10m'),
  );
}

/// Reads Open-Meteo's answer to [OpenMeteoClient.currentUri]. Throws
/// [WeatherUnavailable] for anything unexpected.
CurrentWeather parseCurrentWeather(String body) {
  try {
    final json = jsonDecode(body) as Map<String, dynamic>;
    final current = json['current'] as Map<String, dynamic>;
    final units = json['current_units'] as Map<String, dynamic>?;
    for (final (name, expected) in [
      ('temperature_2m', '°C'),
      ('wind_speed_10m', 'km/h'),
      ('wind_gusts_10m', 'km/h'),
    ]) {
      final unit = units?[name];
      if (unit != null && unit != expected) {
        throw WeatherUnavailable('unexpected unit $unit');
      }
    }
    final seconds = (current['time'] as num).toInt();
    final temperature = (current['temperature_2m'] as num).toDouble();
    double? optional(String name) => (current[name] as num?)?.toDouble();
    return CurrentWeather(
      time: DateTime.fromMillisecondsSinceEpoch(seconds * 1000, isUtc: true),
      temperatureC: temperature,
      windKmh: optional('wind_speed_10m'),
      windFromDegrees: optional('wind_direction_10m'),
      gustKmh: optional('wind_gusts_10m'),
    );
  } on WeatherUnavailable {
    rethrow;
  } catch (e) {
    throw WeatherUnavailable('unreadable answer ($e)');
  }
}
