import 'dart:math' as math;

import 'package:cycle/core/services/settings/app_settings.dart';
import 'package:cycle/core/utils/format.dart';
import 'package:cycle/core/weather/hourly_forecast.dart';
import 'package:cycle/features/routing/domain/follow_route.dart';
import 'package:cycle/features/settings/application/settings_providers.dart';
import 'package:cycle/features/weather/application/route_weather_providers.dart';
import 'package:cycle/features/weather/application/weather_providers.dart';
import 'package:cycle/features/weather/domain/route_weather.dart';
import 'package:cycle/features/weather/presentation/route_weather_sheet.dart';
import 'package:cycle/features/weather/presentation/route_weather_strip.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import '../support/fakes.dart';

final start = DateTime.utc(2026, 12, 11, 10);

FollowRoute east(int km) {
  final degPerKm = 1000 / (111320 * math.cos(48 * math.pi / 180));
  return FollowRoute(
    name: 'Isar loop',
    points: [
      for (var i = 0; i <= km; i++)
        RoutePoint(
          latitude: 48,
          longitude: 11 + i * degPerKm,
          distanceFromStartMeters: i * 1000.0,
        ),
    ],
  );
}

/// Rain in the hours after [start] listed in [rain] (hour ends), snow with
/// [snow]; 3 °C rising a degree an hour; westerly wind.
HourlyForecast forecast({Set<int> rain = const {}, bool snow = false}) {
  const n = 8;
  return HourlyForecast(
    times: [for (var h = -1; h < n - 1; h++) start.add(Duration(hours: h))],
    temperatureC: [for (var h = -1; h < n - 1; h++) 3.0 + h],
    precipitationMm: [
      for (var h = -1; h < n - 1; h++) rain.contains(h) ? 1.5 : 0,
    ],
    snowfallCm: [
      for (var h = -1; h < n - 1; h++) snow && rain.contains(h) ? 1 : 0,
    ],
    probabilityPercent: [
      for (var h = -1; h < n - 1; h++) rain.contains(h) ? 90 : 0,
    ],
    weatherCode: [
      for (var h = -1; h < n - 1; h++) rain.contains(h) ? (snow ? 73 : 63) : 1,
    ],
    windKmh: List.filled(n, 20),
    windFromDegrees: List.filled(n, 90), // riding east: into it
  );
}

/// The view of [km] of route from its start at [start], 18 km/h.
RouteWeatherView viewOf(
  HourlyForecast? f, {
  int km = 23,
  bool planning = true,
  RouteForecastStatus status = RouteForecastStatus.ready,
}) {
  final route = east(km);
  final stops = routeWeatherStops(route);
  final pace = RoutePace.of(
    route: route,
    fromMeters: 0,
    start: start,
    rideAvgMps: planning ? null : 5,
    usualMps: 5,
  );
  final ahead = routeWeatherAhead(
    stops: stops,
    forecasts: List.filled(stops.length, f),
    fromMeters: 0,
    pace: pace,
  );
  return RouteWeatherView(
    status: status,
    ahead: ahead,
    summary: RouteWeatherSummary.of(ahead),
    paceSource: pace.source,
    paceMps: pace.mps,
    start: start,
    planning: planning,
    fromMeters: 0,
  );
}

class _Fixed extends RouteForecastController {
  _Fixed(this.fixed);
  final RouteForecastState fixed;
  @override
  RouteForecastState build() => fixed;
}

