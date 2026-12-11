import 'dart:math' as math;

/// What's falling at a place, shown on the rain radar (stars for snow).
enum PrecipType { rain, mixed, snow }

/// Open-Meteo's current weather at one point, as far as the type needs it.
class PrecipSample {
  const PrecipSample({
    required this.rainMm,
    required this.snowfallCm,
    required this.temperatureC,
    required this.dewPointC,
    this.weatherCode,
  });

  /// Rain + showers in the last 15 minutes, mm.
  final double rainMm;

  /// Snowfall in the last 15 minutes, cm.
  final double snowfallCm;

  /// Air temperature and dew point 2 m above ground, °C.
  final double temperatureC;
  final double dewPointC;

  /// WMO weather code, if given.
  final int? weatherCode;
}

/// The type at a point where the radar sees precipitation.
///
/// The model's own split first: where it has precipitation too, snow only,
/// rain only, or both (mixed). Freezing rain or drizzle (WMO 56, 57, 66, 67)
/// counts as mixed — ice on the road. Where the model is dry but the radar
/// isn't, the wet-bulb temperature decides (snow up to 0.5 °C, mixed up to
/// 1.5 °C): it's what falling snow cools the air to, and it splits rain from
/// snow better than the air temperature. Open-Meteo's snowfall height is no
/// help in valleys: 470 m in Innsbruck (584 m) while it rained at 4 °C.
PrecipType classifyPrecip(PrecipSample s) {
  final code = s.weatherCode;
  if (code == 56 || code == 57 || code == 66 || code == 67) {
    return PrecipType.mixed;
  }
  final snow = s.snowfallCm > 0, rain = s.rainMm > 0;
  if (snow && rain) return PrecipType.mixed;
  if (snow) return PrecipType.snow;
  if (rain) return PrecipType.rain;
  final wetBulb = wetBulbC(s.temperatureC, s.dewPointC);
  if (wetBulb <= 0.5) return PrecipType.snow;
  if (wetBulb <= 1.5) return PrecipType.mixed;
  return PrecipType.rain;
}

/// The wet-bulb temperature by the one-third rule: good to ~0.5 K near
/// freezing, which is all the type needs.
double wetBulbC(double temperatureC, double dewPointC) =>
    temperatureC - (temperatureC - math.min(dewPointC, temperatureC)) / 3;

/// How much of what falls is snow: 0 rain, ½ mixed, 1 snow.
double snowShareOf(PrecipType type) => switch (type) {
  PrecipType.rain => 0,
  PrecipType.mixed => 0.5,
  PrecipType.snow => 1,
};
