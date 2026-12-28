import 'package:cycle/core/models/home_layout.dart';
import 'package:cycle/core/services/settings/app_settings.dart';
import 'package:cycle/core/weather/open_meteo.dart';
import 'package:cycle/features/map/application/home_layout_providers.dart';
import 'package:cycle/features/radar/application/precip_providers.dart';
import 'package:cycle/features/settings/application/settings_providers.dart';
import 'package:cycle/features/weather/application/weather_providers.dart';
import 'package:cycle/features/weather/application/wind_providers.dart';
import 'package:cycle/features/weather/presentation/map_wind.dart';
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
  group('wind colour: by how much of it is into the face or from behind', () {
    test('neutral without any along the way, full at 20 km/h', () {
      expect(windColor(null), kCalmWindColor);
      expect(windColor(0), kCalmWindColor);
      expect(windColor(10), kLightHeadwindColor);
      expect(windColor(20), kHeadwindColor);
      expect(windColor(35), kHeadwindColor);
      expect(windColor(-10), kLightTailwindColor);
      expect(windColor(-20), kTailwindColor);
      expect(windColor(0, neutral: Colors.white), Colors.white);
      expect(windColor(null, neutral: Colors.white), Colors.white);
    });

    test('the more of it, the deeper — never back', () {
      // Into the face: less and less green and blue (white → amber → red).
      int gb(Color c) => (c.g * 255).round() + (c.b * 255).round();
      // From behind: less and less red and blue (white → green).
      int rb(Color c) => (c.r * 255).round() + (c.b * 255).round();
      for (var k = 1; k <= 20; k++) {
        expect(
          gb(windColor(k.toDouble())),
          lessThan(gb(windColor(k - 1.0))),
          reason: '$k km/h head',
        );
        expect(
          rb(windColor(-k.toDouble())),
          lessThan(rb(windColor(1.0 - k))),
          reason: '$k km/h tail',
        );
      }
    });
  });

  group('the wind arrow at the dot (mapWindProvider)', () {
    late int weatherBuilds;

    Future<ProviderContainer> start({
      double? kmh = 20,
      double from = 90,
      double? heading,
      AppSettings settings = const AppSettings(windArrow: true),
    }) async {
      weatherBuilds = 0;
      final container = ProviderContainer(
        overrides: [
          settingsStoreProvider.overrideWithValue(FakeSettingsStore(settings)),
          currentWeatherProvider.overrideWith(() {
            weatherBuilds++;
            return _Weather(_wind(kmh, from: from));
          }),
          travelHeadingProvider.overrideWith(() => _Heading(heading)),
        ],
      );
      addTearDown(container.dispose);
      await container.read(settingsProvider.notifier).update(settings);
      container.listen(mapWindProvider, (_, _) {});
      return container;
    }

    test('off: nothing, and no weather asked for', () async {
      final c = await start(settings: const AppSettings());
      expect(c.read(mapWindProvider), isNull);
      expect(weatherBuilds, 0);
    });

    test('where the wind blows, north up whatever the heading; white '
        'standing', () async {
      // An easterly blows west.
      var c = await start(from: 90);
      expect(c.read(mapWindProvider)!.towardDegrees, 270);
      expect(c.read(mapWindProvider)!.colorArgb, Colors.white.toARGB32());
      expect(c.read(mapWindProvider)!.label, '20 km/h');
      c = await start(from: 0, heading: 90); // a northerly blows south
      expect(c.read(mapWindProvider)!.towardDegrees, 180);
    });

    test('riding: by how much of it is into the face or from behind', () async {
      Future<int> colour(double heading) async => (await start(
        from: 90,
        heading: heading,
      )).read(mapWindProvider)!.colorArgb;
      expect(await colour(90), kHeadwindColor.toARGB32()); // into it
      expect(await colour(270), kTailwindColor.toARGB32()); // with it
      expect(await colour(0), Colors.white.toARGB32()); // across
      expect(
        await colour(30), // 60° off: 10 of it into the face
        kLightHeadwindColor.toARGB32(),
      );
    });

    test('mph with imperial units; nothing without wind', () async {
      final c = await start(
        settings: const AppSettings(
          windArrow: true,
          units: UnitSystem.imperial,
        ),
      );
      expect(c.read(mapWindProvider)!.label, '12 mph');
      expect((await start(kmh: null)).read(mapWindProvider), isNull);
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
      // The POWER tile's estimate is made with the wind; its label line
      // says "est.".
      await show(tester,
          layout: HomeLayout.standard.replace(
              const TilePos(HomeArea.bottom, 1, 2), HomeTile.estPower));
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
