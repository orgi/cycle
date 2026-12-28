import 'dart:math' as math;

import '../utils/geo.dart';
import 'hourly_forecast.dart';
import 'open_meteo.dart';
import 'wind.dart';

/// One recorded point of a ride, as far as its weather needs it.
typedef RideSample = ({
  DateTime time,
  double latitude,
  double longitude,
  double? altitude,
  double? speedMps,
});

/// Where a ride's weather was asked for: a [WeatherPoint] (~2 km grid, height
/// to 10 m) and how far along the ride it is.
class RideWeatherPlace {
  const RideWeatherPlace(this.point, this.atMeters);

  final WeatherPoint point;

  /// Distance from the ride's start.
  final double atMeters;
}

/// Distance from the start at every sample (summed straight legs).
List<double> rideDistances(List<RideSample> samples) {
  final out = List<double>.filled(samples.length, 0);
  for (var i = 1; i < samples.length; i++) {
    final a = samples[i - 1], b = samples[i];
    out[i] = out[i - 1] +
        haversineMeters(a.latitude, a.longitude, b.latitude, b.longitude);
  }
  return out;
}

/// The places a ride's weather is asked for: its start, every
/// [spacingMeters] and its end (an end within a quarter spacing of the last
/// place takes that place's spot), at most [maxPlaces] (a longer ride
/// spreads them). Each with the GPS height there.
///
/// 10 km apart: the models' grid is ~2 km, but wind and temperature change
/// little over 10 km of a ride; most rides need two places.
List<RideWeatherPlace> rideWeatherPlaces(
  List<RideSample> samples, {
  double spacingMeters = 10000,
  int maxPlaces = 12,
}) {
  if (samples.isEmpty) return const [];
  final dist = rideDistances(samples);
  final total = dist.last;
  var spacing = spacingMeters;
  if (total / spacing + 1 > maxPlaces - 1) {
    spacing = total / (maxPlaces - 1);
  }
  final at = <double>[0];
  for (var d = spacing; d < total - spacing / 4; d += spacing) {
    at.add(d);
  }
  if (total > 0) at.add(total);
  final places = <RideWeatherPlace>[];
  var i = 0;
  for (final d in at) {
    while (i < samples.length - 1 && dist[i] < d) {
      i++;
    }
    final s = samples[i];
    places.add(RideWeatherPlace(
      WeatherPoint.near(s.latitude, s.longitude, elevationMeters: s.altitude),
      dist[i],
    ));
  }
  return places;
}

/// The first and last whole hour to ask for so that every moment of a ride
/// from [start] to [end] lies between two entries, and the hour the end falls
/// in (whose precipitation is reported at its end) is included.
({DateTime from, DateTime to}) rideWeatherHours(DateTime start, DateTime end) {
  DateTime floor(DateTime t) {
    final u = t.toUtc();
    return DateTime.utc(u.year, u.month, u.day, u.hour);
  }

  final from = floor(start);
  var to = floor(end);
  if (to.isBefore(end.toUtc()) || !to.isAfter(from)) {
    to = to.add(const Duration(hours: 1));
  }
  return (from: from, to: to);
}

/// The weather during a ride: Open-Meteo's hourly values at a few places
/// along it ([places], ordered by distance; [forecasts] in the same order).
class RideWeather {
  RideWeather(this.places, this.forecasts)
      : assert(places.length == forecasts.length);

  final List<RideWeatherPlace> places;
  final List<HourlyForecast> forecasts;

  bool get isEmpty => places.isEmpty;

  /// The weather [meters] along the ride at [time]: blended between the two
  /// places around it (wind as a vector), or null where there's no value.
  WeatherAt? at(double meters, DateTime time) {
    if (places.isEmpty) return null;
    var i = 0;
    while (i < places.length - 1 && places[i + 1].atMeters < meters) {
      i++;
    }
    if (i == places.length - 1) return forecasts[i].at(time);
    final a = forecasts[i].at(time), b = forecasts[i + 1].at(time);
    if (a == null || b == null) return a ?? b;
    final span = places[i + 1].atMeters - places[i].atMeters;
    final t = span <= 0
        ? 0.0
        : ((meters - places[i].atMeters) / span).clamp(0.0, 1.0);
    return blendWeather(a, b, t);
  }

