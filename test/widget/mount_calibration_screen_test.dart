import 'package:cycle/core/motion/motion_sample.dart';
import 'package:cycle/core/motion/motion_service.dart';
import 'package:cycle/core/motion/mount_calibration.dart';
import 'package:cycle/features/motion/application/motion_providers.dart';
import 'package:cycle/features/motion/presentation/mount_calibration_screen.dart';
import 'package:cycle/features/settings/application/bike_profile_providers.dart';
import 'package:cycle/features/settings/application/settings_providers.dart';
import 'package:cycle/features/settings/presentation/bike_settings_screen.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../support/fakes.dart';
import '../support/motion_sim.dart';

void main() {
  final phone = SimPhone(tiltDegrees: 55);
  late FakeMotionService motion;
  late MemoryMountCalibrationStore store;
  var t = DateTime.utc(2026, 12, 18, 10);

  Future<void> pump(
    WidgetTester tester, {
    Map<String, MountCalibration>? calibrations,
    Widget? home,
  }) async {
    motion = FakeMotionService();
    addTearDown(motion.dispose);
    store = MemoryMountCalibrationStore(calibrations);
    final router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (_, _) =>
              home ?? const MountCalibrationScreen(bikeId: 'bike'),
        ),
        GoRoute(
          path: '/bike-profiles/:id/mount',
          builder: (_, s) =>
              MountCalibrationScreen(bikeId: s.pathParameters['id']!),
        ),
      ],
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          motionServiceProvider.overrideWithValue(motion),
          mountCalibrationStoreProvider.overrideWithValue(store),
          bikeProfilesStoreProvider.overrideWithValue(
            FakeBikeProfilesStore(oneBike()),
          ),
          settingsStoreProvider.overrideWithValue(FakeSettingsStore()),
        ],
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// [n] seconds of the phone reading [force].
  Future<void> hold(WidgetTester tester, Vec3 force, {int n = 3}) async {
    for (var i = 0; i < n; i++) {
      t = t.add(const Duration(seconds: 1));
      motion.emit(MotionSample(time: t, force: force, rotation: Vec3.zero));
      await tester.pump();
    }
    await tester.pumpAndSettle();
  }

  testWidgets('measure, turn the bike round, measure again: set up, and the '
      'floor\'s slope cancelled', (tester) async {
    await pump(tester);
    expect(motion.listening, isFalse); // nothing until asked
    expect(
      find.textContaining('1. Put the phone in its mount'),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const Key('mountMeasure')));
    await tester.pump();
    expect(motion.listening, isTrue);
    expect(find.text('Hold still… 0 of 3 s'), findsOneWidget);
    await hold(tester, phone.still(2), n: 2);
    expect(find.text('Hold still… 2 of 3 s'), findsOneWidget);
    await hold(tester, phone.still(2), n: 1);
    expect(find.textContaining('2. Now turn the bike round'), findsOneWidget);
    expect(store.calibrations, isEmpty);

    // Samples between the steps don't count.
    await hold(tester, phone.still(-2), n: 4);
    expect(store.calibrations, isEmpty);
    await tester.tap(find.byKey(const Key('mountMeasure')));
    await tester.pump();
    await hold(tester, phone.still(-2));
    final c = store.calibrations['bike']!;
    expect(c.floorSlopePercent, closeTo(2, 0.01));
    expect(c.tiltDegrees, closeTo(55, 0.01));
    expect(find.byKey(const Key('mountResult')), findsOneWidget);
    expect(
      find.textContaining(
        'The phone leans back 55°; the floor sloped '
        '2.0 %',
      ),
      findsOneWidget,
    );
    expect(find.byKey(const Key('mountMeasure')), findsNothing);
    expect(find.byKey(const Key('mountRemove')), findsOneWidget);
  });

  testWidgets('a narrow phone (320 dp): the progress goes below the button, '
      'nothing overflows', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await pump(tester);
    final measure = find.byKey(const Key('mountMeasure'));
    await tester.scrollUntilVisible(measure, 100);
    await tester.pumpAndSettle();
    await tester.tap(measure);
    await tester.pump();
    await hold(tester, phone.still(1));
    await tester.scrollUntilVisible(measure, 100);
    await tester.pumpAndSettle();
    await tester.tap(measure);
    await tester.pump();
    await hold(tester, phone.still(-1), n: 1);
    expect(find.text('Hold still… 1 of 3 s'), findsOneWidget);
    expect(find.text('Measure again'), findsOneWidget);
  });

  testWidgets('a jolt restarts the count; readings that can\'t be one mount '
      'are refused', (tester) async {
    await pump(tester);
    await tester.tap(find.byKey(const Key('mountMeasure')));
    await tester.pump();
    await hold(tester, phone.still(0), n: 2);
    await hold(tester, phone.still(0) * 1.3, n: 1);
    expect(find.text('Hold still… 0 of 3 s'), findsOneWidget);
    await hold(tester, phone.still(0));
    expect(find.textContaining('2. Now turn the bike round'), findsOneWidget);
    // The phone was moved in its mount before the second reading.
    await tester.tap(find.byKey(const Key('mountMeasure')));
    await tester.pump();
    await hold(tester, SimPhone(tiltDegrees: 10).still(0));
    expect(find.byKey(const Key('mountError')), findsOneWidget);
    expect(find.textContaining('Start again'), findsWidgets);
    expect(
      find.textContaining('1. Put the phone in its mount'),
      findsOneWidget,
    );
    expect(store.calibrations, isEmpty);
  });

  testWidgets('no readings from the sensors: said so', (tester) async {
    MountCalibrationScreen.noSensorsAfter = const Duration(seconds: 2);
    addTearDown(
      () => MountCalibrationScreen.noSensorsAfter = const Duration(seconds: 5),
    );
    await pump(tester);
    await tester.tap(find.byKey(const Key('mountMeasure')));
    await tester.pump(const Duration(seconds: 3));
    expect(
      find.textContaining('No readings from the phone\'s motion sensors'),
      findsOneWidget,
    );
    expect(find.byKey(const Key('mountMeasure')), findsOneWidget);
  });

  testWidgets('set up already: what it learned, and remove', (tester) async {
    final c = MountCalibration.fromReadings(
      phone.still(1),
      phone.still(-1),
      at: DateTime.utc(2026, 12, 1),
    ).withOffset(0.006, 0.003);
    await pump(tester, calibrations: {'bike': c});
    expect(
      find.textContaining('zero +0.6 % ± 0.3 %, learned on rides'),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const Key('mountRemove')));
    await tester.pumpAndSettle();
    expect(store.calibrations, isEmpty);
    expect(find.byKey(const Key('mountRemove')), findsNothing);
  });

  testWidgets('the bike settings\' row says whether it\'s set up and opens '
      'it', (tester) async {
    await pump(tester, home: const BikeSettingsScreen(bikeId: 'bike'));
    final row = find.byKey(const Key('bikeMountTile'));
    await tester.scrollUntilVisible(row, 200);
    expect(
      find.descendant(
        of: row,
        matching: find.textContaining(
          'Not set up: the gradient '
          'comes from the GPS heights',
        ),
      ),
      findsOneWidget,
    );
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(find.byType(MountCalibrationScreen), findsOneWidget);
    await tester.tap(find.byKey(const Key('mountMeasure')));
    await tester.pump();
    await hold(tester, phone.still(3));
    await tester.tap(find.byKey(const Key('mountMeasure')));
    await tester.pump();
    await hold(tester, phone.still(-3));
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: row,
        matching: find.textContaining(
          'Set up: the phone\'s motion '
          'sensors give the gradient (its zero is checked against the '
          'GPS heights on rides)',
        ),
      ),
      findsOneWidget,
    );
  });
}
