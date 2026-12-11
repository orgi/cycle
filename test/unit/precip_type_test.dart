import 'package:cycle/core/weather/precip_type.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  PrecipSample sample({
    double rain = 0,
    double snow = 0,
    double t = 5,
    double td = 2,
    int? code,
  }) => PrecipSample(
    rainMm: rain,
    snowfallCm: snow,
    temperatureC: t,
    dewPointC: td,
    weatherCode: code,
  );

  test("the model's own split, where it has precipitation too", () {
    expect(classifyPrecip(sample(snow: 0.14, t: -11)), PrecipType.snow);
    expect(classifyPrecip(sample(rain: 0.1, t: 4)), PrecipType.rain);
    expect(
      classifyPrecip(sample(rain: 0.1, snow: 0.07, t: 1)),
      PrecipType.mixed,
    );
    // Even when the temperature says otherwise: the model knows the air
    // above (a warm layer melts the snow).
    expect(classifyPrecip(sample(rain: 0.2, t: -1, td: -2)), PrecipType.rain);
    expect(classifyPrecip(sample(snow: 0.2, t: 3, td: -4)), PrecipType.snow);
  });

  test('freezing rain or drizzle is mixed: ice on the road', () {
    for (final code in [56, 57, 66, 67]) {
      expect(
        classifyPrecip(sample(rain: 0.3, t: -1, code: code)),
        PrecipType.mixed,
        reason: 'WMO $code',
      );
    }
    expect(classifyPrecip(sample(rain: 0.3, t: 3, code: 61)), PrecipType.rain);
  });

  test('model dry, radar not: the wet-bulb temperature decides', () {
    // Dry air cools a lot as snow falls into it: 2 °C at 50 % humidity
    // (dew point -7) still snows.
    expect(classifyPrecip(sample(t: 2, td: -7)), PrecipType.snow);
    expect(classifyPrecip(sample(t: 1.5, td: 1.5)), PrecipType.mixed);
    expect(classifyPrecip(sample(t: 0.4, td: 0.4)), PrecipType.snow);
    expect(classifyPrecip(sample(t: 4, td: 2)), PrecipType.rain);
  });

  test('the wet-bulb temperature, one-third rule', () {
    expect(wetBulbC(6, 0), closeTo(4, 1e-9));
    expect(wetBulbC(-3, -3), closeTo(-3, 1e-9));
    // A dew point above the temperature (rounding in the data) is capped.
    expect(wetBulbC(1, 2), closeTo(1, 1e-9));
  });

  test('snow share', () {
    expect(snowShareOf(PrecipType.rain), 0);
    expect(snowShareOf(PrecipType.mixed), 0.5);
    expect(snowShareOf(PrecipType.snow), 1);
  });
}
