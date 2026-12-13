import 'dart:math' as math;

import 'wind.dart';

/// The weather at one moment and place, read from an [HourlyForecast].
class WeatherAt {
  const WeatherAt({
    required this.temperatureC,
    required this.precipitationMm,
    required this.snowfallCm,
    required this.windKmh,
    required this.windFromDegrees,
    this.probabilityPercent,
    this.weatherCode,
    this.gustKmh,
  });

  /// Air temperature 2 m above ground.
  final double temperatureC;

  /// Rain, showers and snow (as water) in the hour around the moment.
  final double precipitationMm;

  /// Fresh snow in that hour.
  final double snowfallCm;

  /// Chance of more than 0.1 mm in that hour (from the models' ensembles);
  /// null where Open-Meteo has none.
  final int? probabilityPercent;

  /// WMO weather code of that hour.
  final int? weatherCode;

  /// Wind 10 m above ground.
  final double windKmh;

  /// Where the wind comes from, degrees clockwise from north.
  final double windFromDegrees;

  /// The strongest gust in that hour; null where it wasn't asked for.
  final double? gustKmh;

  /// Snow rather than rain: the model's snowfall, or a snow code.
  bool get snowy =>
      snowfallCm > 0 ||
      const {71, 73, 75, 77, 85, 86}.contains(weatherCode ?? -1);

  /// Wet enough to mention: the model has precipitation, or it's more likely
  /// than not.
  bool get wet => precipitationMm >= 0.1 || (probabilityPercent ?? 0) >= 50;

  /// The wind's part against a rider heading [bearingDegrees]: positive into
  /// the face, negative from behind.
  double headwindKmh(double bearingDegrees) =>
      headwindPart(windKmh, windFromDegrees, bearingDegrees);
}

/// Open-Meteo's hourly forecast for one place.
///
/// Temperature and wind are values at each [times] entry (interpolated
/// between them); precipitation, snowfall, its probability and the weather
/// code are for the hour *ending* at the entry (Open-Meteo's "preceding hour"
/// sums), so a moment reads the hour it falls in.
class HourlyForecast {
  HourlyForecast({
    required this.times,
    required this.temperatureC,
    required this.precipitationMm,
    required this.snowfallCm,
    required this.probabilityPercent,
    required this.weatherCode,
    required this.windKmh,
    required this.windFromDegrees,
    List<double?>? gustKmh,
  }) : gustKmh = gustKmh ?? List.filled(times.length, null),
       assert(
         [
           temperatureC.length,
           precipitationMm.length,
           snowfallCm.length,
           probabilityPercent.length,
           weatherCode.length,
           windKmh.length,
           windFromDegrees.length,
           gustKmh?.length ?? times.length,
         ].every((n) => n == times.length),
       );

  /// Whole hours, UTC, ascending.
  final List<DateTime> times;

  /// Null where the model has no value (beyond its horizon).
  final List<double?> temperatureC;
  final List<double?> precipitationMm;
  final List<double?> snowfallCm;
  final List<int?> probabilityPercent;
  final List<int?> weatherCode;
  final List<double?> windKmh;
  final List<double?> windFromDegrees;

  /// The strongest gust of the hour ending at each entry (all null when not
  /// asked for).
  final List<double?> gustKmh;

  /// The first and last moment [at] can read.
  DateTime? get start => times.length < 2 ? null : times.first;
  DateTime? get end => times.length < 2 ? null : times.last;

  /// The weather at [moment], or null outside the forecast (or where a value
  /// is missing).
  WeatherAt? at(DateTime moment) {
    final first = start, last = end;
    if (first == null || last == null) return null;
    if (moment.isBefore(first) || moment.isAfter(last)) return null;
    // times[i] <= moment <= times[i + 1].
    var i = 0;
    while (i < times.length - 2 && !moment.isBefore(times[i + 1])) {
      i++;
    }
    final a = times[i], b = times[i + 1];
    final span = b.difference(a).inMilliseconds;
    final t = span <= 0 ? 0.0 : moment.difference(a).inMilliseconds / span;
    // The hour the moment falls in ends at b (a moment on the hour: a's).
    final hour = moment == a ? i : i + 1;

    final ta = temperatureC[i], tb = temperatureC[i + 1];
    final wa = windKmh[i], wb = windKmh[i + 1];
    final da = windFromDegrees[i], db = windFromDegrees[i + 1];
    final precipitation = precipitationMm[hour];
    if (ta == null ||
        tb == null ||
        wa == null ||
        wb == null ||
        da == null ||
        db == null ||
        precipitation == null) {
      return null;
    }
    // The wind as a vector, so 350° and 10° blend to north, not south.
    double rad(double d) => d * math.pi / 180;
    final x = wa * math.sin(rad(da)) * (1 - t) + wb * math.sin(rad(db)) * t;
    final y = wa * math.cos(rad(da)) * (1 - t) + wb * math.cos(rad(db)) * t;
    final from = (math.atan2(x, y) * 180 / math.pi + 360) % 360;
    return WeatherAt(
      temperatureC: ta + (tb - ta) * t,
      precipitationMm: precipitation,
      snowfallCm: snowfallCm[hour] ?? 0,
      probabilityPercent: probabilityPercent[hour],
      weatherCode: weatherCode[hour],
      windKmh: wa + (wb - wa) * t,
      windFromDegrees: from,
      gustKmh: gustKmh[hour],
    );
  }
}
