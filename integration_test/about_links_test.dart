import 'package:cycle/app.dart';
import 'package:cycle/core/db/database.dart';
import 'package:cycle/core/services/recording_foreground_service.dart';
import 'package:cycle/features/dashboard/application/ride_providers.dart';
import 'package:cycle/features/settings/application/bike_profile_providers.dart';
import 'package:cycle/features/settings/application/settings_providers.dart';
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';

import '../test/support/fakes.dart';

/// Settings → About leads riders to Radl's GitHub page: one place for
/// problems, ideas and questions, and the source code. The native `openUrl`
/// is answered here (it would put the browser in front of the test); the
/// channel itself is the one the OSM credit and the Nextcloud login use.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('About links to the issues page and the source code',
      (tester) async {
    const channel = MethodChannel('cycle/oauth');
    final opened = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel,
        (call) async {
      if (call.method == 'openUrl') opened.add(call.arguments as String);
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null));

    final location = FakeLocationService();
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(location.dispose);
    addTearDown(db.close);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        appDatabaseProvider.overrideWithValue(db),
        locationServiceProvider.overrideWithValue(location),
        screenWakeServiceProvider.overrideWithValue(RecordingScreenWakeService()),
        recordingForegroundServiceProvider
            .overrideWithValue(const NoopRecordingForegroundService()),
        settingsStoreProvider.overrideWithValue(FakeSettingsStore()),
        bikeProfilesStoreProvider.overrideWithValue(FakeBikeProfilesStore()),
      ],
      child: const CycleApp(),
    ));
    await tester.pumpAndSettle();

    // Home → Settings → About, at the end of the list.
    await tester.tap(find.byKey(const Key('openSettingsButton')));
    await tester.pumpAndSettle();
    final feedback = find.byKey(const Key('feedbackTile'));
    await tester.scrollUntilVisible(feedback, 300);
    await tester.ensureVisible(feedback);
    await tester.pumpAndSettle();
    expect(find.text('Questions, ideas, problems'), findsOneWidget);

    await tester.tap(feedback);
    await tester.pumpAndSettle();
    expect(opened, ['https://github.com/orgi/cycle/issues']);
    expect(find.byType(SnackBar), findsNothing);

    final source = find.byKey(const Key('sourceCodeTile'));
    await tester.ensureVisible(source);
    await tester.pumpAndSettle();
    await tester.tap(source);
    await tester.pumpAndSettle();
    expect(opened.last, 'https://github.com/orgi/cycle');
  });
}
