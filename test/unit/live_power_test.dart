import 'package:cycle/core/metrics/power_estimate.dart';
import 'package:cycle/core/models/bike_kind.dart';
import 'package:cycle/core/models/bike_profile.dart';
import 'package:cycle/core/models/bike_tyre.dart';
import 'package:cycle/core/models/bike_settings.dart';
import 'package:cycle/core/models/ride_metrics.dart';
import 'package:cycle/core/models/wheel_log.dart';
import 'package:cycle/core/services/bike_profiles/bike_profiles_state.dart';
import 'package:cycle/core/services/bike_profiles/wheel_log_store.dart';
import 'package:cycle/core/weather/open_meteo.dart';
import 'package:cycle/features/dashboard/application/ride_providers.dart';
import 'package:cycle/features/power/application/power_providers.dart';
import 'package:cycle/features/routing/application/follow_route_providers.dart';
import 'package:cycle/features/settings/application/bike_profile_providers.dart';
import 'package:cycle/features/settings/application/settings_providers.dart';
import 'package:cycle/features/weather/application/weather_providers.dart';
import 'package:cycle/features/weather/application/wind_providers.dart';
import 'package:cycle/features/wheels/application/wheel_providers.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fakes.dart';

class _Metrics extends Notifier<RideMetrics> {
  @override
  RideMetrics build() => const RideMetrics.zero();
  void set(RideMetrics m) => state = m;
}

final _metrics = NotifierProvider<_Metrics, RideMetrics>(_Metrics.new);

class _Weather extends WeatherController {
  _Weather(this.fixed);
  final WeatherState fixed;
  @override
  WeatherState build() => fixed;
}

class _Heading extends TravelHeadingController {
  _Heading(this.fixed);
  final double? fixed;
  @override
  double? build() => fixed;
}

class _Bike extends Notifier<BikeSettings> {
  @override
  BikeSettings build() =>
      const BikeSettings(kind: BikeKind.road, weightKg: 10);
  void set(BikeSettings b) => state = b;
}

final _bike = NotifierProvider<_Bike, BikeSettings>(_Bike.new);

const _kmh25 = 25 / 3.6;

