import 'package:cycle/core/metrics/power_estimate.dart';
import 'package:cycle/core/models/bike_kind.dart';
import 'package:cycle/core/models/bike_profile.dart';
import 'package:cycle/core/models/bike_settings.dart';
import 'package:cycle/core/models/bike_tyre.dart';
import 'package:cycle/core/models/wheel_log.dart';
import 'package:cycle/core/sensors/sensor_service.dart';
import 'package:cycle/core/services/bike_profiles/bike_profiles_state.dart';
import 'package:cycle/core/services/bike_profiles/wheel_log_store.dart';
import 'package:cycle/core/services/settings/app_settings.dart';
import 'package:cycle/features/power/application/power_providers.dart';
import 'package:cycle/features/power/presentation/power_info_sheet.dart';
import 'package:cycle/features/routing/application/follow_route_providers.dart';
import 'package:cycle/features/sensors/application/sensor_providers.dart';
import 'package:cycle/features/settings/application/bike_profile_providers.dart';
import 'package:cycle/features/settings/application/settings_providers.dart';
import 'package:cycle/features/weather/application/weather_providers.dart';
import 'package:cycle/features/wheels/application/wheel_providers.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../support/fakes.dart';

class _Power extends LivePowerController {
  _Power(this.fixed);
  final PowerEstimate? fixed;
  @override
  PowerEstimate? build() => fixed;
}

class _Weather extends WeatherController {
  @override
  WeatherState build() => const WeatherState(WeatherStatus.loading);
}

PowerEstimate _riding({
  double climbW = 100,
  double airW = 52,
  double speedMps = 25 / 3.6,
  double? grade = 3,
  GradeSource? source,
  double? headwind = 2,
}) =>
    PowerEstimate(
      PowerParts(climbW: climbW, rollingW: 30, airW: airW, accelerationW: 0),
      PowerInputs(
        speedMps: speedMps,
        massKg: 87,
        cdaM2: 0.38,
        crr: 0.006,
        gradePercent: grade,
        gradeSource: grade == null ? null : source ?? GradeSource.gps,
        headwindMps: headwind,
      ),
    );

