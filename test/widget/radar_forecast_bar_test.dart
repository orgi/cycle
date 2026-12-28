import 'package:cycle/core/radar/dwd_radar_source.dart';
import 'package:cycle/core/radar/radar_frame.dart';
import 'package:cycle/core/services/settings/app_settings.dart';
import 'package:cycle/features/radar/application/radar_providers.dart';
import 'package:cycle/features/radar/presentation/radar_credit.dart';
import 'package:cycle/features/radar/presentation/radar_forecast_bar.dart';
import 'package:cycle/features/settings/application/settings_providers.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../support/fakes.dart';

final _base = DateTime.utc(2026, 12, 16, 14, 30);
final _dwd = RadarFrame(
  time: _base,
  image: DwdRadarSource.grid,
  provider: RadarProvider.dwd,
);

/// The controller's forecast part, scripted: which steps have their tiles.
class _Scripted extends RadarController {
  _Scripted({this.withPicture = true});
  final bool withPicture;
  final shown = <int>[];
  var closed = 0, preloads = 0;
  bool Function(int minutes) ready = (_) => true;

  @override
  RadarState build() => withPicture
      ? RadarState(RadarStatus.ready, _dwd, null, true, null, 0)
      : const RadarState(RadarStatus.offline, null, null, true, null, 0);

  @override
  void showForecast(int minutes) {
    shown.add(minutes);
    state = RadarState(
      RadarStatus.ready,
      _dwd,
      null,
      true,
      minutes == 0
          ? null
          : RadarFrame(
              time: _base.add(Duration(minutes: minutes)),
              image: DwdRadarSource.grid,
              provider: RadarProvider.dwd,
              issued: _base,
            ),
      minutes,
    );
  }

  @override
  bool forecastReady(int minutes) => ready(minutes);

  @override
  Future<void> preloadForecast() async => preloads++;

  @override
  void closeForecast() {
    closed++;
    state = RadarState(RadarStatus.ready, _dwd);
  }
}

void main() {
  const step = Duration(milliseconds: 700);
  late _Scripted controller;

  Future<void> pump(WidgetTester tester, {bool withPicture = true}) async {
    controller = _Scripted(withPicture: withPicture);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          radarControllerProvider.overrideWith(() => controller),
          settingsStoreProvider.overrideWithValue(
            FakeSettingsStore(const AppSettings(radarOverlay: true)),
          ),
        ],
        child: const MaterialApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: SizedBox(width: 320, child: RadarForecastBar()),
            ),
          ),
        ),
      ),
    );
    await tester.pump(Duration.zero);
  }

  String hhmm(DateTime t) {
    final l = t.toLocal();
    return '${l.hour.toString().padLeft(2, '0')}:'
        '${l.minute.toString().padLeft(2, '0')}';
  }

  String offset(WidgetTester tester) =>
      tester.widget<Text>(find.byKey(const Key('radarForecastOffset'))).data!;
  String time(WidgetTester tester) =>
      tester.widget<Text>(find.byKey(const Key('radarForecastTime'))).data!;

  testWidgets('the slider: from the picture to 2 hours ahead, then closed', (
    tester,
  ) async {
    await pump(tester);
    expect(offset(tester), 'Radar');
    expect(time(tester), hhmm(_base));
    final slider = tester.widget<Slider>(
      find.byKey(const Key('radarForecastSlider')),
    );
    expect(slider.max, 120);
    expect(slider.divisions, 24, reason: 'every 5 minutes');

    await tester.drag(
      find.byKey(const Key('radarForecastSlider')),
      const Offset(400, 0),
    );
    await tester.pump(Duration.zero);
    expect(controller.shown.last, 120);
    expect(offset(tester), '+120 min');
    expect(time(tester), hhmm(_base.add(const Duration(hours: 2))));
    expect(
      tester
          .widget<Text>(find.byKey(const Key('radarForecastOffset')))
          .style!
          .color,
      kRadarForecastColor,
    );

    await tester.tap(find.byKey(const Key('radarForecastClose')));
    await tester.pump(Duration.zero);
    expect(controller.closed, 1);
  });

  testWidgets('played: a step each beat, waiting for the next one\'s tiles; '
      'held at the end, then from the start', (tester) async {
    await pump(tester);
    var waitingFor = 15; // 15 minutes ahead isn't loaded yet
    controller.ready = (m) => m != waitingFor;
    await tester.tap(find.byKey(const Key('radarForecastPlay')));
    await tester.pump(Duration.zero);
    expect(controller.preloads, 1, reason: 'all steps loaded first');
    expect(find.byIcon(Icons.pause), findsOneWidget);

    await tester.pump(step);
    await tester.pump(step);
    expect(controller.shown, [5, 10]);
    // Waiting for +15's tiles …
    await tester.pump(step);
    await tester.pump(step);
    expect(controller.shown, [5, 10]);
    // … which come.
    waitingFor = -1;
    await tester.pump(step);
    expect(controller.shown, [5, 10, 15]);

    // Never loading: it goes on after a few beats rather than stall.
    controller.ready = (m) => m != 20;
    for (var i = 0; i < 6; i++) {
      await tester.pump(step);
    }
    expect(controller.shown.last, 20);

    controller.ready = (_) => true;
    for (var i = 0; i < 20; i++) {
      await tester.pump(step);
    }
    expect(controller.shown.last, 120);
    await tester.pump(step); // held a beat at 2 hours
    expect(controller.shown.last, 120);
    await tester.pump(step);
    expect(controller.shown.last, 0, reason: 'from the start again');
    await tester.pump(step);
    expect(controller.shown.last, 5);

    // Paused: stays.
    await tester.tap(find.byKey(const Key('radarForecastPlay')));
    await tester.pump(Duration.zero);
    final count = controller.shown.length;
    await tester.pump(step * 3);
    expect(controller.shown.length, count);
    expect(find.byIcon(Icons.play_arrow), findsOneWidget);
  });

  testWidgets('dragging pauses playing', (tester) async {
    await pump(tester);
    await tester.tap(find.byKey(const Key('radarForecastPlay')));
    await tester.pump(step);
    await tester.drag(
      find.byKey(const Key('radarForecastSlider')),
      const Offset(-400, 0),
    );
    await tester.pump(Duration.zero);
    expect(controller.shown.last, 0);
    await tester.pump(step * 3);
    expect(controller.shown.last, 0);
  });

  testWidgets('played from the end starts from the picture', (tester) async {
    await pump(tester);
    controller.showForecast(120);
    await tester.pump(Duration.zero);
    await tester.tap(find.byKey(const Key('radarForecastPlay')));
    await tester.pump(step);
    expect(controller.shown, [120, 0, 5]);
  });

  testWidgets('without a DWD picture: nothing to play', (tester) async {
    await pump(tester, withPicture: false);
    expect(offset(tester), 'No forecast');
    expect(
      tester
          .widget<IconButton>(find.byKey(const Key('radarForecastPlay')))
          .onPressed,
      isNull,
    );
    expect(
      tester
          .widget<Slider>(find.byKey(const Key('radarForecastSlider')))
          .onChanged,
      isNull,
    );
    // Close still works.
    await tester.tap(find.byKey(const Key('radarForecastClose')));
    expect(controller.closed, 1);
  });
}