void main() {
  group('the one line', () {
    String? line(RouteWeatherView v, [UnitSystem u = UnitSystem.metric]) =>
        routeWeatherCaption(v, u);

    test('dry, rain ahead with its time, rain or snow now', () {
      expect(line(viewOf(forecast())), 'Dry to the end');
      // Rain from 11:00 on: 20 km (11:06:40) is the first stop in it.
      expect(
        line(viewOf(forecast(rain: {2}))),
        'Rain in 20 km · ~${formatClock(start.add(const Duration(minutes: 66, seconds: 40)))}',
      );
      expect(
        line(viewOf(forecast(rain: {0, 1}, snow: true))),
        'Snow now · dry in 20 km',
      );
      expect(line(viewOf(forecast(rain: {0, 1, 2}))), 'Rain to the end');
      expect(
        line(viewOf(forecast(rain: {2})), UnitSystem.imperial),
        startsWith('Rain in 12 mi'),
      );
      expect(line(viewOf(null)), isNull);
    });
  });

  group('the WEATHER tile', () {
    Future<void> pump(
      WidgetTester tester,
      RouteWeatherView? view, {
      bool following = true,
      double width = 400,
    }) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            settingsStoreProvider.overrideWithValue(FakeSettingsStore()),
            routeWeatherProvider.overrideWithValue(view),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: Center(
                child: SizedBox(
                  width: width,
                  child: RouteWeatherStrip(
                    label: 'WEATHER',
                    following: following,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump(Duration.zero);
    }

    testWidgets('the line, the chart, the temperatures and the credit', (
      tester,
    ) async {
      await pump(tester, viewOf(forecast(rain: {2})));
      expect(find.text('WEATHER'), findsOneWidget);
      expect(find.textContaining('Rain in 20 km'), findsOneWidget);
      expect(find.text('Open-Meteo'), findsOneWidget);
      expect(find.byKey(const Key('routeWeatherChart')), findsOneWidget);
      // 3 °C at 10:00 to 4.3 at 11:17.
      expect(find.text('3°C'), findsOneWidget);
      expect(find.text('4°C'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a long route on a narrow phone draws without trouble', (
      tester,
    ) async {
      await pump(tester, viewOf(forecast(rain: {1, 3}), km: 300), width: 300);
      expect(find.byKey(const Key('routeWeatherChart')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('one temperature all the way: said once', (tester) async {
      final f = forecast();
      final flat = HourlyForecast(
        times: f.times,
        temperatureC: List.filled(f.times.length, 7.2),
        precipitationMm: f.precipitationMm,
        snowfallCm: f.snowfallCm,
        probabilityPercent: f.probabilityPercent,
        weatherCode: f.weatherCode,
        windKmh: f.windKmh,
        windFromDegrees: f.windFromDegrees,
      );
      await pump(tester, viewOf(flat));
      expect(find.text('7°C'), findsOneWidget);
    });

    testWidgets('before a forecast, without one, without a route', (
      tester,
    ) async {
      await pump(tester, viewOf(null, status: RouteForecastStatus.loading));
      expect(find.text('Getting the forecast …'), findsOneWidget);
      await pump(tester, viewOf(null, status: RouteForecastStatus.offline));
      expect(find.text('No forecast (no connection)'), findsOneWidget);
      await pump(tester, null, following: false);
      expect(find.text('Shown while following a route'), findsOneWidget);
      expect(find.text('Open-Meteo'), findsNothing);
    });
  });

  group('the sheet', () {
    Future<List<String>> pump(
      WidgetTester tester,
      RouteWeatherView view, {
      ProviderContainer? into,
    }) async {
      final opened = <String>[];
      final route = east(23);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            settingsStoreProvider.overrideWithValue(FakeSettingsStore()),
            weatherClockProvider.overrideWithValue(() => start),
            routeWeatherProvider.overrideWithValue(view),
            routeForecastProvider.overrideWith(
              () => _Fixed(
                RouteForecastState(
                  RouteForecastStatus.ready,
                  route: route,
                  stops: routeWeatherStops(route),
                ),
              ),
            ),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: RouteWeatherSheet(
                openSource: () async => opened.add('source'),
                openLicence: () async => opened.add('licence'),
              ),
            ),
          ),
        ),
      );
      await tester.pump(Duration.zero);
      return opened;
    }

    testWidgets('planning: when to leave, each stop, the sources', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 2.5;
      addTearDown(tester.view.reset);
      final opened = await pump(tester, viewOf(forecast(rain: {2})));
      expect(find.text('Isar loop'), findsOneWidget);
      expect(find.byKey(const Key('routeWeatherHeadline')), findsOneWidget);
      expect(find.textContaining('Rain in 20 km'), findsWidgets);
      for (final c in DepartureChoice.values) {
        expect(find.byKey(Key('routeDeparture_${c.name}')), findsOneWidget);
      }
      expect(
        tester
            .widget<ChoiceChip>(find.byKey(const Key('routeDeparture_now')))
            .selected,
        isTrue,
      );
      expect(
        find.textContaining('Leaving ${formatClock(start)} from the start'),
        findsOneWidget,
      );
      expect(
        find.textContaining('Times from your recent rides (18 km/h)'),
        findsOneWidget,
      );
      for (final km in [0, 5000, 10000, 15000, 20000, 23000]) {
        expect(find.byKey(Key('routeWeatherRow_$km')), findsOneWidget);
      }
      expect(find.text('Here'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const Key('routeWeatherRow_20000')),
          matching: find.text('1.5 mm · 90 %'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(const Key('routeWeatherRow_20000')),
          matching: find.byIcon(Icons.umbrella_outlined),
        ),
        findsOneWidget,
      );
      expect(find.textContaining('not your position'), findsOneWidget);
      await tester.ensureVisible(
        find.byKey(const Key('routeWeatherSourceLink')),
      );
      await tester.tap(find.byKey(const Key('routeWeatherSourceLink')));
      await tester.tap(find.byKey(const Key('routeWeatherLicenceLink')));
      expect(opened, ['source', 'licence']);
    });

    testWidgets('choosing a departure', (tester) async {
      tester.view.physicalSize = const Size(1080, 2400);
      tester.view.devicePixelRatio = 2.5;
      addTearDown(tester.view.reset);
      await pump(tester, viewOf(forecast()));
      await tester.tap(find.byKey(const Key('routeDeparture_in2h')));
      await tester.pump(Duration.zero);
      final container = ProviderScope.containerOf(
        tester.element(find.byType(RouteWeatherSheet)),
      );
      final d = container.read(routeDepartureProvider)!;
      expect(d.choice, DepartureChoice.in2h);
      expect(d.at, start.add(const Duration(hours: 2)));
      expect(
        tester
            .widget<ChoiceChip>(find.byKey(const Key('routeDeparture_in2h')))
            .selected,
        isTrue,
      );
    });

    testWidgets('riding: no departure, times from the ride', (tester) async {
      await pump(tester, viewOf(forecast(), planning: false));
      expect(find.byKey(const Key('routeDeparture_now')), findsNothing);
      expect(
        find.textContaining("Times from this ride's average (18 km/h)"),
        findsOneWidget,
      );
      expect(find.textContaining('Leaving'), findsNothing);
    });

    testWidgets('snow is in cm, and icons for the sky', (tester) async {
      await pump(tester, viewOf(forecast(rain: {0, 1}, snow: true)));
      expect(
        find.descendant(
          of: find.byKey(const Key('routeWeatherRow_0')),
          matching: find.text('1.0 cm · 90 %'),
        ),
        findsOneWidget,
      );
      expect(find.byIcon(Icons.ac_unit), findsWidgets);
      expect(weatherIconOf(0), Icons.wb_sunny_outlined);
      expect(weatherIconOf(95), Icons.thunderstorm_outlined);
      expect(weatherIconOf(55), Icons.grain);
      expect(weatherIconOf(81), Icons.umbrella_outlined);
      expect(weatherIconOf(null), Icons.help_outline);
    });
  });
}
