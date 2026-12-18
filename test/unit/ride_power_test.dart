import 'dart:math' as math;

import 'package:cycle/core/metrics/power_estimate.dart';
import 'package:cycle/core/metrics/ride_power.dart';
import 'package:cycle/core/weather/hourly_forecast.dart';
import 'package:cycle/core/weather/ride_weather.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/motion_sim.dart' show noise;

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

    /// Down 6 % at 45 km/h with a fix every 3 s (the A33's July 2026
    /// rides), the heights through [noise] (index → metres off).
    List<RideSample> sparseDescent(double Function(int i) noise) {
      final s = ride([(3000, 12.5, -6)]);
      return [
        for (var i = 0; i < s.length; i += 3)
          (
            time: s[i].time,
            latitude: s[i].latitude,
            longitude: s[i].longitude,
            altitude: s[i].altitude! + noise(i ~/ 3),
            speedMps: s[i].speedMps,
          ),
      ];
    }

    test('sparse fixes, lone jumps of the height: the slope, not the jumps',
        () {
      // +30 m every fourth fix: 150 m holds 4 fixes, one of them a jump.
      final s = sparseDescent((i) => i % 4 == 1 ? 30 : 0);
      final g = rideGrades(s, rideDistances(s));
      for (final x in g.sublist(10, g.length - 10)) {
        expect(x, closeTo(-6, 0.5));
      }
    });

    test('sparse fixes, noisy heights: more fixes than 150 m holds', () {
      final rnd = math.Random(3);
      double gauss() =>
          math.sqrt(-2 * math.log(1 - rnd.nextDouble())) *
          math.cos(2 * math.pi * rnd.nextDouble());
      final s = sparseDescent((_) => 5 * gauss()); // ±5 m
      final g = rideGrades(s, rideDistances(s));
      // Over 4 fixes it was off by up to ~10 %, the sign wrong at places.
      for (final x in g.sublist(10, g.length - 10)) {
        expect(x, closeTo(-6, 2.5));
      }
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
      // stops included): 6 %; the acceleration from speeds averaged over
      // five read 11 % (19 % before the median of five).
      expect(p.shares!.acceleration, lessThan(0.085));
      // The work hardly notices: what jitter adds, it takes back.
      expect(p.avgWatts, closeTo(est(steady).avgWatts, 3));
    });

    test('fast down a hill with sparse, jumpy heights: no phantom climb',
        () {
      // Down 6 % at 45 km/h, a fix every 3 s, the heights ±5 m and +30 m
      // every so often: gravity outdoes the air (~670 vs ~570 W at the
      // wheel), so nothing to pedal. A gradient read wrong made it 1000 W.
      final rnd = math.Random(5);
      final s = ride([(4000, 12.5, -6)]);
      final sparse = [
        for (var i = 0; i < s.length; i += 3)
          (
            time: s[i].time,
            latitude: s[i].latitude,
            longitude: s[i].longitude,
            altitude: s[i].altitude! +
                (rnd.nextDouble() - 0.5) * 10 +
                (i % 21 == 9 ? 30 : 0),
            speedMps: s[i].speedMps,
          ),
      ];
      final p = est(sparse);
      expect(p.avgWatts, lessThan(60));
      expect(p.best.first.watts, lessThan(200));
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
      // The glitch and the four seconds each way its speed was averaged
      // into.
      expect(p.tooFastSeconds, greaterThan(8));
      expect(p.tooFastSeconds, lessThan(20));
      expect(p.plausible, isTrue);
      expect(p.avgWatts, closeTo(est(s).avgWatts, 3));
      // Nor in the best minute (three seconds over 1500 W would add 75 W).
      expect(p.best.first.watts, closeTo(est(s).best.first.watts, 3));
    });

    test('two fixes of a glitch under the limit: gone before the averaging',
        () {
      // 60 km/h for two fixes: ~1200 W, not too fast for the limit, but
      // averaged into the fixes around it the best minute rose by ~40 W.
      final s = ride([(5000, 25 / 3.6, 0)]);
      final glitch = [
        for (var i = 0; i < s.length; i++)
          i == 300 || i == 301
              ? (
                  time: s[i].time,
                  latitude: s[i].latitude,
                  longitude: s[i].longitude,
                  altitude: s[i].altitude,
                  speedMps: 60 / 3.6,
                )
              : s[i],
      ];
      final p = est(glitch);
      expect(p.tooFastSeconds, 0);
      expect(p.best.first.watts, closeTo(est(s).best.first.watts, 1));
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

  group('motion sensors', () {
    /// The forward force for [ride]'s samples: speeding up + g × (the
    /// slope + [sag], the zero error); null for the first sample.
    List<double?> motionOf(List<(double, double, double)> legs,
        {double sag = 0}) {
      final out = <double?>[null];
      var v = legs.first.$1 == 0 ? 0.0 : legs.first.$2;
      for (final (meters, mps, grade) in legs) {
        if (meters == 0) {
          for (var s = 0; s < mps; s++) {
            out.add(-v + kGravity * sag);
            v = 0;
          }
          continue;
        }
        final sine = math.sin(math.atan(grade / 100));
        for (var s = 0; s < (meters.abs() / mps).round(); s++) {
          out.add(mps - v + kGravity * (sine + sag));
          v = mps;
        }
      }
      return out;
    }

    /// The work the model puts into [legs] at steady speeds.
    double exactWork(List<(double, double, double)> legs) => [
          for (final (meters, mps, grade) in legs)
            if (meters != 0) model(mps, grade: grade) * meters.abs() / mps,
        ].fold(0.0, (a, b) => a + b);

    RidePower withMotion(List<RideSample> s, List<double?> forward,
            {({double offset, double sigma})? prior}) =>
        ridePowerOf(s,
            massKg: _mass,
            cdaM2: _cda,
            crr: _crr,
            motionForward: forward,
            motionPrior: prior)!;

    test('speeding up and braking on the flat: not read as a slope', () {
      // 5 → 10 m/s over 25 s, 60 s at 10, back to 5 over 25 s, 60 s at 5;
      // three times, no heights; the phone feels only the speed's change.
      final s = <RideSample>[];
      final forward = <double?>[null];
      var lon = 11.0, v = 5.0, t = _t0;
      void add() => s.add((
            time: t,
            latitude: 48.0,
            longitude: lon,
            altitude: null,
            speedMps: v,
          ));
      add();
      void go(int seconds, double a) {
        for (var i = 0; i < seconds; i++) {
          v += a;
          lon += v * _degPerMeter;
          t = t.add(const Duration(seconds: 1));
          add();
          forward.add(a);
        }
      }
      for (var k = 0; k < 3; k++) {
        go(25, 0.2);
        go(60, 0);
        go(25, -0.2);
        go(60, 0);
      }
      final p = withMotion(s, forward);
      expect(p.withMotion, isTrue);
      expect(p.into.climbW.abs(), lessThan(0.02 * p.workJoules));
      expect(p.avgWatts, closeTo(est(s).avgWatts, 4));
    });

    test('no heights: the climbing comes from the motion', () {
      final legs = [(3000.0, 7.0, 5.0)];
      final s = ride(legs, heights: false);
      expect(est(s).withGrade, isFalse); // flat without
      final p = withMotion(s, motionOf(legs));
      expect(p.withMotion, isTrue);
      expect(p.withGrade, isTrue);
      // The model's climbing on top of the same ride on the flat.
      expect(p.avgWatts - est(s).avgWatts,
          closeTo(model(7, grade: 5) - model(7), 1));
      expect(p.into.climbW, closeTo(_mass * kGravity * 3000 * 0.05, 1500));
    });

    test('heights jumping by metres a second: the motion\'s slope, not the '
        'jumps', () {
      final legs = [(2000.0, 9.0, 6.0), (2000.0, 9.0, -6.0)];
      final clean = ride(legs);
      final jumpy = [
        for (final (i, x) in clean.indexed)
          (
            time: x.time,
            latitude: x.latitude,
            longitude: x.longitude,
            altitude: x.altitude! + 12 * noise(i),
            speedMps: x.speedMps,
          ),
      ];
      final want = exactWork(legs);
      final p = withMotion(jumpy, motionOf(legs));
      expect(p.withMotion, isTrue);
      expect(p.workJoules, closeTo(want, want * 0.02));
      // From the heights alone it's further out.
      expect((est(jumpy).workJoules - want).abs(),
          greaterThan((p.workJoules - want).abs() * 2));
    });

    test('the zero error (the rider squashing the tyres) is fitted against '
        'the heights', () {
      final legs = [
        for (var i = 0; i < 4; i++) ...[
          (800.0, 7.0, 3.0),
          (800.0, 7.0, -2.0),
          (800.0, 7.0, 0.0),
        ],
      ];
      final s = ride(legs);
      final want = exactWork(legs);
      final forward = motionOf(legs, sag: 0.012);
      final p = withMotion(s, forward);
      expect(p.motionOffset!.offset, closeTo(0.012, 0.0005));
      expect(p.workJoules, closeTo(want, want * 0.025));
      // Without the heights it would be 1.2 % uphill all the way: ~70 W.
      final blind = withMotion(ride(legs, heights: false), forward);
      expect(blind.motionOffset, isNull);
      expect(blind.avgWatts - p.avgWatts, greaterThan(50));
      // A known zero (the bike's learned one) needs no heights.
      final known = withMotion(ride(legs, heights: false), forward,
          prior: (offset: 0.012, sigma: 0.002));
      expect(known.workJoules, closeTo(want, want * 0.025));
    });

    test('where the phone wasn\'t in its mount, the heights again', () {
      final legs = [(2000.0, 7.0, 4.0), (2000.0, 7.0, 4.0)];
      final s = ride(legs);
      final forward = motionOf(legs);
      final half = [
        for (final (i, f) in forward.indexed) i < forward.length / 2 ? f : null,
      ];
      final p = withMotion(s, half);
      expect(p.withMotion, isTrue);
      expect(p.avgWatts, closeTo(est(s).avgWatts, 3));
      expect(withMotion(s, List.filled(s.length, null)).withMotion, isFalse);
    });
  });

  group('best efforts', () {
    List<double> seconds(int n) => [for (var i = 0; i <= n; i++) i.toDouble()];

    test('a steady effort: its own average at every length', () {
      final t = seconds(1800);
      final w = List<double>.filled(1800, 200);
      for (final len in [60.0, 300.0, 1200.0, 1800.0]) {
        expect(bestAverageWatts(t, w, len), closeTo(200, 1e-9));
      }
    });

    test('a minute\'s sprint: the best minute is it, longer ones average it '
        'in', () {
      final t = seconds(1800);
      final w = <double>[
        for (var i = 0; i < 1800; i++) i >= 600 && i < 660 ? 500 : 200,
      ];
      expect(bestAverageWatts(t, w, 60), closeTo(500, 1e-9));
      expect(bestAverageWatts(t, w, 300), closeTo(260, 1e-9));
      expect(bestAverageWatts(t, w, 1200), closeTo(215, 1e-9));
    });

    test('shorter than the window: none; just as long: its average', () {
      final t = seconds(299);
      final w = List<double>.filled(299, 100);
      expect(bestAverageWatts(t, w, 300), isNull);
      expect(bestAverageWatts(seconds(300), List.filled(300, 100), 300),
          closeTo(100, 1e-9));
      expect(bestAverageWatts([0], [], 60), isNull);
    });

    test('a window starting or ending between sparse samples', () {
      // Best minute ending at the last sample, starting mid-way through
      // the first interval: 50 s at 100 W + 10 s at 500 W.
      expect(bestAverageWatts([0, 100, 110], [100, 500], 60),
          closeTo(10000 / 60, 1e-9));
      // Best minute starting at the first sample, ending mid-interval.
      expect(bestAverageWatts([0, 10, 110], [500, 100], 60),
          closeTo(10000 / 60, 1e-9));
    });

    test('exact wherever the window falls: against a fine brute force', () {
      final rnd = math.Random(11);
      final t = <double>[0];
      final w = <double>[];
      for (var i = 0; i < 250; i++) {
        t.add(t.last + 0.5 + rnd.nextDouble() * 8.5);
        w.add(rnd.nextDouble() * 600);
      }
      double energyAt(double x) {
        var e = 0.0;
        for (var i = 0; i + 1 < t.length && t[i] < x; i++) {
          e += w[i] * (math.min(x, t[i + 1]) - t[i]);
        }
        return e;
      }

      for (final len in [60.0, 300.0]) {
        var brute = 0.0;
        for (var x = 0.0; x + len <= t.last; x += 0.25) {
          brute = math.max(brute, (energyAt(x + len) - energyAt(x)) / len);
        }
        final best = bestAverageWatts(t, w, len)!;
        // The true maximum is at least the brute force's, and at most a
        // quarter second's worth of the highest power above it.
        expect(best, greaterThanOrEqualTo(brute - 1e-9));
        expect(best, lessThanOrEqualTo(brute + 600 * 0.25 / len));
      }
    });

    test('a ride: a 5-minute climb between flat stretches', () {
      // 7 m/s = 25.2 km/h throughout: no speeding up to speak of.
      final p = est(ride([(3000, 7, 0), (2100, 7, 5), (3000, 7, 0)]));
      final climb = model(7, grade: 5);
      expect(p.best.map((b) => b.seconds), [60, 300]); // 19 min: no 20
      expect(p.best[0].watts, closeTo(climb, climb * 0.02));
      expect(p.best[1].watts, closeTo(climb, climb * 0.04));
      expect(p.best[1].watts, greaterThan(p.avgWatts * 1.5));
    });

    test('a ride: a stop at a light doesn\'t end the effort', () {
      // 150 s up, two minutes standing, 150 s up again.
      final p = est(ride([(1050, 7, 5), (0, 120, 0), (1050, 7, 5)]));
      final climb = model(7, grade: 5);
      // 5 minutes of moving time, all of it climbing; getting going again
      // adds its kinetic energy (~2 kJ ≈ 7 W). Counted over the time, the
      // stop would be in every 5 minutes: 60 % at most.
      expect(p.best.map((b) => b.seconds), [60, 300]);
      expect(p.best[1].watts, closeTo(climb, climb * 0.05));
    });

    test('a ride long enough: 1, 5 and 20 minutes, steady = the average', () {
      final p = est(ride([(10000, 25 / 3.6, 0)]));
      expect(p.best.map((b) => b.seconds), [60, 300, 1200]);
      for (final b in p.best) {
        expect(b.watts, closeTo(p.avgWatts, p.avgWatts * 0.01));
      }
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

    test('its highest reading', () {
      expect(meteredMaxWatts([null, 180, 512.4, 300]), 512);
      expect(meteredMaxWatts([null, null]), isNull);
      expect(meteredMaxWatts([]), isNull);
    });
  });
}
