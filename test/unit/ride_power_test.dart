import 'dart:math' as math;

import 'package:cycle/core/metrics/power_estimate.dart';
import 'package:cycle/core/metrics/ride_power.dart';
import 'package:cycle/core/weather/hourly_forecast.dart';
import 'package:cycle/core/weather/ride_weather.dart';
import 'package:flutter_test/flutter_test.dart';

final _t0 = DateTime.utc(2026, 12, 12, 8, 20);
// Metres per degree on the haversine's sphere (R = 6371 km), along 48° N.
final _degPerMeter =
    1 / (6371000 * math.pi / 180 * math.cos(48 * math.pi / 180));

const _mass = 85.0, _cda = 0.32, _crr = 0.0045;

/// A ride along 48° N from 11° E, a sample a second: [legs] of (metres, m/s,
/// gradient %) — positive metres east, negative west; 0 metres = standing
/// that many seconds. The samples carry their speed; the ride starts
/// rolling.
List<RideSample> ride(List<(double, double, double)> legs,
    {bool heights = true}) {
  final out = <RideSample>[];
  var lon = 11.0, alt = 500.0;
  var v = legs.first.$1 == 0 ? 0.0 : legs.first.$2;
  var t = _t0;
  void add() => out.add((
        time: t,
        latitude: 48.0,
        longitude: lon,
        altitude: heights ? alt : null,
        speedMps: v,
      ));
  add();
  for (final (meters, mps, grade) in legs) {
    if (meters == 0) {
      v = 0;
      for (var s = 0; s < mps; s++) {
        t = t.add(const Duration(seconds: 1));
        add();
      }
      continue;
    }
    v = mps;
    final steps = (meters.abs() / mps).round();
    for (var s = 0; s < steps; s++) {
      lon += meters.sign * mps * _degPerMeter;
      alt += mps * grade / 100;
      t = t.add(const Duration(seconds: 1));
      add();
    }
  }
  return out;
}

HourlyForecast steady({double windKmh = 20, double from = 90}) =>
    HourlyForecast(
      times: [for (var h = 0; h < 4; h++) DateTime.utc(2026, 12, 12, 8 + h)],
      temperatureC: List.filled(4, 15),
      precipitationMm: List.filled(4, 0),
      snowfallCm: List.filled(4, 0),
      probabilityPercent: List.filled(4, null),
      weatherCode: List.filled(4, 3),
      windKmh: List.filled(4, windKmh),
      windFromDegrees: List.filled(4, from),
    );

RideWeather oneCell(List<RideSample> samples, HourlyForecast f) {
  final places = rideWeatherPlaces(samples);
  return RideWeather(places, [for (final _ in places) f]);
}

RidePower est(List<RideSample> s, {RideWeather? weather}) => ridePowerOf(s,
    massKg: _mass, cdaM2: _cda, crr: _crr, weather: weather)!;

double model(double v, {double grade = 0, double headwind = 0}) => powerParts(
      speedMps: v,
      massKg: _mass,
      cdaM2: _cda,
      crr: _crr,
      gradePercent: grade,
      headwindMps: headwind,
      // The samples' 500 m at 15 °C.
      densityKgM3: airDensity(temperatureC: 15, altitudeMeters: 500),
    ).pedalW;

