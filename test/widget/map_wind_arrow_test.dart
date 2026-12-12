import 'package:cycle/core/models/home_layout.dart';
import 'package:cycle/core/services/settings/app_settings.dart';
import 'package:cycle/core/weather/open_meteo.dart';
import 'package:cycle/features/map/application/home_layout_providers.dart';
import 'package:cycle/features/radar/application/precip_providers.dart';
import 'package:cycle/features/settings/application/settings_providers.dart';
import 'package:cycle/features/weather/application/weather_providers.dart';
import 'package:cycle/features/weather/application/wind_providers.dart';
import 'package:cycle/features/weather/presentation/map_wind_arrow.dart';
import 'package:cycle/features/weather/presentation/weather_credit.dart';
import 'package:cycle/features/weather/presentation/wind_arrow.dart';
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

class _Heading extends TravelHeadingController {
  _Heading(this.fixed);
  final double? fixed;
  @override
  double? build() => fixed;
}

class _Precip extends PrecipController {
  _Precip(this.fixed);
  final PrecipState fixed;
  @override
  PrecipState build() => fixed;
}

WeatherState _wind(double? kmh, {double from = 90}) => WeatherState(
  WeatherStatus.ready,
  CurrentWeather(
    time: DateTime.utc(2026, 12, 12, 8),
    temperatureC: 3,
    windKmh: kmh,
    windFromDegrees: kmh == null ? null : from,
  ),
);

void main() {
  group('the wind arrow on the map', () {
    Future<void> show(
      WidgetTester tester, {
      double? kmh = 20,
      double from = 90,
      double? heading,
      AppSettings settings = const AppSettings(),
      VoidCallback? onTap,
    }) async {
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            settingsStoreProvider.overrideWithValue(
              FakeSettingsStore(settings),
            ),
            currentWeatherProvider.overrideWith(
              () => _Weather(_wind(kmh, from: from)),
            ),
            travelHeadingProvider.overrideWith(() => _Heading(heading)),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: Center(child: MapWindArrow(onTap: onTap)),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    WindArrow arrow(WidgetTester tester) =>
        tester.widget<WindArrow>(find.byKey(const Key('mapWindArrowIcon')));
    Text speed(WidgetTester tester) =>
        tester.widget<Text>(find.byKey(const Key('mapWindSpeed')));

    testWidgets(
      'points where the wind blows, north up; standing: white, see-through',
      (tester) async {
        // An easterly blows west.
        await show(tester, from: 90);
        expect(arrow(tester).degrees, 270);
        expect(arrow(tester).color, Colors.white.withValues(alpha: 0.75));
        expect(arrow(tester).shadows, isNotEmpty);
        expect(speed(tester).data, '20 km/h');
        // A northerly blows south — whichever way the rider is going.
        await show(tester, from: 0, heading: 90);
        expect(arrow(tester).degrees, 180);
      },
    );

    testWidgets('riding: coloured by the side it hits from', (tester) async {
      await show(tester, from: 90, heading: 90); // riding east, from the east
      expect(arrow(tester).color, kHeadwindColor.withValues(alpha: 0.75));
      expect(speed(tester).style!.color, kHeadwindColor);
      await show(tester, from: 90, heading: 270);
      expect(speed(tester).style!.color, kTailwindColor);
      await show(tester, from: 90, heading: 0);
      expect(speed(tester).style!.color, kSidewindColor);
      // Hardly any wind: neutral.
      await show(tester, kmh: 3, from: 90, heading: 90);
      expect(speed(tester).style!.color, kCalmWindColor);
    });

    testWidgets('mph with imperial units; nothing without wind; tap', (
      tester,
    ) async {
      var taps = 0;
      await show(
        tester,
        settings: const AppSettings(units: UnitSystem.imperial),
        onTap: () => taps++,
      );
      expect(speed(tester).data, '12 mph');
      await tester.tap(find.byKey(const Key('mapWindArrow')));
      expect(taps, 1);
      await show(tester, kmh: null);
      expect(find.byKey(const Key('mapWindArrowIcon')), findsNothing);
    });
  });

  group('Open-Meteo on the map\'s credit line', () {
    final withTempWind = HomeLayout.standard.replace(
      const TilePos(HomeArea.bottom, 1, 2),
      HomeTile.tempWind,
    );

    Future<void> show(
      WidgetTester tester, {
      HomeLayout layout = HomeLayout.standard,
      AppSettings settings = const AppSettings(),
      bool snowData = false,
    }) async {
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            settingsStoreProvider.overrideWithValue(
              FakeSettingsStore(settings),
            ),
            homeLayoutProvider.overrideWithValue(layout),
            precipControllerProvider.overrideWith(
              () => _Precip(
                PrecipState(
                  snowData
                      ? {1: PrecipCell(1, DateTime.utc(2026, 12, 12))}
                      : const {},
                  1,
                ),
              ),
            ),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: Center(child: WeatherCredit(onOpen: (_) async {})),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    final credit = find.byKey(const Key('weatherCredit'));

    testWidgets('only for weather without a credit beside it', (tester) async {
      // TEMP and WIND credit themselves on their label lines.
      await show(tester);
      expect(credit, findsNothing);
      await show(tester, settings: const AppSettings(windArrow: true));
      expect(credit, findsOneWidget);
      expect(find.text('Open-Meteo'), findsOneWidget);
      await show(tester, layout: withTempWind);
      expect(credit, findsOneWidget);
    });

    testWidgets('not twice: the radar\'s credit names it while the snow\'s '
        'data is in use', (tester) async {
      const radar = AppSettings(windArrow: true, radarOverlay: true);
      await show(tester, settings: radar, snowData: true);
      expect(credit, findsNothing);
      await show(tester, settings: radar);
      expect(credit, findsOneWidget);
      await show(
        tester,
        settings: radar.copyWith(radarSnow: false),
        snowData: true,
      );
      expect(credit, findsOneWidget);
    });
  });
}
