import 'dart:io';

import 'package:cycle/core/radar/cloud_geotiff.dart';
import 'package:cycle/core/radar/radar_frame.dart';
import 'package:cycle/core/services/settings/app_settings.dart';
import 'package:cycle/features/radar/application/radar_providers.dart';
import 'package:cycle/features/radar/presentation/radar_info_sheet.dart';
import 'package:cycle/features/settings/application/settings_providers.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../support/fakes.dart';

class _Fixed extends RadarController {
  _Fixed(this.fixed);
  final RadarState fixed;
  @override
  RadarState build() => fixed;
}

void main() {
  final frame = RadarFrame(
    time: DateTime.utc(2026, 12, 11, 10, 25),
    image: parseCloudGeoTiff(
      File(
        'test/fixtures/opera/opera_dbzh_20261209T2035_head.tiff',
      ).readAsBytesSync(),
    ),
  );

  Future<List<String>> pump(WidgetTester tester, AppSettings settings) async {
    final opened = <String>[];
    await tester.pumpWidget(
      ProviderScope(
        key: UniqueKey(),
        overrides: [
          radarControllerProvider.overrideWith(
            () => _Fixed(RadarState(RadarStatus.ready, frame)),
          ),
          settingsStoreProvider.overrideWithValue(FakeSettingsStore(settings)),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: RadarInfoSheet(
              openDwdSource: () async => opened.add('dwd'),
              openRadarSource: () async => opened.add('radar'),
              openWeatherSource: () async => opened.add('open-meteo'),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return opened;
  }

  testWidgets('the classes, the snow marks and both sources', (tester) async {
    final opened = await pump(tester, const AppSettings(radarOverlay: true));
    expect(find.byKey(const Key('radarLegend')), findsOneWidget);
    for (final label in ['0.1', '1', '5', '15', '45', '150', 'mm/h']) {
      expect(find.text(label), findsOneWidget, reason: label);
    }
    expect(find.text('Snow'), findsOneWidget);
    expect(find.text('Sleet'), findsOneWidget);
    expect(find.textContaining("cells' centres are sent"), findsOneWidget);
    expect(find.textContaining("as DWD's radars measured it"), findsOneWidget);
    expect(find.textContaining('every 5 minutes'), findsOneWidget);
    expect(find.textContaining('EUMETNET OPERA'), findsWidgets);
    await tester.ensureVisible(find.byKey(const Key('radarDwdLink')));
    await tester.tap(find.byKey(const Key('radarDwdLink')));
    await tester.ensureVisible(find.byKey(const Key('radarLicenceLink')));
    await tester.tap(find.byKey(const Key('radarLicenceLink')));
    await tester.ensureVisible(find.byKey(const Key('radarOpenMeteoLink')));
    await tester.tap(find.byKey(const Key('radarOpenMeteoLink')));
    expect(opened, ['dwd', 'radar', 'open-meteo']);
    expect(find.byKey(const Key('radarOpenMeteoLicenceLink')), findsOneWidget);
  });

  testWidgets('with the snow off: no marks, nothing about Open-Meteo', (
    tester,
  ) async {
    await pump(tester, const AppSettings(radarOverlay: true, radarSnow: false));
    expect(find.byKey(const Key('radarLegend')), findsOneWidget);
    expect(find.text('Snow'), findsNothing);
    expect(find.byKey(const Key('radarOpenMeteoLink')), findsNothing);
    expect(find.textContaining("position isn't sent"), findsOneWidget);
  });
}
