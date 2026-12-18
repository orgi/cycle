import 'dart:math' as math;

import 'package:cycle/core/db/database.dart';
import 'package:drift/drift.dart' show Value;
import 'package:cycle/core/metrics/power_estimate.dart';
import 'package:cycle/core/metrics/ride_power.dart';
import 'package:cycle/core/models/bike_kind.dart';
import 'package:cycle/core/models/bike_tyre.dart';
import 'package:cycle/core/models/bike_profile.dart';
import 'package:cycle/core/models/bike_settings.dart';
import 'package:cycle/core/models/wheel_log.dart';
import 'package:cycle/core/motion/motion_service.dart';
import 'package:cycle/core/motion/mount_calibration.dart';
import 'package:cycle/core/services/bike_profiles/bike_profiles_state.dart';
import 'package:cycle/core/services/bike_profiles/wheel_log_store.dart';
import 'package:cycle/core/services/settings/app_settings.dart';
import 'package:cycle/core/weather/hourly_forecast.dart';
import 'package:cycle/core/weather/ride_weather.dart';
import 'package:cycle/features/motion/application/motion_providers.dart';
import 'package:cycle/features/settings/application/bike_profile_providers.dart';
import 'package:cycle/features/settings/application/settings_providers.dart';
import 'package:cycle/features/dashboard/presentation/widgets/metric_tile.dart';
import 'package:cycle/features/tracks/presentation/widgets/ride_power_card.dart';
import 'package:cycle/features/tracks/presentation/widgets/stat_grid.dart';
import 'package:cycle/features/weather/application/ride_weather_providers.dart';
import 'package:cycle/features/wheels/application/wheel_providers.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../support/fakes.dart';
import '../support/motion_sim.dart';

final _degPerMeter =
    1 / (6371000 * math.pi / 180 * math.cos(48 * math.pi / 180));

/// [legs] metres east (positive) or west along 48° N at 25 km/h, a point a
/// second, from 08:20 UTC, up [grade] %; [power] on every point if given;
/// with [motion] the phone's forward force for the slope on each point.
List<TrackPoint> ride(List<double> legs,
    {int? power, double grade = 0, bool motion = false, bool heights = true}) {
  final out = <TrackPoint>[];
  var lon = 11.0, alt = 500.0;
  final sine = math.sin(math.atan(grade / 100));
  var t = DateTime.utc(2026, 12, 12, 8, 20);
  const mps = 25 / 3.6;
  void add() => out.add(TrackPoint(
        id: out.length + 1,
        trackId: 1,
        time: t,
        latitude: 48,
        longitude: lon,
        altitude: heights ? alt : null,
        speedMps: mps,
        power: power,
        motionForward: motion && out.isNotEmpty ? 9.80665 * sine : null,
      ));
  add();
  for (final meters in legs) {
    for (var s = 0; s < (meters.abs() / mps).round(); s++) {
      lon += meters.sign * mps * _degPerMeter;
      alt += mps * sine;
      t = t.add(const Duration(seconds: 1));
      add();
    }
  }
  return out;
}

final _track = Track(
  id: 1,
  name: 'Ride',
  startedAt: DateTime.utc(2026, 12, 12, 8, 20),
  endedAt: DateTime.utc(2026, 12, 12, 8, 50),
  distanceMeters: 10000,
  durationSeconds: 1440,
  avgSpeedMps: 25 / 3.6,
  maxSpeedMps: 25 / 3.6,
  bikeProfileId: 'b',
  pointsPurged: false,
);

RideWeatherEntry easterly(List<TrackPoint> points) {
  final places = rideWeatherPlaces(rideSamplesOf(points));
  final f = HourlyForecast(
    times: [for (var h = 8; h <= 11; h++) DateTime.utc(2026, 12, 12, h)],
    temperatureC: List.filled(4, 15),
    precipitationMm: List.filled(4, 0),
    snowfallCm: List.filled(4, 0),
    probabilityPercent: List.filled(4, null),
    weatherCode: List.filled(4, 3),
    windKmh: List.filled(4, 20),
    windFromDegrees: List.filled(4, 90),
  );
  return RideWeatherEntry(
      fetched: true, weather: RideWeather(places, [for (final _ in places) f]));
}

