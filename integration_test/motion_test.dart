import 'dart:math' as math;

import 'package:cycle/app.dart';
import 'package:cycle/core/db/database.dart';
import 'package:cycle/core/metrics/power_estimate.dart';
import 'package:cycle/core/models/bike_kind.dart';
import 'package:cycle/core/models/bike_settings.dart';
import 'package:cycle/core/models/geo_sample.dart';
import 'package:cycle/core/models/home_layout.dart';
import 'package:cycle/core/motion/motion_sample.dart';
import 'package:cycle/core/motion/motion_service.dart';
import 'package:cycle/core/services/recording_foreground_service.dart';
import 'package:cycle/core/services/settings/app_settings.dart';
import 'package:cycle/core/weather/open_meteo.dart';
import 'package:cycle/features/dashboard/application/ride_providers.dart';
import 'package:cycle/features/motion/application/motion_providers.dart';
import 'package:cycle/features/motion/presentation/mount_calibration_screen.dart';
import 'package:cycle/features/power/application/power_providers.dart';
import 'package:cycle/features/power/presentation/power_info_sheet.dart';
import 'package:cycle/features/sensors/application/sensor_providers.dart';
import 'package:cycle/features/settings/application/bike_profile_providers.dart';
import 'package:cycle/features/settings/application/settings_providers.dart';
import 'package:cycle/features/weather/application/weather_providers.dart';
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';

import '../test/support/fakes.dart';
import '../test/support/motion_sim.dart';