  Map<String, dynamic> toJson() => {
        'v': 1,
        'places': [
          for (var i = 0; i < places.length; i++)
            {
              'lat': places[i].point.latitude,
              'lon': places[i].point.longitude,
              if (places[i].point.elevationMeters != null)
                'ele': places[i].point.elevationMeters,
              'at': (places[i].atMeters * 10).round() / 10,
              ..._hourlyToJson(forecasts[i]),
            },
        ],
      };

  /// Throws [FormatException] for anything it can't read.
  static RideWeather fromJson(Map<String, dynamic> json) {
    try {
      final places = <RideWeatherPlace>[];
      final forecasts = <HourlyForecast>[];
      for (final p in (json['places'] as List).cast<Map<String, dynamic>>()) {
        places.add(RideWeatherPlace(
          WeatherPoint.near(
            (p['lat'] as num).toDouble(),
            (p['lon'] as num).toDouble(),
            elevationMeters: (p['ele'] as num?)?.toDouble(),
          ),
          (p['at'] as num).toDouble(),
        ));
        forecasts.add(_hourlyFromJson(p));
      }
      return RideWeather(places, forecasts);
    } catch (e) {
      throw FormatException('ride weather: $e');
    }
  }
}

Map<String, dynamic> _hourlyToJson(HourlyForecast f) => {
      'time': [for (final t in f.times) t.millisecondsSinceEpoch ~/ 1000],
      'temp': f.temperatureC,
      'precip': f.precipitationMm,
      'snow': f.snowfallCm,
      'code': f.weatherCode,
      'wind': f.windKmh,
      'dir': f.windFromDegrees,
      'gust': f.gustKmh,
    };

HourlyForecast _hourlyFromJson(Map<String, dynamic> p) {
  final times = [
    for (final t in p['time'] as List)
      DateTime.fromMillisecondsSinceEpoch((t as num).toInt() * 1000,
          isUtc: true),
  ];
  List<double?> doubles(String key) {
    final list = p[key] as List?;
    if (list == null) return List.filled(times.length, null);
    if (list.length != times.length) {
      throw FormatException('$key: ${list.length} for ${times.length}');
    }
    return [for (final v in list) (v as num?)?.toDouble()];
  }

  return HourlyForecast(
    times: times,
    temperatureC: doubles('temp'),
    precipitationMm: doubles('precip'),
    snowfallCm: doubles('snow'),
    probabilityPercent: List.filled(times.length, null),
    weatherCode: [for (final v in doubles('code')) v?.round()],
    windKmh: doubles('wind'),
    windFromDegrees: doubles('dir'),
    gustKmh: doubles('gust'),
  );
}

/// [a] blended towards [b] by [t] (0…1): values linearly, the wind as a
/// vector (350° and 10° make north), the weather code the nearer one's.
WeatherAt blendWeather(WeatherAt a, WeatherAt b, double t) {
  double rad(double d) => d * math.pi / 180;
  final x = a.windKmh * math.sin(rad(a.windFromDegrees)) * (1 - t) +
      b.windKmh * math.sin(rad(b.windFromDegrees)) * t;
  final y = a.windKmh * math.cos(rad(a.windFromDegrees)) * (1 - t) +
      b.windKmh * math.cos(rad(b.windFromDegrees)) * t;
  final ga = a.gustKmh, gb = b.gustKmh;
  return WeatherAt(
    temperatureC: a.temperatureC + (b.temperatureC - a.temperatureC) * t,
    precipitationMm:
        a.precipitationMm + (b.precipitationMm - a.precipitationMm) * t,
    snowfallCm: a.snowfallCm + (b.snowfallCm - a.snowfallCm) * t,
    weatherCode: t < 0.5 ? a.weatherCode : b.weatherCode,
    windKmh: a.windKmh + (b.windKmh - a.windKmh) * t,
    windFromDegrees: (math.atan2(x, y) * 180 / math.pi + 360) % 360,
    gustKmh: ga == null || gb == null ? ga ?? gb : ga + (gb - ga) * t,
  );
}

