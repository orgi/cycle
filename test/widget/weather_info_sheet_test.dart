import 'package:cycle/core/services/settings/app_settings.dart';
import 'package:cycle/core/weather/open_meteo.dart';
import 'package:cycle/features/settings/application/settings_providers.dart';
import 'package:cycle/features/weather/application/weather_providers.dart';
import 'package:cycle/features/weather/presentation/weather_info_sheet.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../support/fakes.dart';

class _Weather extends WeatherController {
  _Weather(this.fixed);
  final WeatherState fixed;
  @override
  WeatherState build() => fixed;
}

void main() {
  final at = DateTime.utc(2026, 12, 10, 8, 15);
  String clock(DateTime t) {
    final l = t.toLocal();
    return '${l.hour.toString().padLeft(2, '0')}:'
        '${l.minute.toString().padLeft(2, '0')}';
  }

  Future<void> pump(WidgetTester tester, WeatherState state,
      {AppSettings settings = const AppSettings(),
      Future<void> Function()? openSource,
      Future<void> Function()? openLicence}) async {
    await tester.pumpWidget(ProviderScope(
      key: UniqueKey(),
      overrides: [
        currentWeatherProvider.overrideWith(() => _Weather(state)),
        settingsStoreProvider.overrideWithValue(FakeSettingsStore(settings)),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: WeatherInfoSheet(
            openSource: openSource ?? () async {},
            openLicence: openLicence ?? () async {},
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
  }

  String headline(WidgetTester tester) =>
      tester.widget<Text>(find.byKey(const Key('weatherHeadline'))).data!;

  testWidgets('the value with one decimal and its time; credit and licence '
      'links', (tester) async {
    var source = 0, licence = 0;
    await pump(tester,
        WeatherState(WeatherStatus.ready,
            CurrentWeather(time: at, temperatureC: 4.64)),
        openSource: () async => source++,
        openLicence: () async => licence++);
    expect(headline(tester), '4.6 °C at ${clock(at)}');
    expect(find.text('Weather data by Open-Meteo.com'), findsOneWidget);
    await tester.tap(find.byKey(const Key('openMeteoLink')));
    await tester.tap(find.byKey(const Key('openMeteoLicenceLink')));
    expect((source, licence), (1, 1));
    expect(openMeteoUri.toString(), 'https://open-meteo.com/');
    expect(find.textContaining('rounded'), findsOneWidget); // what is sent
  });

  testWidgets('°F; an old value says there\'s no connection now',
      (tester) async {
    await pump(
        tester,
        WeatherState(WeatherStatus.offline,
            CurrentWeather(time: at, temperatureC: 4.64)),
        settings: const AppSettings(units: UnitSystem.imperial));
    expect(headline(tester),
        '40.4 °F at ${clock(at)} (no connection now)');
  });

  testWidgets('without a value it says why', (tester) async {
    await pump(tester, const WeatherState(WeatherStatus.waiting));
    expect(headline(tester), 'Waiting for a GPS position');
    await pump(tester, const WeatherState(WeatherStatus.loading));
    expect(headline(tester), 'Loading…');
    await pump(tester, const WeatherState(WeatherStatus.offline));
    expect(headline(tester), startsWith('No connection to Open-Meteo'));
  });
}