void main() {
  Future<void> pump(
    WidgetTester tester,
    List<TrackPoint> points, {
    RideWeatherEntry entry = RideWeatherEntry.missing,
    BikeSettings bike = const BikeSettings(kind: BikeKind.road, weightKg: 9),
    AppSettings app = const AppSettings(),
    WheelLog wheels = WheelLog.empty,
    Map<String, MountCalibration>? mounts,
  }) async {
    await tester.pumpWidget(ProviderScope(
      key: UniqueKey(),
      overrides: [
        mountCalibrationStoreProvider
            .overrideWithValue(MemoryMountCalibrationStore(mounts)),
        wheelLogStoreProvider.overrideWithValue(MemoryWheelLogStore(wheels)),
        rideWeatherProvider(1).overrideWith((ref) => Stream.value(entry)),
        settingsStoreProvider.overrideWithValue(FakeSettingsStore(app)),
        bikeProfilesStoreProvider.overrideWithValue(FakeBikeProfilesStore(
            BikeProfilesState(profiles: [
          BikeProfile(id: 'b', name: 'Road', colorArgb: 1, settings: bike),
          const BikeProfile(id: 'other', name: 'City', colorArgb: 2),
        ], activeId: 'other'))),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: RidePowerCard(track: _track, points: points),
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
  }

  String text(WidgetTester tester, String key) =>
      tester.widget<Text>(find.byKey(Key(key))).data!;
  // A tile's value, like the Stats tab's other numbers.
  String tile(WidgetTester tester, String key) =>
      tester.widget<MetricTile>(find.byKey(Key(key))).value;
  String w5(double w) => '${(w / 5).round() * 5}';

  double flat(double mass, BikeKind kind,
          {double headwind = 0, BikeTyre? tyre}) =>
      powerParts(
        speedMps: 25 / 3.6,
        massKg: mass,
        cdaM2: kind.cdaM2,
        crr: tyre?.crr ?? kind.crr,
        headwindMps: headwind,
        densityKgM3: airDensity(temperatureC: 15, altitudeMeters: 500),
      ).pedalW;

  testWidgets('flat, still air: the ride\'s bike (not the active one), the '
      'model\'s watts, the work and what it went into', (tester) async {
    final points = ride([10000]);
    await pump(tester, points);
    final w = flat(84, BikeKind.road);
    expect(tile(tester, 'ridePowerAverage'), w5(w));
    final kj = int.parse(tile(tester, 'ridePowerWork'));
    final kcal = int.parse(tile(tester, 'ridePowerKcal'));
    expect(kj, closeTo(w * 1440 / 1000, 2)); // 24 min at ~91 W
    // The same number, rightly — and the card says why.
    expect(kcal, closeTo(kj / 0.24 / 4.184, 1));
    expect(text(tester, 'ridePowerKcalNote'), contains('a quarter'));
    expect(text(tester, 'ridePowerKcalNote'), contains('4.184 kJ'));
    // Tiles like the Stats tab's others: same widget, same height.
    for (final key in ['ridePowerAverage', 'ridePowerWork', 'ridePowerKcal']) {
      expect(tester.getSize(find.byKey(Key(key))).height, StatGrid.rowHeight);
    }
    expect(
        tester.widget<MetricTile>(find.byKey(const Key('ridePowerKcal'))).unit,
        'kcal burnt');
    expect(text(tester, 'ridePowerInto'), startsWith('Into: air 7'));
    expect(text(tester, 'ridePowerInto'), isNot(contains('climbing')));
    expect(
        text(tester, 'ridePowerMade'),
        startsWith('You 75 kg + bike 9 kg, road bike · gradient from the GPS '
            'heights · no wind (no weather for this ride).'));
    // 24 minutes of the same: every best effort is it.
    for (final s in [60, 300, 1200]) {
      expect(tile(tester, 'ridePowerBest_$s'), w5(w), reason: '$s s');
    }
    expect(
        tester.widget<MetricTile>(find.byKey(const Key('ridePowerBest_300'))).label,
        'Best 5 min');
  });

  testWidgets('the phone\'s motion sensors give the gradient, their zero '
      'checked against the heights; without heights the bike\'s learned zero',
      (tester) async {
    String made() => tester.widget<Text>(find.byKey(const Key('ridePowerMade'))).data!;
    await pump(tester, ride([6000], grade: 4));
    final fromHeights = tile(tester, 'ridePowerAverage');
    expect(made(), contains('gradient from the GPS heights'));

    await pump(tester, ride([6000], grade: 4, motion: true));
    expect(made(), contains('gradient from the phone\'s motion sensors (their '
        'zero checked against the GPS heights)'));
    int avg() => int.parse(tile(tester, 'ridePowerAverage'));
    final heightsAvg = int.parse(fromHeights);
    expect(avg(), closeTo(heightsAvg, 10));

    // No heights: the motion alone, with the zero the bike learned (set up
    // before this ride).
    final phone = SimPhone();
    final mount = MountCalibration.fromReadings(phone.still(0), phone.still(0),
        at: DateTime.utc(2026, 12, 1));
    await pump(tester, ride([6000], grade: 4, motion: true, heights: false),
        mounts: {'b': mount});
    expect(made(), contains('gradient from the phone\'s motion sensors ·'));
    expect(avg(), closeTo(heightsAvg, 10));
    await pump(tester, ride([6000], grade: 4, heights: false));
    expect(made(), contains('no heights: flat'));
    expect(avg(), lessThan(heightsAvg - 100));

    // A zero the bike learned (the phone reading 3 % too steep) is taken
    // off — but only if the mount was set up before the ride: set up again
    // later, the phone may sit differently now.
    final learned = mount.withOffset(0.03, 0.003);
    await pump(tester, ride([6000], grade: 4, motion: true, heights: false),
        mounts: {'b': learned});
    // 3 % of the climb less: 84 kg × g × 0.03 × 6.94 m/s / 0.97 ≈ 177 W.
    expect(avg(), closeTo(heightsAvg - 177, 15));
    final later = MountCalibration.fromJson({
      ...learned.toJson(),
      'at': _track.endedAt!.add(const Duration(days: 1)).millisecondsSinceEpoch,
    });
    await pump(tester, ride([6000], grade: 4, motion: true, heights: false),
        mounts: {'b': later});
    expect(avg(), closeTo(heightsAvg, 10));
  });

  testWidgets('a short ride: only the best efforts that fit', (tester) async {
    await pump(tester, ride([2000])); // under 5 minutes
    expect(find.byKey(const Key('ridePowerBest_60')), findsOneWidget);
    expect(find.byKey(const Key('ridePowerBest_300')), findsNothing);
    await pump(tester, ride([300])); // 43 s
    expect(find.byKey(const Key('ridePowerBest_60')), findsNothing);
    expect(find.byKey(const Key('ridePowerAverage')), findsOneWidget);
  });

  testWidgets('with the ride\'s wind: out into an easterly and back with it '
      'costs more than still air', (tester) async {
    final points = ride([5000, -5000]);
    await pump(tester, points, entry: easterly(points));
    final w = 20 / 3.6 * kWindAtRider;
    final want =
        (flat(84, BikeKind.road, headwind: w) +
                flat(84, BikeKind.road, headwind: -w)) /
            2;
    expect(tile(tester, 'ridePowerAverage'), w5(want));
    expect(text(tester, 'ridePowerMade'), contains('the ride\'s wind'));
  });

  testWidgets('the ride\'s bike\'s tyres: spikes roll harder, and say so',
      (tester) async {
    final points = ride([10000]);
    await pump(tester, points,
        bike: const BikeSettings(
            kind: BikeKind.gravel, weightKg: 10, tyre: BikeTyre.studded));
    final w = flat(85, BikeKind.gravel, tyre: BikeTyre.studded);
    expect(w, greaterThan(flat(85, BikeKind.gravel) + 30));
    expect(tile(tester, 'ridePowerAverage'), w5(w));
    expect(text(tester, 'ridePowerMade'),
        startsWith('You 75 kg + bike 10 kg, gravel bike, spiked tyres · '));
  });

  testWidgets('the wheels the ride was ridden on, not the ones on now',
      (tester) async {
    const winter = WheelSet(
        id: 'winter',
        bikeId: 'b',
        name: 'Winter',
        tyre: BikeTyre.studded,
        extraWeightKg: 1,
        clock: '1@w');
    const summer = WheelSet(id: 'summer', bikeId: 'b', name: 'Summer',
        clock: '1@w');
    final points = ride([10000]);
    // The ride: 12 Dec, 08:20-08:50 UTC.
    WheelLog log(DateTime summerOn) => WheelLog.empty
        .putSet(winter)
        .putSet(summer)
        .putEvent(WheelEvent(
            id: 'e1', setId: 'winter', at: DateTime.utc(2026, 12, 1),
            clock: '1@w'))
        .putEvent(
            WheelEvent(id: 'e2', setId: 'summer', at: summerOn, clock: '1@w'));
    const gravel = BikeSettings(kind: BikeKind.gravel, weightKg: 10);

    // Summer wheels back on the day after: the ride was on the spikes.
    await pump(tester, points,
        bike: gravel, wheels: log(DateTime.utc(2026, 12, 13)));
    final spiked = flat(86, BikeKind.gravel, tyre: BikeTyre.studded);
    expect(tile(tester, 'ridePowerAverage'), w5(spiked));
    expect(text(tester, 'ridePowerMade'),
        startsWith('You 75 kg + bike 11 kg, gravel bike, Winter (spiked '
            'tyres) · '));

    // Put on during the ride (logged on the way): the ride counts as on them.
    await pump(tester, points,
        bike: gravel, wheels: log(DateTime.utc(2026, 12, 12, 8, 40)));
    final plain = flat(85, BikeKind.gravel);
    expect(tile(tester, 'ridePowerAverage'), w5(plain));
    expect(text(tester, 'ridePowerMade'),
        startsWith('You 75 kg + bike 10 kg, gravel bike, Summer (typical '
            'tyres) · '));
  });

  testWidgets('the bike\'s typical weight, in lb with imperial units',
      (tester) async {
    await pump(tester, ride([2000]),
        bike: const BikeSettings(kind: BikeKind.city),
        app: const AppSettings(units: UnitSystem.imperial));
    expect(text(tester, 'ridePowerMade'),
        startsWith('You 165 lb + bike 37 lb (typical), city / upright'));
  });

  testWidgets('with a power meter: the estimate still, the meter\'s own '
      'numbers only in the grid above', (tester) async {
    final points = ride([2000], power: 180);
    await pump(tester, points);
    expect(find.byKey(const Key('ridePowerAverage')), findsOneWidget);
    expect(find.textContaining('power meter'), findsNothing);
  });

  testWidgets('a car ride: says so instead of thousands of watts',
      (tester) async {
    // 120 km/h: ride() steps at 25 km/h; the points just say faster.
    final car = [
      for (final p in ride([20000])) p.copyWith(speedMps: const Value(120 / 3.6)),
    ];
    await pump(tester, car);
    expect(find.byKey(const Key('ridePowerCard')), findsNothing);
    expect(find.byKey(const Key('ridePowerImplausible')), findsOneWidget);
  });

  testWidgets('a ride that never moved: no card', (tester) async {
    await pump(tester, ride([]));
    expect(find.byKey(const Key('ridePowerCard')), findsNothing);
  });

  test('shares add up; acceleration and climbing only when there', () {
    const p = RidePower(
      workJoules: 100000,
      movingSeconds: 1000,
      into: PowerParts(
          climbW: 30000, rollingW: 20000, airW: 50000, accelerationW: 0),
      withWind: true,
      withGrade: true,
    );
    expect(p.avgWatts, 100);
    final s = p.shares!;
    expect(s.climb + s.rolling + s.air + s.acceleration, closeTo(1, 1e-12));
    expect(s.air, 0.5);
  });
}
