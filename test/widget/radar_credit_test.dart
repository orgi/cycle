import 'dart:io';

import 'package:cycle/core/radar/cloud_geotiff.dart';
import 'package:cycle/core/radar/dwd_radar_source.dart';
import 'package:cycle/core/radar/radar_frame.dart';
import 'package:cycle/core/services/settings/app_settings.dart';
import 'package:cycle/features/radar/application/precip_providers.dart';
import 'package:cycle/features/radar/application/radar_providers.dart';
import 'package:cycle/features/radar/presentation/radar_credit.dart';
import 'package:cycle/features/radar/presentation/radar_info_sheet.dart';
import 'package:cycle/features/settings/application/settings_providers.dart';
import 'package:flutter/rendering.dart';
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

class _FixedPrecip extends PrecipController {
  _FixedPrecip(this.fixed);
  final PrecipState fixed;
  @override
  PrecipState build() => fixed;
}

void main() {
  final image = parseCloudGeoTiff(
    File(
      'test/fixtures/opera/opera_dbzh_20261209T2035_head.tiff',
    ).readAsBytesSync(),
  );
  final frameTime = DateTime.utc(2026, 12, 9, 20, 35);
  final frame = RadarFrame(
    time: frameTime,
    image: DwdRadarSource.grid,
    provider: RadarProvider.dwd,
  );
  final opera = RadarFrame(time: frameTime, image: image);

  Future<void> pump(
    WidgetTester tester,
    RadarState state, {
    DateTime? now,
    Future<void> Function(BuildContext)? onOpen,
    double? width,
    PrecipState precip = PrecipState.empty,
    AppSettings settings = const AppSettings(radarOverlay: true),
  }) async {
    await tester.pumpWidget(
      ProviderScope(
        // A new scope each time: overrides are only read when it's created.
        key: UniqueKey(),
        overrides: [
          radarControllerProvider.overrideWith(() => _Fixed(state)),
          radarClockProvider.overrideWithValue(() => now ?? frameTime),
          precipControllerProvider.overrideWith(() => _FixedPrecip(precip)),
          settingsStoreProvider.overrideWithValue(FakeSettingsStore(settings)),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: Center(
              child: SizedBox(
                width: width,
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: onOpen == null
                      ? const RadarCredit()
                      : RadarCredit(onOpen: onOpen),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  String hhmm(DateTime t) {
    final l = t.toLocal();
    return '${l.hour.toString().padLeft(2, '0')}:${l.minute.toString().padLeft(2, '0')}';
  }

  Text text(WidgetTester tester) =>
      tester.widget<Text>(find.byKey(const Key('radarCreditText')));
  String owner(WidgetTester tester) =>
      tester.widget<Text>(find.byKey(const Key('radarCreditOwner'))).data!;
  bool cut(WidgetTester tester, String key) => tester
      .renderObject<RenderParagraph>(
        find.descendant(
          of: find.byKey(Key(key)),
          matching: find.byType(RichText),
        ),
      )
      .didExceedMaxLines;

  testWidgets('nothing while the radar is off', (tester) async {
    await pump(tester, const RadarState(RadarStatus.off));
    expect(find.byKey(const Key('radarCredit')), findsNothing);
  });

  testWidgets('the picture time, the colour scale and the credit', (
    tester,
  ) async {
    var opened = 0;
    await pump(
      tester,
      RadarState(RadarStatus.ready, frame),
      // As old as DWD's newest picture gets (out after 4 min, 5 min apart).
      now: frameTime.add(const Duration(minutes: 9)),
      onOpen: (_) async => opened++,
    );
    expect(text(tester).data, 'Radar ${hhmm(frameTime)}');
    expect(owner(tester), ' · © DWD');
    expect(find.byKey(const Key('radarCreditOpera')), findsNothing);
    expect(text(tester).style!.color, Colors.white70);
    expect(find.byType(RadarScale), findsOneWidget);
    await tester.tap(find.byKey(const Key('radarCredit')));
    expect(opened, 1);
    expect(
      radarLicenceUri.toString(),
      'https://creativecommons.org/licenses/by/4.0/',
    );
  });

  testWidgets("a forecast: its time, in its own colour, DWD's credit", (
    tester,
  ) async {
    final ahead = frameTime.add(const Duration(minutes: 45));
    final forecast = RadarFrame(
      time: ahead,
      image: DwdRadarSource.grid,
      provider: RadarProvider.dwd,
      issued: frameTime,
    );
    await pump(
      tester,
      RadarState(RadarStatus.ready, frame, null, true, forecast, 45),
      // The picture it's made from is 25 minutes old: a forecast never
      // reads as an old picture.
      now: frameTime.add(const Duration(minutes: 25)),
    );
    expect(text(tester).data, 'Forecast ${hhmm(ahead)}');
    expect(text(tester).style!.color, kRadarForecastColor);
    expect(owner(tester), ' · © DWD');
    expect(find.byKey(const Key('radarCreditOpera')), findsNothing);
  });

  testWidgets('an old picture says how old, in amber', (tester) async {
    // DWD's from 20 minutes (it can be 15 minutes old just before the
    // next arrives), OPERA's from 30 (one missed).
    for (final (shown, minutes, old) in [
      (frame, 20, false),
      (frame, 21, true),
      (opera, 30, false),
      (opera, 35, true),
    ]) {
      await pump(
        tester,
        shown == frame
            ? RadarState(RadarStatus.offline, frame)
            : RadarState(RadarStatus.offline, null, opera),
        now: frameTime.add(Duration(minutes: minutes)),
      );
      expect(
        text(tester).data,
        old
            ? 'Radar ${hhmm(frameTime)} ($minutes min)'
            : 'Radar ${hhmm(frameTime)}',
        reason: '${shown.provider} $minutes min',
      );
      expect(
        text(tester).style!.color,
        old ? Colors.amberAccent : Colors.white70,
      );
    }
  });

  testWidgets("beyond DWD's radars EUMETNET is credited too", (tester) async {
    await pump(tester, RadarState(RadarStatus.ready, frame, opera));
    expect(owner(tester), ' · © DWD');
    expect(
      tester.widget<Text>(find.byKey(const Key('radarCreditOpera'))).data,
      ' · © EUMETNET',
    );
    expect(
      tester.getSemantics(find.byKey(const Key('radarCredit'))).label,
      contains('© DWD and © EUMETNET OPERA'),
    );
    // DWD without a picture, or none of it drawn here: OPERA's alone, with
    // its time.
    final operaTime = frameTime.subtract(const Duration(minutes: 10));
    final older = RadarFrame(time: operaTime, image: image);
    for (final state in [
      RadarState(RadarStatus.ready, null, older),
      RadarState(RadarStatus.ready, frame, older, false),
    ]) {
      await pump(tester, state);
      expect(find.byKey(const Key('radarCreditOwner')), findsNothing);
      expect(find.byKey(const Key('radarCreditOpera')), findsOneWidget);
      expect(text(tester).data, 'Radar ${hhmm(operaTime)}');
    }
  });

  testWidgets('on a narrow phone the status is shortened, never the credit', (
    tester,
  ) async {
    await pump(
      tester,
      RadarState(RadarStatus.offline, frame),
      // The test font draws every glyph 1 em wide, so the credit alone is
      // 130 px here (a real font: about half).
      now: frameTime.add(const Duration(minutes: 35)),
      width: 200,
    );
    expect(cut(tester, 'radarCreditText'), isTrue);
    expect(cut(tester, 'radarCreditOwner'), isFalse);
    expect(owner(tester), ' · © DWD');
    expect(tester.takeException(), isNull); // no overflow
    // With room, nothing is shortened.
    await pump(
      tester,
      RadarState(RadarStatus.offline, frame),
      now: frameTime.add(const Duration(minutes: 35)),
      width: 400,
    );
    expect(cut(tester, 'radarCreditText'), isFalse);
  });

  testWidgets('without a picture it says why', (tester) async {
    await pump(tester, const RadarState(RadarStatus.loading));
    expect(text(tester).data, 'Radar …');
    expect(owner(tester), ' · © DWD');
    expect(find.byType(RadarScale), findsNothing);
    await pump(tester, const RadarState(RadarStatus.offline));
    expect(text(tester).data, 'Radar offline');
    await pump(tester, const RadarState(RadarStatus.unavailable));
    expect(text(tester).data, 'No radar data');
  });

  testWidgets('with snow data in use, Open-Meteo is credited too', (
    tester,
  ) async {
    final withData = PrecipState({1: PrecipCell(1, frameTime)}, 1);
    await pump(tester, RadarState(RadarStatus.ready, frame), precip: withData);
    await tester.pump();
    expect(find.text(' · Open-Meteo'), findsOneWidget);
    // Not before any data, nor with the snow off.
    await pump(tester, RadarState(RadarStatus.ready, frame));
    await tester.pump();
    expect(find.text(' · Open-Meteo'), findsNothing);
    await pump(
      tester,
      RadarState(RadarStatus.ready, frame),
      precip: withData,
      settings: const AppSettings(radarOverlay: true, radarSnow: false),
    );
    await tester.pump();
    expect(find.text(' · Open-Meteo'), findsNothing);
  });

  testWidgets('a tap opens the legend and sources', (tester) async {
    await pump(tester, RadarState(RadarStatus.ready, frame));
    await tester.pump();
    await tester.tap(find.byKey(const Key('radarCredit')));
    await tester.pumpAndSettle();
    expect(find.byType(RadarInfoSheet), findsOneWidget);
    expect(find.byKey(const Key('radarLegend')), findsOneWidget);
  });

  testWidgets('narrow, with all credits: they stay whole, nothing overflows',
      (tester) async {
    final withData = PrecipState({1: PrecipCell(1, frameTime)}, 1);
    // The test font: each credit is ~130 px; 200 px leave no room for the
    // status or the scale, and not even for all three at full size.
    for (final width in [400.0, 280.0, 200.0]) {
      await pump(
        tester,
        RadarState(RadarStatus.offline, frame, opera),
        now: frameTime.add(const Duration(minutes: 35)),
        width: width,
        precip: withData,
      );
      await tester.pump();
      expect(tester.takeException(), isNull, reason: '$width px');
      expect(find.text(' · Open-Meteo'), findsOneWidget);
      expect(cut(tester, 'radarCreditOwner'), isFalse);
      expect(cut(tester, 'radarCreditOpera'), isFalse);
      expect(cut(tester, 'radarCreditWeather'), isFalse);
      final credit = tester.getRect(find.byKey(const Key('radarCredit')));
      expect(credit.width, lessThanOrEqualTo(width + 0.01));
    }
  });
}
