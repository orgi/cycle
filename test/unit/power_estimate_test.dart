import 'dart:math' as math;

import 'package:cycle/core/metrics/power_estimate.dart';
import 'package:cycle/core/models/bike_kind.dart';
import 'package:cycle/core/models/bike_tyre.dart';
import 'package:flutter_test/flutter_test.dart';

const _kmh25 = 25 / 3.6;

PowerInputs _in(double speedMps,
        {double? grade, double? headwind, double mass = 85}) =>
    PowerInputs(
      speedMps: speedMps,
      massKg: mass,
      cdaM2: BikeKind.road.cdaM2,
      crr: BikeKind.road.crr,
      gradePercent: grade,
      headwindMps: headwind,
    );

void main() {
  group('air density', () {
    test('sea level at 15 °C is the standard 1.225', () {
      expect(airDensity(temperatureC: 15, altitudeMeters: 0),
          closeTo(1.225, 0.001));
      expect(airDensity(), closeTo(1.225, 0.001));
    });

    test('thinner up high and in the heat', () {
      expect(airDensity(temperatureC: 15, altitudeMeters: 1000),
          closeTo(1.087, 0.002));
      expect(airDensity(temperatureC: 30, altitudeMeters: 0),
          closeTo(1.164, 0.002));
      expect(airDensity(temperatureC: -5, altitudeMeters: 0),
          greaterThan(1.3));
    });
  });

  group('the parts', () {
    test('flat, still air, 25 km/h on a road bike: ~26 W rolling, ~66 W air',
        () {
      final p = powerParts(
          speedMps: _kmh25, massKg: 85, cdaM2: 0.32, crr: 0.0045);
      expect(p.climbW, 0);
      expect(p.rollingW, closeTo(26.05, 0.05));
      expect(p.airW, closeTo(65.6, 0.1));
      expect(p.accelerationW, 0);
      expect(p.pedalW, closeTo((26.05 + 65.6) / 0.97, 0.2));
    });

    test('5 % up at 15 km/h lifts 85 kg at ~0.21 m/s: ~173 W', () {
      final p = powerParts(
          speedMps: 15 / 3.6,
          massKg: 85,
          cdaM2: 0.32,
          crr: 0.0045,
          gradePercent: 5);
      expect(p.climbW, closeTo(173.4, 0.2));
    });

    test('a headwind adds to the air the rider pushes; a tailwind as fast '
        'as the rider leaves none; a faster one pushes', () {
      double air(double headwind) => powerParts(
              speedMps: _kmh25,
              massKg: 85,
              cdaM2: 0.32,
              crr: 0.0045,
              headwindMps: headwind)
          .airW;
      expect(air(10 / 3.6), closeTo(128.6, 0.2));
      expect(air(-_kmh25), 0);
      expect(air(-2 * _kmh25), lessThan(0));
    });

    test('downhill fast, the legs put in nothing (not negative)', () {
      final p = powerParts(
          speedMps: 30 / 3.6,
          massKg: 85,
          cdaM2: 0.32,
          crr: 0.0045,
          gradePercent: -10);
      expect(p.climbW, lessThan(-600));
      expect(p.pedalW, 0);
    });

    test('speeding up at 0.5 m/s² at 25 km/h: m·a·v', () {
      final p = powerParts(
          speedMps: _kmh25,
          massKg: 85,
          cdaM2: 0.32,
          crr: 0.0045,
          accelerationMps2: 0.5);
      expect(p.accelerationW, closeTo(85 * 0.5 * _kmh25, 0.01));
    });

    test('standing: nothing', () {
      expect(
          powerParts(speedMps: 0, massKg: 85, cdaM2: 0.32, crr: 0.0045)
              .wheelW,
          0);
    });
  });

  group('live', () {
    final t0 = DateTime.utc(2026, 12, 14, 10);
    DateTime at(int s) => t0.add(Duration(seconds: s));

    test('steady riding: the model\'s value', () {
      final e = LivePowerEstimator();
      for (var s = 0; s < 10; s++) {
        e.add(at(s), _in(_kmh25, grade: 3, headwind: 2));
      }
      final want = powerParts(
              speedMps: _kmh25,
              massKg: 85,
              cdaM2: BikeKind.road.cdaM2,
              crr: BikeKind.road.crr,
              gradePercent: 3,
              headwindMps: 2)
          .pedalW;
      expect(e.current!.watts, closeTo(want, 0.01));
      expect(e.current!.inputs.gradePercent, 3);
    });

    test('speeding up: the acceleration from the speed 3 s back', () {
      final e = LivePowerEstimator(window: const Duration(seconds: 1));
      for (var s = 0; s <= 6; s++) {
        e.add(at(s), _in(4 + s * 0.5)); // +0.5 m/s every second
      }
      expect(e.current!.parts.accelerationW, closeTo(85 * 0.5 * 7, 0.01));
    });

    test('with the motion sensors\' force: the speeding up is what\'s left '
        'after their slope, at once — not from the lagging speed', () {
      final e = LivePowerEstimator(window: const Duration(seconds: 1));
      final sine = math.sin(math.atan(0.04));
      for (var s = 0; s <= 6; s++) {
        // The GPS speed hasn't moved yet; the phone feels 0.8 m/s² more.
        e.add(
            at(s),
            PowerInputs(
              speedMps: _kmh25,
              massKg: 85,
              cdaM2: BikeKind.road.cdaM2,
              crr: BikeKind.road.crr,
              gradePercent: 4,
              gradeSource: GradeSource.motion,
              forwardMps2: 0.8 + kGravity * sine,
            ));
      }
      final p = e.current!.parts;
      expect(p.accelerationW, closeTo(85 * 0.8 * _kmh25, 0.01));
      expect(p.climbW, closeTo(85 * kGravity * sine * _kmh25, 0.01));
    });

    test('one jumpy fix is averaged over the window', () {
      final e = LivePowerEstimator();
      for (var s = 0; s < 10; s++) {
        e.add(at(s), _in(_kmh25));
      }
      final steady = e.current!.watts;
      e.add(at(10), _in(_kmh25 + 3)); // +11 km/h for one fix
      final jump = e.current!.watts;
      expect(jump, greaterThan(steady));
      // Alone that fix (with its acceleration) would read several times more.
      final alone = LivePowerEstimator(window: const Duration(seconds: 1));
      for (var s = 0; s < 10; s++) {
        alone.add(at(s), _in(_kmh25));
      }
      alone.add(at(10), _in(_kmh25 + 3));
      expect(jump - steady, lessThan((alone.current!.watts - steady) / 3));
    });

    test('standing: 0 W once the window has passed', () {
      final e = LivePowerEstimator();
      for (var s = 0; s < 5; s++) {
        e.add(at(s), _in(_kmh25));
      }
      for (var s = 5; s < 11; s++) {
        e.add(at(s), _in(0.3));
      }
      expect(e.current!.watts, 0);
    });

    test('no gradient or wind known: flat, still air', () {
      final e = LivePowerEstimator();
      e.add(at(0), _in(_kmh25));
      expect(e.current!.parts.climbW, 0);
      expect(e.current!.parts.airW, closeTo(65.6, 0.1));
    });

    test('the clock going back starts over', () {
      final e = LivePowerEstimator();
      for (var s = 0; s < 5; s++) {
        e.add(at(s), _in(10));
      }
      e.add(at(-100), _in(_kmh25));
      expect(e.current!.parts.accelerationW, 0);
      expect(e.current!.inputs.speedMps, _kmh25);
    });
  });

  test('bike kinds: stored by id, a fallback in the middle', () {
    for (final k in BikeKind.values) {
      expect(BikeKind.fromId(k.id), k);
    }
    expect(BikeKind.fromId('unicycle'), isNull);
    expect(BikeKind.road.cdaM2, lessThan(BikeKind.fallback.cdaM2));
    expect(BikeKind.city.cdaM2, greaterThan(BikeKind.fallback.cdaM2));
    // The handlebar: a drop bar (gravel) pushes less air than a flat one.
    expect(BikeKind.gravel.cdaM2, lessThan(BikeKind.trekking.cdaM2));
    expect(BikeKind.fallback, BikeKind.gravel,
        reason: 'what "Gravel / trekking" (stored as no kind) reads as');
  });

  test('tyres: stored by id, rolling resistance from race to spikes', () {
    for (final t in BikeTyre.values) {
      expect(BikeTyre.fromId(t.id), t);
    }
    expect(BikeTyre.fromId('tubular'), isNull);
    // Listed from the fastest to the slowest.
    for (var i = 1; i < BikeTyre.values.length; i++) {
      expect(BikeTyre.values[i].crr,
          greaterThan(BikeTyre.values[i - 1].crr));
    }
    // Spikes roll with several times a race tyre's resistance; all-season
    // tyres are the road bike's typical ones.
    expect(BikeTyre.studded.crr, greaterThan(3 * BikeTyre.race.crr));
    expect(BikeTyre.allSeason.crr, BikeKind.road.crr);
    // On the flat at 25 km/h with 85 kg: spikes cost ~55 W more than race
    // tyres (rolling only; the air is the same).
    double rolling(BikeTyre t) => powerParts(
          speedMps: 25 / 3.6,
          massKg: 85,
          cdaM2: BikeKind.gravel.cdaM2,
          crr: t.crr,
        ).rollingW;
    expect(rolling(BikeTyre.studded) - rolling(BikeTyre.race),
        closeTo(55, 5));
  });
}
