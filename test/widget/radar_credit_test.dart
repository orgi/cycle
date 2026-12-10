import 'dart:io';

import 'package:cycle/core/radar/cloud_geotiff.dart';
import 'package:cycle/core/radar/radar_frame.dart';
import 'package:cycle/features/radar/application/radar_providers.dart';
import 'package:cycle/features/radar/presentation/radar_credit.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

class _Fixed extends RadarController {
  _Fixed(this.fixed);
  final RadarState fixed;
  @override
  RadarState build() => fixed;
}

void main() {
  final image = parseCloudGeoTiff(
    File(
      'test/fixtures/opera/opera_dbzh_20261209T2035_head.tiff',
    ).readAsBytesSync(),
  );
  final frameTime = DateTime.utc(2026, 12, 9, 20, 35);
  final frame = RadarFrame(time: frameTime, image: image);

  Future<void> pump(
    WidgetTester tester,
    RadarState state, {
    DateTime? now,
    Future<void> Function()? onOpen,
    double? width,
  }) async {
    await tester.pumpWidget(
      ProviderScope(
        // A new scope each time: overrides are only read when it's created.
        key: UniqueKey(),
        overrides: [
          radarControllerProvider.overrideWith(() => _Fixed(state)),
          radarClockProvider.overrideWithValue(() => now ?? frameTime),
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
      now: frameTime.add(const Duration(minutes: 6)),
      onOpen: () async => opened++,
    );
    expect(text(tester).data, 'Radar ${hhmm(frameTime)}');
    expect(owner(tester), ' · © EUMETNET');
    expect(text(tester).style!.color, Colors.white70);
    expect(find.byType(RadarScale), findsOneWidget);
    await tester.tap(find.byKey(const Key('radarCredit')));
    expect(opened, 1);
    expect(
      radarLicenceUri.toString(),
      'https://creativecommons.org/licenses/by/4.0/',
    );
  });

  testWidgets('an old picture says how old, in amber', (tester) async {
    await pump(
      tester,
      RadarState(RadarStatus.offline, frame),
      now: frameTime.add(const Duration(minutes: 25)),
    );
    expect(text(tester).data, 'Radar ${hhmm(frameTime)} (25 min)');
    expect(text(tester).style!.color, Colors.amberAccent);
  });

  testWidgets('on a narrow phone the status is shortened, never the credit', (
    tester,
  ) async {
    await pump(
      tester,
      RadarState(RadarStatus.offline, frame),
      // The test font draws every glyph 1 em wide, so the credit alone is
      // 130 px here (a real font: about half).
      now: frameTime.add(const Duration(minutes: 25)),
      width: 200,
    );
    expect(cut(tester, 'radarCreditText'), isTrue);
    expect(cut(tester, 'radarCreditOwner'), isFalse);
    expect(owner(tester), ' · © EUMETNET');
    expect(tester.takeException(), isNull); // no overflow
    // With room, nothing is shortened.
    await pump(
      tester,
      RadarState(RadarStatus.offline, frame),
      now: frameTime.add(const Duration(minutes: 25)),
      width: 400,
    );
    expect(cut(tester, 'radarCreditText'), isFalse);
  });

  testWidgets('without a picture it says why', (tester) async {
    await pump(tester, const RadarState(RadarStatus.loading));
    expect(text(tester).data, 'Radar …');
    expect(owner(tester), ' · © EUMETNET');
    expect(find.byType(RadarScale), findsNothing);
    await pump(tester, const RadarState(RadarStatus.offline));
    expect(text(tester).data, 'Radar offline');
    await pump(tester, const RadarState(RadarStatus.unavailable));
    expect(text(tester).data, 'No radar data');
  });
}