/// The motion-sensor gradient on the real app: the bike's mount set up in
/// its settings (a reading, the bike turned round, another — the floor
/// sloping 3 %), then a ride up a 6 % hill whose GPS fixes have no heights
/// (so only the phone knows the slope): GRADE and POWER from the motion
/// sensors, the POWER sheet naming them; the phone taken out of its mount:
/// back to "no gradient"; the ride's points carry the forward force and its
/// power card says what it's made of.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  Future<void> tapVisible(WidgetTester tester, Finder f) async {
    await tester.scrollUntilVisible(
      f,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.ensureVisible(f);
    await tester.pumpAndSettle();
    await tester.tap(f);
    await tester.pumpAndSettle();
  }

  testWidgets(
    'set up the mount, ride a hill the GPS heights don\'t show: GRADE and '
    'POWER from the phone; out of the mount: not',
    (tester) async {
      final location = FakeLocationService();
      final sensors = FakeSensorService();
      final motion = FakeMotionService();
      final db = AppDatabase(NativeDatabase.memory());
      final mounts = MemoryMountCalibrationStore();
      final bikes = FakeBikeProfilesStore(
        oneBike(
          const BikeSettings(
            kind: BikeKind.road,
            weightKg: 9,
            homeLayout: HomeLayout(
              top: [
                [HomeTile.speed, HomeTile.time],
              ],
              bottom: [
                [HomeTile.rideProfile],
                [HomeTile.distance, HomeTile.estPower, HomeTile.grade],
              ],
            ),
          ),
        ),
      );
      addTearDown(location.dispose);
      addTearDown(sensors.dispose);
      addTearDown(motion.dispose);
      addTearDown(db.close);
      var clock = DateTime.now().toUtc();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            locationServiceProvider.overrideWithValue(location),
            sensorServiceProvider.overrideWithValue(sensors),
            motionServiceProvider.overrideWithValue(motion),
            mountCalibrationStoreProvider.overrideWithValue(mounts),
            screenWakeServiceProvider.overrideWithValue(
              RecordingScreenWakeService(),
            ),
            appDatabaseProvider.overrideWithValue(db),
            recordingForegroundServiceProvider.overrideWithValue(
              const NoopRecordingForegroundService(),
            ),
            settingsStoreProvider.overrideWithValue(
              FakeSettingsStore(
                const AppSettings(continueRideWithinMinutes: 0),
              ),
            ),
            bikeProfilesStoreProvider.overrideWithValue(bikes),
            powerClockProvider.overrideWithValue(() => clock),
            // No weather (still air): nothing goes out from the test.
            weatherClientProvider.overrideWithValue(
              OpenMeteoClient(
                client: MockClient((_) async => http.Response('', 503)),
              ),
            ),
          ],
          child: const CycleApp(),
        ),
      );
      await tester.pumpAndSettle();
      // In the app main() listens to it; here the test does.
      final container = ProviderScope.containerOf(
        tester.element(find.byType(CycleApp)),
      );
      container.listen(motionTrackingProvider, (_, _) {});
      expect(motion.listening, isFalse); // no bike set up: no sensors

      // Settings → the bike's settings → Gradient from the phone.
      await tester.tap(find.byKey(const Key('openSettingsButton')));
      await tester.pumpAndSettle();
      await tapVisible(tester, find.byKey(const Key('activeBikeSettingsTile')));
      await tapVisible(tester, find.byKey(const Key('bikeMountTile')));
      expect(find.byType(MountCalibrationScreen), findsOneWidget);

      final phone = SimPhone(tiltDegrees: 60);
      var t = clock;
      Future<void> hold(double floorPercent) async {
        for (var i = 0; i < 3; i++) {
          t = t.add(const Duration(seconds: 1));
          motion.emit(
            MotionSample(
              time: t,
              force: phone.still(floorPercent),
              rotation: Vec3.zero,
            ),
          );
          await tester.pump(const Duration(milliseconds: 50));
        }
        await tester.pumpAndSettle();
      }

      await tester.tap(find.byKey(const Key('mountMeasure')));
      await tester.pump();
      await hold(3);
      expect(find.textContaining('2. Now turn the bike round'), findsOneWidget);
      await tester.tap(find.byKey(const Key('mountMeasure')));
      await tester.pump();
      await hold(-3);
      expect(
        find.textContaining(
          'The phone leans back 60°; the floor sloped '
          '3.0 %',
        ),
        findsOneWidget,
      );
      expect(mounts.calibrations.keys, ['bike']);
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(
        find.textContaining(
          'Set up: the phone\'s motion sensors give the '
          'gradient',
        ),
        findsOneWidget,
      );
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(motion.listening, isTrue); // the active bike is set up now

      // Riding at 7 m/s up 6 %, a fix a second without a height, and the
      // phone's motion with it.
      const lat = 43.7384, lon = 7.4246;
      final mLon = 111320 * math.cos(lat * math.pi / 180);
      final sim = SimRide(phone, start: t);
      Future<void> ride(
        int seconds, {
        double grade = 0,
        SimPhone? holding,
      }) async {
        for (var i = 0; i < seconds; i++) {
          sim.speed = 7;
          final s = sim.step(gradePercent: grade);
          // In the hand: its own angle, nothing like the mount's.
          final sample = holding == null
              ? s
              : MotionSample(
                  time: s.time,
                  force: holding.still(grade),
                  rotation: Vec3.zero,
                );
          clock = sim.time;
          location.emit(
            GeoSample(
              latitude: lat,
              longitude: lon + sim.distance / mLon,
              time: clock,
              speedMps: 7,
              accuracyMeters: 4,
            ),
          );
          await tester.pump(const Duration(milliseconds: 30));
          motion.emit(sample);
          await tester.pump(const Duration(milliseconds: 30));
        }
        await tester.pumpAndSettle();
      }

      String grade() =>
          tester.widget<Text>(find.byKey(const Key('rideProfileGrade'))).data!;
      Finder inGrade(String text) => find.descendant(
        of: find.byKey(const Key('gradeTile')),
        matching: find.text(text),
      );
      final power = find.byKey(const Key('estPowerTile'));
      double shownPower() => double.parse(
        tester
            .widgetList<Text>(
              find.descendant(of: power, matching: find.byType(Text)),
            )
            .map((t) => t.data ?? '')
            .firstWhere((t) => RegExp(r'^\d+$').hasMatch(t)),
      );

      await ride(5);
      await tester.tap(find.byKey(const Key('rideTimeTile')));
      await tester.pumpAndSettle();
      await ride(30, grade: 6);
      expect(grade(), '6');
      expect(inGrade('6'), findsOneWidget);
      expect(inGrade('phone'), findsOneWidget);
      final want = powerParts(
        speedMps: 7,
        massKg: 75 + 9,
        cdaM2: BikeKind.road.cdaM2,
        crr: BikeKind.road.crr,
        gradePercent: 6,
      ).pedalW; // ~530 W
      expect(shownPower(), closeTo(want, 15));

      await tester.tap(power);
      await tester.pumpAndSettle();
      expect(find.byType(PowerInfoSheet), findsOneWidget);
      expect(
        find.textContaining(
          'gradient 6 % (from the phone\'s motion '
          'sensors)',
        ),
        findsOneWidget,
      );
      Navigator.of(tester.element(find.byType(PowerInfoSheet))).pop();
      await tester.pumpAndSettle();

      // Taken out of the mount (in the hand, sideways): no gradient known —
      // the GPS has no heights here.
      await ride(
        6,
        grade: 6,
        holding: SimPhone(tiltDegrees: 10, rollDegrees: 60),
      );
      expect(grade(), '—');
      expect(inGrade('—'), findsOneWidget);
      // Back in: the phone's gradient again after a few seconds.
      await ride(12, grade: 6);
      expect(grade(), '6');

      // Stop; the ride's points carry the phone's forward force.
      await tester.tap(find.byKey(const Key('rideTimeTile')));
      await tester.pumpAndSettle();
      final track = (await db.allTracks()).single;
      final points = await db.pointsFor(track.id);
      final forces = points.map((p) => p.motionForward).nonNulls.toList();
      expect(forces.length, greaterThan(30));
      expect(
        forces.reduce((a, b) => a + b) / forces.length,
        closeTo(9.80665 * math.sin(math.atan(0.06)), 0.05),
      );

      // A tap on GRADE opens the mount's set-up.
      await tester.tap(find.byKey(const Key('gradeTile')));
      await tester.pumpAndSettle();
      expect(find.byType(MountCalibrationScreen), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();

      // Its power card: from the motion sensors.
      await tester.tap(find.byKey(const Key('openTracksButton')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(Key('trackTile_${track.id}')));
      await tester.pumpAndSettle();
      final made = find.byKey(const Key('ridePowerMade'));
      await tester.scrollUntilVisible(
        made,
        200,
        scrollable: find
            .descendant(
              of: find.byType(ListView),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.pumpAndSettle();
      expect(
        tester.widget<Text>(made).data,
        contains('gradient from the phone\'s motion sensors'),
      );
    },
  );
}