/// Below this a sample counts as standing (no direction of travel).
const double kRideMovingMps = 2;

/// The direction of travel at every sample: the bearing from the sample
/// [lookBackMeters] back (within [maxLookBack]) to it — like the live
/// `TravelHeading` — or null while standing or before the first 25 m.
List<double?> rideHeadings(
  List<RideSample> samples,
  List<double> distances, {
  double lookBackMeters = 25,
  Duration maxLookBack = const Duration(seconds: 30),
}) {
  final out = List<double?>.filled(samples.length, null);
  var j = 0;
  for (var i = 1; i < samples.length; i++) {
    while (j + 1 < i && distances[i] - distances[j + 1] >= lookBackMeters) {
      j++;
    }
    final s = samples[i], back = samples[j];
    if (distances[i] - distances[j] < lookBackMeters) continue;
    if (s.time.difference(back.time) > maxLookBack) continue;
    final prev = samples[i - 1];
    final dt = s.time.difference(prev.time).inMilliseconds / 1000;
    final speed = s.speedMps ??
        (dt > 0 ? (distances[i] - distances[i - 1]) / dt : 0.0);
    if (speed < kRideMovingMps) continue;
    out[i] = bearingDegrees(
        back.latitude, back.longitude, s.latitude, s.longitude);
  }
  return out;
}

/// A ride's weather in a few numbers.
class RideWeatherSummary {
  const RideWeatherSummary({
    required this.minTemperatureC,
    required this.maxTemperatureC,
    required this.avgTemperatureC,
    required this.avgWindKmh,
    required this.windFromDegrees,
    required this.maxGustKmh,
    required this.precipitationMm,
    required this.snow,
    required this.movingSeconds,
    required this.headShare,
    required this.sideShare,
    required this.tailShare,
    required this.calmShare,
    required this.avgHeadwindKmh,
  });

  final double minTemperatureC;
  final double maxTemperatureC;

  /// Over the ride's time (stops included).
  final double avgTemperatureC;

  /// The model's 10 m wind, over the ride's time.
  final double avgWindKmh;

  /// Where the wind mostly came from (its mean as a vector).
  final double windFromDegrees;

  final double? maxGustKmh;

  /// Fallen during the ride (the hours' amounts, by the time ridden in them).
  final double precipitationMm;

  /// Some of it as snow.
  final bool snow;

  /// The time moving with a direction — what the shares are of.
  final double movingSeconds;

  /// Shares of [movingSeconds] with the wind against the rider, across,
  /// behind, or calm (< 5 km/h) — as `windSideOf` tells them apart.
  final double headShare;
  final double sideShare;
  final double tailShare;
  final double calmShare;

  /// The wind's mean part along the way while moving: positive = against
  /// (km/h into the face), negative = pushing. Null without moving time.
  final double? avgHeadwindKmh;

