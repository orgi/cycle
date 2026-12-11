import 'package:cycle/core/weather/hourly_forecast.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final t0 = DateTime.utc(2026, 12, 11, 10);
  DateTime h(int n) => t0.add(Duration(hours: n));

  HourlyForecast forecast({
    List<double?> temperature = const [0, 2, 4],
    List<double?> precipitation = const [0, 0.4, 2],
    List<double?> snowfall = const [0, 0, 0],
    List<int?> probability = const [10, 60, 90],
    List<int?> code = const [3, 61, 63],
    List<double?> wind = const [10, 20, 30],
    List<double?> from = const [350, 10, 30],
  }) => HourlyForecast(
    times: [h(0), h(1), h(2)],
    temperatureC: temperature,
    precipitationMm: precipitation,
    snowfallCm: snowfall,
    probabilityPercent: probability,
    weatherCode: code,
    windKmh: wind,
    windFromDegrees: from,
  );

  test('temperature and wind are interpolated between the hours', () {
    final w = forecast().at(h(0).add(const Duration(minutes: 15)))!;
    expect(w.temperatureC, closeTo(0.5, 1e-9));
    expect(w.windKmh, closeTo(12.5, 1e-9));
    // 350° and 10° blend through north, not south.
    final d = w.windFromDegrees;
    expect(d > 345 || d < 5, isTrue, reason: '$d');
  });

  test('rain is the hour the moment falls in (Open-Meteo: preceding hour)', () {
    final f = forecast();
    final w = f.at(h(0).add(const Duration(minutes: 30)))!;
    expect(w.precipitationMm, 0.4);
    expect(w.probabilityPercent, 60);
    expect(w.weatherCode, 61);
    expect(w.wet, isTrue);
    expect(f.at(h(1).add(const Duration(minutes: 1)))!.precipitationMm, 2);
    // On the hour: the hour that ends then.
    expect(f.at(h(1))!.precipitationMm, 0.4);
    expect(f.at(h(2))!.precipitationMm, 2);
  });

  test('outside the forecast, or with a gap: nothing', () {
    final f = forecast();
    expect(f.at(h(0).subtract(const Duration(minutes: 1))), isNull);
    expect(f.at(h(2).add(const Duration(minutes: 1))), isNull);
    expect(
      forecast(
        temperature: const [0, null, null],
      ).at(h(1).add(const Duration(minutes: 5))),
      isNull,
    );
    expect(
      HourlyForecast(
        times: [h(0)],
        temperatureC: const [1],
        precipitationMm: const [0],
        snowfallCm: const [0],
        probabilityPercent: const [0],
        weatherCode: const [0],
        windKmh: const [0],
        windFromDegrees: const [0],
      ).at(h(0)),
      isNull,
    );
  });

  test('wet: the model has 0.1 mm, or it is more likely than not', () {
    WeatherAt w(double mm, int? p) => WeatherAt(
      temperatureC: 5,
      precipitationMm: mm,
      snowfallCm: 0,
      windKmh: 0,
      windFromDegrees: 0,
      probabilityPercent: p,
    );
    expect(w(0, 10).wet, isFalse);
    expect(w(0.1, 10).wet, isTrue);
    expect(w(0, 50).wet, isTrue);
    expect(w(0, null).wet, isFalse);
  });

  test('snow: the model\'s snowfall or a snow code', () {
    WeatherAt w(double cm, int code) => WeatherAt(
      temperatureC: 0,
      precipitationMm: 1,
      snowfallCm: cm,
      windKmh: 0,
      windFromDegrees: 0,
      weatherCode: code,
    );
    expect(w(0, 61).snowy, isFalse);
    expect(w(0.7, 61).snowy, isTrue);
    expect(w(0, 73).snowy, isTrue);
    expect(w(0, 86).snowy, isTrue);
  });

  test('head- and tailwind along the way', () {
    const north = WeatherAt(
      temperatureC: 0,
      precipitationMm: 0,
      snowfallCm: 0,
      windKmh: 20,
      windFromDegrees: 0,
    );
    expect(north.headwindKmh(0), closeTo(20, 1e-9)); // riding north: into it
    expect(north.headwindKmh(180), closeTo(-20, 1e-9)); // south: from behind
    expect(north.headwindKmh(90).abs(), lessThan(1e-9)); // east: across
    expect(north.headwindKmh(45), closeTo(14.14, 0.01));
  });
}