void main() {
  group('gradient', () {
    test('a steady ramp: its slope everywhere but the very ends', () {
      final s = ride([(2000, 5, 4)]);
      final g = rideGrades(s, rideDistances(s));
      final mid = g.sublist(20, g.length - 20);
      for (final x in mid) {
        expect(x, closeTo(4, 0.01));
      }
    });

    test('GPS noise in the heights is averaged out', () {
      final s = ride([(2000, 5, 3)]);
      final noisy = [
        for (var i = 0; i < s.length; i++)
          (
            time: s[i].time,
            latitude: s[i].latitude,
            longitude: s[i].longitude,
            // ±2 m, alternating.
            altitude: s[i].altitude! + (i.isEven ? 2.0 : -2.0),
            speedMps: s[i].speedMps,
          ),
      ];
      final g = rideGrades(noisy, rideDistances(noisy));
      for (final x in g.sublist(20, g.length - 20)) {
        expect(x, closeTo(3, 0.3));
      }
    });

    test('no heights: none', () {
      final s = ride([(500, 5, 0)], heights: false);
      expect(rideGrades(s, rideDistances(s)), everyElement(isNull));
    });
  });

  group('a ride', () {
    test('flat at 25 km/h in still air: the model\'s value, all of it '
        'rolling and air', () {
      final p = est(ride([(10000, 25 / 3.6, 0)]));
      expect(p.avgWatts, closeTo(model(25 / 3.6), 1));
      expect(p.movingSeconds, closeTo(1440, 2));
      expect(p.withGrade, isTrue);
      expect(p.withWind, isFalse);
      final sh = p.shares!;
      expect(sh.climb, closeTo(0, 0.001));
      final air = powerParts(
          speedMps: 25 / 3.6,
          massKg: _mass,
          cdaM2: _cda,
          crr: _crr,
          densityKgM3: airDensity(temperatureC: 15, altitudeMeters: 500));
      expect(sh.air, closeTo(air.airW / air.wheelW, 0.002)); // 62 of 88 W
      expect(sh.rolling + sh.air + sh.acceleration, closeTo(1, 0.001));
    });

    test('up a 5 % hill: the climbing part is the height gained', () {
      final p = est(ride([(3000, 15 / 3.6, 5)]));
      // m·g·h for the 150 m up (tan vs sin: 0.1 % at 5 %).
      expect(p.into.climbW, closeTo(_mass * kGravity * 150, _mass * kGravity * 3));
      expect(p.avgWatts, closeTo(model(15 / 3.6, grade: 5), 4));
    });

    test('down a 10 % hill: nothing put in, still moving time', () {
      final p = est(ride([(2000, 30 / 3.6, -10)]));
      expect(p.workJoules, closeTo(0, 1));
      expect(p.avgWatts, closeTo(0, 0.01));
      expect(p.movingSeconds, greaterThan(200));
    });

    test('out against the wind and back with it: harder than still air, '
        'with the wind at the rider\'s height', () {
      // 20 km/h from the east: out east is into it.
      final s = ride([(5000, 25 / 3.6, 0), (-5000, 25 / 3.6, 0)]);
      final windy = est(s, weather: oneCell(s, steady(windKmh: 20, from: 90)));
      final still = est(s);
      expect(windy.withWind, isTrue);
      final w = 20 / 3.6 * kWindAtRider;
      final want = (model(25 / 3.6, headwind: w) +
              model(25 / 3.6, headwind: -w)) /
          2;
      expect(windy.avgWatts, closeTo(want, 3));
      expect(windy.avgWatts, greaterThan(still.avgWatts + 10));
    });

    test('a wind straight across: no part along the way', () {
      final s = ride([(5000, 25 / 3.6, 0)]);
      final across = est(s, weather: oneCell(s, steady(from: 0)));
      expect(across.avgWatts, closeTo(est(s).avgWatts, 0.5));
    });

    test('standing isn\'t moving time; the speeding up after it counts', () {
      final s = ride([(2000, 25 / 3.6, 0), (0, 120, 0), (2000, 25 / 3.6, 0)]);
      final p = est(s);
      expect(p.movingSeconds, closeTo(576, 6));
      expect(p.into.accelerationW, greaterThan(0));
    });

    test('a gap in the fixes is ridden at its distance over its time', () {
      final s = ride([(1000, 25 / 3.6, 0)]);
      final gapped = [...s.take(30), ...s.skip(90)];
      final p = est(gapped);
      expect(p.movingSeconds, closeTo(s.last.time.difference(s.first.time).inSeconds, 1));
      expect(p.avgWatts, closeTo(model(25 / 3.6), 3));
    });

    test('GPS speed jitter: little of it reads as speeding up', () {
      // ±0.3 m/s from fix to fix (seeded), riding steadily on the flat.
      final rnd = math.Random(7);
      double gauss() =>
          math.sqrt(-2 * math.log(1 - rnd.nextDouble())) *
          math.cos(2 * math.pi * rnd.nextDouble());
      final steady = ride([(10000, 25 / 3.6, 0)]);
      final jitter = [
        for (final x in steady)
          (
            time: x.time,
            latitude: x.latitude,
            longitude: x.longitude,
            altitude: x.altitude,
            speedMps: x.speedMps! + 0.3 * gauss(),
          ),
      ];
      final p = est(jitter);
      // Rougher than a phone's (the A33's rides: 4.7 % in the median, their
      // stops included); smoothed over five, it read 19 %.
      expect(p.shares!.acceleration, lessThan(0.15));
      // The work hardly notices: what jitter adds, it takes back.
      expect(p.avgWatts, closeTo(est(steady).avgWatts, 3));
    });

    test('a car on the motorway: not a ride anyone pedalled', () {
      final p = est(ride([(20000, 120 / 3.6, 0)]));
      expect(p.tooFastSeconds, greaterThan(500));
      expect(p.plausible, isFalse);
    });

    test('a car in town at 60 km/h: humanly possible a second at a time, '
        'not for a whole ride', () {
      final p = est(ride([(10000, 60 / 3.6, 0)]));
      expect(p.tooFastSeconds, 0);
      expect(p.plausible, isFalse);
      expect(est(ride([(10000, 40 / 3.6, 0)])).plausible, isTrue);
    });

    test('a GPS glitch: its seconds are left out, the rest counts', () {
      final s = ride([(5000, 25 / 3.6, 0)]);
      final glitch = [
        for (var i = 0; i < s.length; i++)
          i >= 300 && i < 303
              ? (
                  time: s[i].time,
                  latitude: s[i].latitude,
                  longitude: s[i].longitude,
                  altitude: s[i].altitude,
                  speedMps: 35.0, // 126 km/h for three fixes
                )
              : s[i],
      ];
      final p = est(glitch);
      expect(p.tooFastSeconds, greaterThan(0));
      expect(p.tooFastSeconds, lessThan(10));
      expect(p.plausible, isTrue);
      expect(p.avgWatts, closeTo(est(s).avgWatts, 3));
    });

    test('without heights: flat', () {
      final p = est(ride([(3000, 15 / 3.6, 5)], heights: false));
      expect(p.withGrade, isFalse);
      expect(p.into.climbW, 0);
    });

    test('never moved: none', () {
      expect(
          ridePowerOf(ride([(0, 60, 0)]),
              massKg: _mass, cdaM2: _cda, crr: _crr),
          isNull);
    });

    test('food energy: kcal ≈ kJ of work', () {
      final p = est(ride([(10000, 25 / 3.6, 0)]));
      expect(p.kcal, closeTo(p.workKj, p.workKj * 0.01));
    });
  });

  group('a power meter', () {
    test('its average over the moving time, coasting zeros included', () {
      expect(
          meteredAvgWatts([
            (speedMps: 7.0, watts: 200),
            (speedMps: 7.0, watts: 0),
            (speedMps: 0.2, watts: 0), // standing
            (speedMps: 7.0, watts: 100),
          ]),
          100);
    });

    test('only when most of the moving points have it', () {
      expect(
          meteredAvgWatts([
            (speedMps: 7.0, watts: 200),
            (speedMps: 7.0, watts: null),
            (speedMps: 7.0, watts: null),
          ]),
          isNull);
      expect(meteredAvgWatts([(speedMps: 7.0, watts: null)]), isNull);
    });
  });
}