  /// Null when the weather has no value for any moment of the ride.
  static RideWeatherSummary? of(
    List<RideSample> samples,
    RideWeather weather,
  ) {
    if (samples.length < 2 || weather.isEmpty) return null;
    final dist = rideDistances(samples);
    final headings = rideHeadings(samples, dist);
    var minT = double.infinity, maxT = -double.infinity;
    var sumT = 0.0, sumW = 0.0, x = 0.0, y = 0.0, total = 0.0;
    double? maxGust;
    var precipitation = 0.0;
    var snow = false;
    var moving = 0.0, head = 0.0, side = 0.0, tail = 0.0, calm = 0.0;
    var along = 0.0;
    for (var i = 1; i < samples.length; i++) {
      final s = samples[i];
      final dt = s.time.difference(samples[i - 1].time).inMilliseconds / 1000;
      if (dt <= 0) continue;
      final w = weather.at(dist[i], s.time);
      if (w == null) continue;
      total += dt;
      minT = math.min(minT, w.temperatureC);
      maxT = math.max(maxT, w.temperatureC);
      sumT += w.temperatureC * dt;
      sumW += w.windKmh * dt;
      final from = w.windFromDegrees * math.pi / 180;
      x += w.windKmh * math.sin(from) * dt;
      y += w.windKmh * math.cos(from) * dt;
      final g = w.gustKmh;
      if (g != null && (maxGust == null || g > maxGust)) maxGust = g;
      // The hour's amount per hour, for the seconds ridden in it.
      precipitation += w.precipitationMm * dt / 3600;
      if (w.snowy && w.precipitationMm > 0) snow = true;
      final h = headings[i];
      if (h == null) continue;
      moving += dt;
      along += headwindPart(w.windKmh, w.windFromDegrees, h) * dt;
      switch (windSideOf(w.windKmh, w.windFromDegrees, h)) {
        case WindSide.head:
          head += dt;
        case WindSide.side:
          side += dt;
        case WindSide.tail:
          tail += dt;
        case WindSide.calm:
          calm += dt;
      }
    }
    if (total <= 0) return null;
    double share(double v) => moving > 0 ? v / moving : 0;
    return RideWeatherSummary(
      minTemperatureC: minT,
      maxTemperatureC: maxT,
      avgTemperatureC: sumT / total,
      avgWindKmh: sumW / total,
      windFromDegrees: (math.atan2(x, y) * 180 / math.pi + 360) % 360,
      maxGustKmh: maxGust,
      precipitationMm: precipitation,
      snow: snow,
      movingSeconds: moving,
      headShare: share(head),
      sideShare: share(side),
      tailShare: share(tail),
      calmShare: share(calm),
      avgHeadwindKmh: moving > 0 ? along / moving : null,
    );
  }
}

/// A wind arrow on the ride's map.
class RideWindArrow {
  const RideWindArrow({
    required this.latitude,
    required this.longitude,
    required this.windKmh,
    required this.windFromDegrees,
    this.headingDegrees,
    this.headwindKmh,
  });

  final double latitude;
  final double longitude;
  final double windKmh;
  final double windFromDegrees;

  /// The rider's direction of travel there; null where they stood.
  final double? headingDegrees;

  /// The wind's part against the rider there (see `headwindPart`); null
  /// where the rider stood.
  final double? headwindKmh;
}

/// Wind arrows every [spacingMeters] along the ride, at the distances
/// `k · spacingMeters` (so halving the spacing keeps every arrow and adds
/// one between): the weather at the moment the rider was there, and the
/// wind's part along their way. None where the wind is under 1 km/h.
List<RideWindArrow> rideWindArrows(
  List<RideSample> samples,
  RideWeather weather, {
  required double spacingMeters,
}) {
  if (samples.length < 2 || weather.isEmpty || spacingMeters <= 0) {
    return const [];
  }
  final dist = rideDistances(samples);
  final headings = rideHeadings(samples, dist);
  final out = <RideWindArrow>[];
  var i = 1;
  for (var d = spacingMeters; d <= dist.last; d += spacingMeters) {
    while (i < samples.length - 1 && dist[i] < d) {
      i++;
    }
    final a = samples[i - 1], b = samples[i];
    final leg = dist[i] - dist[i - 1];
    final t = leg <= 0 ? 0.0 : ((d - dist[i - 1]) / leg).clamp(0.0, 1.0);
    final time = a.time.add(Duration(
        milliseconds: (b.time.difference(a.time).inMilliseconds * t).round()));
    final w = weather.at(d, time);
    if (w == null || w.windKmh < 1) continue;
    final h = headings[i];
    out.add(RideWindArrow(
      latitude: a.latitude + (b.latitude - a.latitude) * t,
      longitude: a.longitude + (b.longitude - a.longitude) * t,
      windKmh: w.windKmh,
      windFromDegrees: w.windFromDegrees,
      headingDegrees: h,
      headwindKmh:
          h == null ? null : headwindPart(w.windKmh, w.windFromDegrees, h),
    ));
  }
  return out;
}