void main() {
  late DateTime now;
  late ProviderContainer c;

  Future<void> make({
    double? heading = 90,
    double? windKmh,
    double windFrom = 90,
    double temperatureC = 15,
    int? routeGrade,
    WheelLog wheels = WheelLog.empty,
  }) async {
    now = DateTime.utc(2026, 12, 14, 10);
    c = ProviderContainer(overrides: [
      rideMetricsProvider.overrideWith((ref) => ref.watch(_metrics)),
      currentWeatherProvider.overrideWith(() => _Weather(WeatherState(
          WeatherStatus.ready,
          CurrentWeather(
              time: now,
              temperatureC: temperatureC,
              windKmh: windKmh,
              windFromDegrees: windKmh == null ? null : windFrom)))),
      travelHeadingProvider.overrideWith(() => _Heading(heading)),
      routeGradeProvider.overrideWith((ref) => routeGrade),
      activeBikeSettingsProvider.overrideWith((ref) => ref.watch(_bike)),
      bikeProfilesStoreProvider.overrideWithValue(FakeBikeProfilesStore(
          const BikeProfilesState(profiles: [
        BikeProfile(id: 'fokus', name: 'Fokus', colorArgb: 1),
      ], activeId: 'fokus'))),
      wheelLogStoreProvider.overrideWithValue(MemoryWheelLogStore(wheels)),
      settingsStoreProvider.overrideWithValue(FakeSettingsStore()),
      powerClockProvider.overrideWithValue(() => now),
    ]);
    addTearDown(c.dispose);
    c.listen(livePowerProvider, (_, _) {});
    await Future<void>.delayed(Duration.zero); // settings loaded
  }

  /// [seconds] fixes a second apart.
  void ride(int seconds,
      {double speed = _kmh25, int? grade, double? elevation = 0}) {
    for (var s = 0; s < seconds; s++) {
      now = now.add(const Duration(seconds: 1));
      c.read(_metrics.notifier).set(const RideMetrics.zero().copyWith(
            distanceMeters: s * speed,
            currentSpeedMps: speed,
            gradePercent: grade,
            elevationMeters: elevation,
          ));
    }
  }

  double model({double grade = 0, double headwind = 0, double mass = 85,
          BikeKind kind = BikeKind.road, BikeTyre? tyre,
          double density = 1.225}) =>
      powerParts(
        speedMps: _kmh25,
        massKg: mass,
        cdaM2: kind.cdaM2,
        crr: tyre?.crr ?? kind.crr,
        gradePercent: grade,
        headwindMps: headwind,
        densityKgM3: density,
      ).pedalW;

  test('riding: you (75 kg) and the road bike (10 kg) at the GPS gradient',
      () async {
    await make();
    ride(8, grade: 3);
    final e = c.read(livePowerProvider)!;
    expect(e.inputs.massKg, 85);
    expect(e.inputs.gradePercent, 3);
    expect(e.watts, closeTo(model(grade: 3), 0.5));
  });

  test('a followed route\'s gradient comes first', () async {
    await make(routeGrade: 6);
    ride(8, grade: 3);
    expect(c.read(livePowerProvider)!.inputs.gradePercent, 6);
  });

  test('no gradient (no ride, no route): flat', () async {
    await make();
    ride(8);
    final e = c.read(livePowerProvider)!;
    expect(e.inputs.gradePercent, isNull);
    expect(e.parts.climbW, 0);
  });

  test('the wind along the way at the rider\'s height: against heading '
      'east into an easterly, behind heading west, none standing', () async {
    await make(windKmh: 20, heading: 90);
    ride(8);
    final against = c.read(livePowerProvider)!;
    expect(against.inputs.headwindMps, closeTo(20 / 3.6 * kWindAtRider, 1e-9));
    expect(against.watts,
        closeTo(model(headwind: 20 / 3.6 * kWindAtRider), 0.5));

    await make(windKmh: 20, heading: 270);
    ride(8);
    expect(c.read(livePowerProvider)!.inputs.headwindMps,
        closeTo(-20 / 3.6 * kWindAtRider, 1e-9));

    await make(windKmh: 20, heading: null);
    ride(8);
    expect(c.read(livePowerProvider)!.inputs.headwindMps, isNull);
  });

  test('thinner air up high and in the heat', () async {
    await make(temperatureC: 30);
    ride(8, elevation: 1500);
    final e = c.read(livePowerProvider)!;
    final rho = airDensity(temperatureC: 30, altitudeMeters: 1500);
    expect(e.inputs.densityKgM3, closeTo(rho, 1e-9));
    expect(e.watts, closeTo(model(density: rho), 0.5));
  });

  test('another bike or weight counts from the next fix', () async {
    await make();
    ride(8);
    c.read(_bike.notifier).set(const BikeSettings(kind: BikeKind.city));
    ride(8);
    final e = c.read(livePowerProvider)!;
    expect(e.inputs.massKg, 75 + BikeKind.city.weightKg);
    expect(e.watts,
        closeTo(model(mass: 75 + BikeKind.city.weightKg, kind: BikeKind.city),
            0.5));
  });

  test('the bike\'s tyres decide the rolling resistance', () async {
    await make();
    c.read(_bike.notifier).set(const BikeSettings(
        kind: BikeKind.gravel, weightKg: 10, tyre: BikeTyre.studded));
    ride(8);
    final e = c.read(livePowerProvider)!;
    expect(e.inputs.crr, BikeTyre.studded.crr);
    expect(e.inputs.cdaM2, BikeKind.gravel.cdaM2);
    expect(e.watts,
        closeTo(model(kind: BikeKind.gravel, tyre: BikeTyre.studded), 0.5));
    expect(e.watts, greaterThan(model(kind: BikeKind.gravel) + 30));
  });

  test('the wheel set on the bike: its tyres and extra weight', () async {
    final spikes = WheelSet(
        id: 'w1',
        bikeId: 'fokus',
        name: 'Winter',
        tyre: BikeTyre.studded,
        extraWeightKg: 1.5,
        clock: 'c1');
    await make(
        wheels: WheelLog.empty.putSet(spikes).putEvent(WheelEvent(
            id: 'e1',
            setId: 'w1',
            at: DateTime.utc(2026, 11, 1),
            clock: 'c1')));
    // Loaded at launch in the app (the speed sensor's wheel size uses them).
    c.read(activeBikeSetupProvider);
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(c.read(activeBikeSetupProvider).wheels, spikes);
    ride(8);
    final e = c.read(livePowerProvider)!;
    // Road bike, 10 kg, with the spiked wheels: 1.5 kg heavier.
    expect(e.inputs.crr, BikeTyre.studded.crr);
    expect(e.inputs.massKg, 75 + 10 + 1.5);
    expect(e.watts,
        closeTo(model(mass: 86.5, tyre: BikeTyre.studded), 0.5));

    // Back on the bike's own wheels: its own (typical) tyres again.
    await c.read(wheelLogProvider.notifier).removeEvent('e1');
    expect(c.read(wheelLogProvider).liveEvents, isEmpty);
    expect(c.read(activeBikeSetupProvider).wheels, isNull);
    // (Riverpod hands on only the last fix of a batch: not the same as the
    // first ride's.)
    ride(9);
    final back = c.read(livePowerProvider)!;
    expect(back.inputs.crr, BikeKind.road.crr);
    expect(back.inputs.massKg, 85);
  });
}
