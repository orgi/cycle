import 'dart:io';

import 'package:cycle/core/radar/cloud_geotiff.dart';
import 'package:cycle/core/radar/dwd_radar_source.dart';
import 'package:cycle/core/radar/radar_frame.dart';
import 'package:cycle/core/services/settings/app_settings.dart';
import 'package:cycle/core/utils/format.dart';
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
  int opened = 0;
  @override
  RadarState build() => fixed;
  @override
  void openForecast() => opened++;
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

  late _Fixed controller;

  Future<List<String>> pump(
    WidgetTester tester,
    AppSettings settings, {
    RadarState? state,
  }) async {
    final opened = <String>[];
    await tester.pumpWidget(
      ProviderScope(
        key: UniqueKey(),
        overrides: [
          radarControllerProvider.overrideWith(
            () => controller = _Fixed(
              state ?? RadarState(RadarStatus.ready, frame),
            ),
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

  group("DWD's forecast", () {
    final dwd = RadarFrame(
      time: DateTime.utc(2026, 12, 11, 10, 25),
      image: DwdRadarSource.grid,
      provider: RadarProvider.dwd,
    );

    testWidgets('a button opens it, on DWD\'s picture only', (tester) async {
      await pump(
        tester,
        const AppSettings(radarOverlay: true),
        state: RadarState(RadarStatus.ready, dwd),
      );
      expect(find.textContaining('forecast moves its newest picture on'),
          findsOneWidget);
      await tester.ensureVisible(find.byKey(const Key('radarShowForecast')));
      await tester.tap(find.byKey(const Key('radarShowForecast')));
      await tester.pumpAndSettle();
      expect(controller.opened, 1);

      // OPERA's picture (beyond DWD's radars): no forecast to offer.
      await pump(tester, const AppSettings(radarOverlay: true));
      expect(find.byKey(const Key('radarShowForecast')), findsNothing);
    });

    testWidgets('shown: says what it is, no button', (tester) async {
      final ahead = dwd.time.add(const Duration(minutes: 40));
      await pump(
        tester,
        const AppSettings(radarOverlay: true),
        state: RadarState(
          RadarStatus.ready,
          dwd,
          null,
          true,
          RadarFrame(
            time: ahead,
            image: DwdRadarSource.grid,
            provider: RadarProvider.dwd,
            issued: dwd.time,
          ),
          40,
        ),
      );
      expect(
        tester.widget<Text>(find.byKey(const Key('radarInfoHeadline'))).data,
        'Forecast for ${formatClock(ahead)}, from the picture of '
        '${formatClock(dwd.time)}',
      );
      expect(find.byKey(const Key('radarShowForecast')), findsNothing);
    });
  });
}
