import 'dart:convert';

import 'package:cycle/app.dart';
import 'package:cycle/core/radar/laea_projection.dart';
import 'package:cycle/core/radar/radar_source.dart';
import 'package:cycle/features/dashboard/application/ride_providers.dart';
import 'package:cycle/features/map/presentation/live_track_marker.dart';
import 'package:cycle/features/map/presentation/map_screen.dart';
import 'package:cycle/core/weather/open_meteo.dart';
import 'package:cycle/features/radar/application/radar_providers.dart';
import 'package:cycle/features/radar/presentation/radar_overlay.dart';
import 'package:cycle/features/weather/application/weather_providers.dart';
import 'package:cycle/features/settings/application/settings_providers.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:integration_test/integration_test.dart';
import 'package:mapsforge_flutter/mapsforge.dart';
import 'package:material_ui/material_ui.dart';

import '../test/support/fakes.dart';
import '../test/support/test_cog.dart';

/// The rain radar over the home map, switched on from the layers menu, with
/// a radar "server" serving an OPERA-style file with rain over Monaco (the
/// bundled demo map) — the real download/decode/draw path, minus the network.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'layers menu → rain radar is drawn over the map, and goes again',
    (tester) async {
      // The OPERA grid, with a 64 × 48 km piece around Monaco: 5 mm/h of
      // surface rain within 12 km east-west of it, nothing detected beyond.
      final opera = LaeaProjection(
        centerLatitude: 55,
        centerLongitude: 10,
        falseEasting: 1950000,
        falseNorthing: -2100000,
      );
      final (mx, my) = opera.forward(43.7384, 7.4246);
      final cog = buildTestCog(
        originX: mx - 32000,
        originY: my + 24000,
        sample: (col, row) => (col - 32).abs() <= 12 ? 5 : double.nan,
      );
      final requests = <String>[];
      final files = {
        for (final t in radarCandidateTimes(DateTime.now(), count: 8))
          OperaRadarSource.pathOf(t): cog,
      };
      // Open-Meteo: snowing at every point asked for.
      final weatherAsks = <Uri>[];
      final weather = OpenMeteoClient(
        client: MockClient((r) async {
          weatherAsks.add(r.url);
          final n = r.url.queryParameters['latitude']!.split(',').length;
          final entry = {
            'current': {
              'time': 1796990400,
              'temperature_2m': -2.0,
              'dew_point_2m': -3.0,
              'rain': 0.0,
              'showers': 0.0,
              'snowfall': 0.3,
              'weather_code': 73,
            },
          };
          return http.Response.bytes(
            utf8.encode(jsonEncode(n == 1 ? entry : List.filled(n, entry))),
            200,
          );
        }),
      );
      final location = FakeLocationService();
      addTearDown(location.dispose);
      final settings = FakeSettingsStore();

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            locationServiceProvider.overrideWithValue(location),
            settingsStoreProvider.overrideWithValue(settings),
            radarSourceProvider.overrideWithValue(
              OperaRadarSource(
                client: rangeServingClient(files, log: requests),
              ),
            ),
            weatherClientProvider.overrideWithValue(weather),
          ],
          child: const CycleApp(),
        ),
      );
      appRouter.go('/');
      await tester.pumpAndSettle();
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 200));
      }
      expect(find.byType(MapsforgeView), findsOneWidget);
      // Off by default: no radar, no downloads.
      expect(find.byKey(const Key('radarCredit')), findsNothing);
      expect(requests, isEmpty);
      // The map screen's location dot (drawn on the map, not a widget).
      final dot =
          (tester.state(find.byType(MapScreen)) as dynamic).locationDot
              as LivePositionMarker;
      expect(dot.haloColor, 0, reason: 'no ring without the radar');

      // Switch it on from the app bar's layers menu.
      await tester.tap(find.byKey(const Key('mapLayersMenu')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('radarToggleItem')));
      await tester.pumpAndSettle();
      expect((await settings.load()).radarOverlay, isTrue);
      // A dark ring keeps the dot readable over the rain's colours.
      expect(dot.haloColor, 0xFF000000);

      // The newest frame's header, then only the tile around Monaco, then the
      // picture (drawn off the UI thread).
      final picture = find.byKey(const Key('radarPicture'));
      for (var i = 0; i < 50 && picture.evaluate().isEmpty; i++) {
        await tester.pump(const Duration(milliseconds: 200));
      }
      expect(picture, findsOneWidget);
      expect(requests.first, endsWith('bytes=0-16383'));
      expect(requests.where((r) => !r.endsWith('bytes=0-16383')), isNotEmpty);
      final credit = tester
          .widget<Text>(find.byKey(const Key('radarCreditText')))
          .data!;
      expect(credit, startsWith('Radar '));
      expect(find.text(' · © EUMETNET'), findsOneWidget);
      expect(find.text('© OpenStreetMap contributors'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // Where it rains, the snow's grid points go to Open-Meteo (only those:
      // 0.05° steps, never the position), and the picture is drawn again
      // with stars where it snows, credited on the radar's line.
      int marks() =>
          (tester.state(find.byType(RadarOverlay)) as dynamic).markCount
              as int;
      for (var i = 0; i < 50 && marks() == 0; i++) {
        await tester.pump(const Duration(milliseconds: 200));
      }
      expect(weatherAsks, isNotEmpty);
      for (final ask in weatherAsks) {
        expect(ask.queryParameters.containsKey('elevation'), isFalse);
        for (final v in [
          ...ask.queryParameters['latitude']!.split(','),
          ...ask.queryParameters['longitude']!.split(','),
        ]) {
          final steps = double.parse(v) / 0.05;
          expect((steps - steps.round()).abs(), lessThan(1e-6), reason: v);
        }
      }
      expect(marks(), greaterThan(0));
      expect(find.text(' · Open-Meteo'), findsOneWidget);
      // The credit opens the legend and sources.
      await tester.tap(find.byKey(const Key('radarCredit')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('radarLegend')), findsOneWidget);
      expect(find.text('Snow'), findsOneWidget);
      await tester.tapAt(const Offset(10, 100)); // closes the sheet
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('radarLegend')), findsNothing);

      // The menu shows it on; switching it off removes picture and credit.
      await tester.tap(find.byKey(const Key('mapLayersMenu')));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<CheckedPopupMenuItem<String>>(
              find.byKey(const Key('radarToggleItem')),
            )
            .checked,
        isTrue,
      );
      await tester.tap(find.byKey(const Key('radarToggleItem')));
      await tester.pumpAndSettle();
      expect(picture, findsNothing);
      expect(find.byKey(const Key('radarCredit')), findsNothing);
      expect(dot.haloColor, 0);
      expect((await settings.load()).radarOverlay, isFalse);
    },
  );
}