void main() {
  late FakeSettingsStore settings;
  late ProviderContainer container;

  Future<void> show(
    WidgetTester tester,
    PowerEstimate? e, {
    AppSettings app = const AppSettings(),
    int? routeGrade,
    SensorSnapshot snapshot = const SensorSnapshot(),
    BikeSettings? bike,
    WheelLog wheels = WheelLog.empty,
  }) async {
    settings = FakeSettingsStore(app);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(ProviderScope(
      key: UniqueKey(),
      overrides: [
        livePowerProvider.overrideWith(() => _Power(e)),
        currentWeatherProvider.overrideWith(_Weather.new),
        routeGradeProvider.overrideWith((ref) => routeGrade),
        sensorSnapshotProvider.overrideWith((ref) => Stream.value(snapshot)),
        settingsStoreProvider.overrideWithValue(settings),
        wheelLogStoreProvider.overrideWithValue(MemoryWheelLogStore(wheels)),
        bikeProfilesStoreProvider.overrideWithValue(FakeBikeProfilesStore(
            BikeProfilesState(profiles: [
          BikeProfile(id: 'b', name: 'Bike', colorArgb: 1, settings: bike),
        ], activeId: 'b'))),
      ],
      child: const MaterialApp(home: Scaffold(body: PowerInfoSheet())),
    ));
    await tester.pumpAndSettle();
    container =
        ProviderScope.containerOf(tester.element(find.byType(PowerInfoSheet)));
  }

  String text(WidgetTester tester, String key) =>
      tester.widget<Text>(find.byKey(Key(key))).data!;
  String part(WidgetTester tester, String name) => tester
      .widgetList<Text>(find.descendant(
          of: find.byKey(Key('powerPart_$name')), matching: find.byType(Text)))
      .last
      .data!;

  testWidgets('riding: the estimate to 5 W, where it goes, what it\'s made '
      'from', (tester) async {
    await show(tester, _riding());
    // (100 + 30 + 52) / 0.97 = 187.6
    expect(text(tester, 'powerHeadline'), '~190 W');
    expect(part(tester, 'climb'), '100 W');
    expect(part(tester, 'air'), '52 W');
    expect(part(tester, 'rolling'), '30 W');
    expect(part(tester, 'acceleration'), '0 W');
    expect(part(tester, 'drivetrain'), '6 W');
    expect(
        text(tester, 'powerInputs'),
        '25 km/h, gradient 3 % (from the GPS). 7 km/h of wind against you '
        'at your height.');
    expect(find.text('You: 75 kg'), findsOneWidget);
    expect(find.text('Bike: Gravel bike, typical tyres, 10 kg (typical)'),
        findsOneWidget);
    expect(find.textContaining('rolling resistance 0.0055'), findsOneWidget);
    expect(find.byKey(const Key('powerMetered')), findsNothing);
  });

  testWidgets('the wheel set on the bike: its name, tyres and weight',
      (tester) async {
    await show(tester, _riding(),
        bike: const BikeSettings(
            kind: BikeKind.gravel, weightKg: 10, tyre: BikeTyre.gravel),
        wheels: WheelLog.empty
            .putSet(const WheelSet(
                id: 'w',
                bikeId: 'b',
                name: 'Winter wheels',
                tyre: BikeTyre.studded,
                extraWeightKg: 1,
                clock: '1@w'))
            .putEvent(WheelEvent(
                id: 'e', setId: 'w', at: DateTime(2026, 12, 1), clock: '1@w')));
    expect(
        find.text('Bike: Gravel bike, Winter wheels (spiked tyres), 11 kg'),
        findsOneWidget);
    expect(find.textContaining('rolling resistance 0.0130'), findsOneWidget);
  });

  testWidgets('the bike\'s own tyres', (tester) async {
    await show(tester, _riding(),
        bike: const BikeSettings(
            kind: BikeKind.trekking, weightKg: 13, tyre: BikeTyre.studded));
    expect(find.text('Bike: Trekking / fitness, spiked tyres, 13 kg'),
        findsOneWidget);
    expect(
        find.textContaining(
            'Drag area 0.42 m², rolling resistance 0.0130'),
        findsOneWidget);
  });

  testWidgets('downhill with the wind behind: the parts that help are '
      'negative, the legs put in nothing', (tester) async {
    await show(
        tester,
        _riding(
            climbW: -400,
            airW: -10,
            headwind: -3,
            grade: -8,
            source: GradeSource.route),
        routeGrade: -8);
    expect(text(tester, 'powerHeadline'), '~0 W');
    expect(part(tester, 'climb'), '−400 W');
    expect(part(tester, 'air'), '−10 W');
    expect(
        text(tester, 'powerInputs'),
        '25 km/h, gradient -8 % (the route\'s). 11 km/h of wind behind you '
        'at your height.');
  });

  testWidgets('the gradient from the phone\'s motion sensors', (tester) async {
    await show(tester, _riding(grade: 4.4, source: GradeSource.motion));
    expect(
        text(tester, 'powerInputs'),
        '25 km/h, gradient 4 % (from the phone\'s motion sensors). 7 km/h of '
        'wind against you at your height.');
  });

  testWidgets('a wind across: hardly any of it along the way', (tester) async {
    await show(tester, _riding(headwind: 0.3));
    expect(
        text(tester, 'powerInputs'),
        '25 km/h, gradient 3 % (from the GPS). The wind is across: hardly any '
        'of it along the way.');
  });

  testWidgets('no gradient, no wind', (tester) async {
    await show(tester, _riding(grade: null, headwind: null));
    expect(
        text(tester, 'powerInputs'),
        '25 km/h, gradient not known (counted as flat — the GPS gradient '
        'needs a ride). Still air (no wind data).');
  });

  testWidgets('standing; no speed yet', (tester) async {
    await show(tester, _riding(speedMps: 0.2));
    expect(text(tester, 'powerHeadline'), 'Standing: 0 W');
    expect(find.byKey(const Key('powerPart_climb')), findsNothing);
    await show(tester, null);
    expect(text(tester, 'powerHeadline'), 'Waiting for a speed');
    expect(find.byKey(const Key('powerInputs')), findsNothing);
  });

  testWidgets('a power meter\'s reading beside it', (tester) async {
    await show(tester, _riding(), snapshot: const SensorSnapshot(power: 212));
    expect(text(tester, 'powerMetered'), 'Your power meter: 212 W');
  });

  testWidgets('your weight: changed from here; in lb with imperial units',
      (tester) async {
    await show(tester, _riding());
    await tester.tap(find.byKey(const Key('powerRiderWeight')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('riderWeightField')), '68');
    await tester.tap(find.byKey(const Key('riderWeightFieldSave')));
    await tester.pumpAndSettle();
    expect(container.read(settingsProvider).riderWeightKg, 68);
    expect(find.text('You: 68 kg'), findsOneWidget);

    await show(tester, _riding(),
        app: const AppSettings(units: UnitSystem.imperial));
    expect(find.text('You: 165 lb'), findsOneWidget);
    await tester.tap(find.byKey(const Key('powerRiderWeight')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('riderWeightField')), '150');
    await tester.tap(find.byKey(const Key('riderWeightFieldSave')));
    await tester.pumpAndSettle();
    expect(container.read(settingsProvider).riderWeightKg,
        closeTo(68.04, 0.01));
  });

  testWidgets('a weight out of range changes nothing', (tester) async {
    await show(tester, _riding());
    await tester.tap(find.byKey(const Key('powerRiderWeight')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('riderWeightField')), '7');
    await tester.tap(find.byKey(const Key('riderWeightFieldSave')));
    await tester.pumpAndSettle();
    expect(container.read(settingsProvider).riderWeightKg, 75);
  });
}
