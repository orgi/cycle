import 'dart:convert';

import 'package:cycle/app.dart';
import 'package:cycle/core/models/geo_sample.dart';
import 'package:cycle/core/radar/dwd_radar_source.dart';
import 'package:cycle/core/radar/laea_projection.dart';
import 'package:cycle/core/radar/radar_source.dart';
import 'package:cycle/features/dashboard/application/ride_providers.dart';
import 'package:cycle/features/map/presentation/live_track_marker.dart';
import 'package:cycle/features/map/presentation/map_screen.dart';
import 'package:cycle/core/weather/open_meteo.dart';
import 'package:cycle/features/radar/application/radar_providers.dart';
import 'package:cycle/features/radar/presentation/radar_credit.dart';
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
/// radar "servers": DWD's map server (the newest time and GeoTIFF tiles,
/// rain over Munich) and an OPERA-style file with rain over Monaco (the
/// bundled demo map, beyond DWD's radars) — the real download/decode/draw
/// path, minus the network.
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
      // DWD's map server: the newest analysis 5 minutes back, and 4.8 mm/h
      // (0.4 mm in 5 minutes) within ~10 km of Munich, nothing elsewhere.
      final dwdAsks = <Uri>[];
      final utc = DateTime.now().toUtc();
      final reference = DateTime.utc(
        utc.year,
        utc.month,
        utc.day,
        utc.hour,
        utc.minute - utc.minute % 5,
      ).subtract(const Duration(minutes: 5));
      final dwd = MockClient((r) async {
        dwdAsks.add(r.url);
        if (r.url.path.endsWith('/wms')) {
          return http.Response(
            jsonEncode({
              'features': [
                {
                  'properties': {
                    'RV_ANALYSIS': 0,
                    'TIME': reference
                        .add(const Duration(minutes: 5))
                        .toIso8601String(),
                    'REFERENCE_TIME': reference.toIso8601String(),
                  },
                },
              ],
            }),
            200,
          );
        }
        final q = Uri.decodeComponent(r.url.query);
        // A forecast (its time after the analysis named): the rain moved
        // east, 0.01° a minute.
        final asked = DateTime.parse(
          RegExp(r'time\("([^"]+)"\)').firstMatch(q)![1]!,
        );
        final from = DateTime.parse(
          RegExp(r'REFERENCE_TIME\("([^"]+)"\)').firstMatch(q)![1]!,
        );
        final rainLon = 11.58 + 0.01 * asked.difference(from).inMinutes;
        final lat = RegExp(r'Lat\(([-\d.]+),([-\d.]+)\)').firstMatch(q)!;
        final lon = RegExp(r'Long\(([-\d.]+),([-\d.]+)\)').firstMatch(q)!;
        final south = double.parse(lat[1]!), north = double.parse(lat[2]!);
        final west = double.parse(lon[1]!), east = double.parse(lon[2]!);
        return http.Response.bytes(
          buildTestGeographicTiff(
            width: ((east - west) / 0.013).ceil(),
            height: ((north - south) / 0.009).ceil(),
            west: west,
            north: north,
            sample: (c, row) {
              final la = north - (row + 0.5) * 0.009;
              final lo = west + (c + 0.5) * 0.013;
              return (la - 48.14).abs() < 0.09 && (lo - rainLon).abs() < 0.13
                  ? 0.4
                  : -0.001;
            },
          ),
          200,
        );
      });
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
            radarSourceProvider.overrideWithValue(DwdRadarSource(client: dwd)),
            radarFallbackSourceProvider.overrideWithValue(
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
      expect(dwdAsks, isEmpty);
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

      // DWD's newest time (asked at a fixed point); Monaco is beyond DWD's
      // radars, so OPERA's newest frame's header, then only the tile around
      // Monaco, then the picture (drawn off the UI thread).
      final picture = find.byKey(const Key('radarPicture'));
      for (var i = 0; i < 50 && picture.evaluate().isEmpty; i++) {
        await tester.pump(const Duration(milliseconds: 200));
      }
      expect(picture, findsOneWidget);
      expect(dwdAsks, hasLength(1));
      expect(dwdAsks.single.queryParameters['bbox'], '10.49,50.99,10.51,51.01');
      expect(requests.first, endsWith('bytes=0-16383'));
      expect(requests.where((r) => !r.endsWith('bytes=0-16383')), isNotEmpty);
      final credit = tester
          .widget<Text>(find.byKey(const Key('radarCreditText')))
          .data!;
      expect(credit, startsWith('Radar '));
      expect(find.text(' · © EUMETNET'), findsOneWidget);
      expect(find.text(' · © DWD'), findsNothing, reason: 'none of it drawn');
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

      // In Munich (the map follows the first fix): DWD's picture, from one
      // tile of DWD's map server with the rider's area in it, credited to
      // DWD with its time; OPERA's isn't needed there.
      final operaAsks = requests.length;
      location.emit(
        GeoSample(
          latitude: 48.14,
          longitude: 11.58,
          time: DateTime.now().toUtc(),
          speedMps: 0,
          altitudeMeters: 520,
          accuracyMeters: 4,
        ),
      );
      final dwdCredit = find.text(' · © DWD');
      for (var i = 0; i < 50 && dwdCredit.evaluate().isEmpty; i++) {
        await tester.pump(const Duration(milliseconds: 200));
      }
      expect(dwdCredit, findsOneWidget);
      expect(find.text(' · © EUMETNET'), findsNothing);
      expect(picture, findsOneWidget);
      final tiles = dwdAsks.where((u) => u.path.endsWith('/wcs')).toList();
      expect(tiles, isNotEmpty);
      for (final t in tiles) {
        final q = Uri.decodeComponent(t.query);
        expect(q, contains('dwd__Niederschlagsradar'));
        expect(q, contains('time("${reference.toIso8601String()}")'));
      }
      final local = reference.toLocal();
      expect(
        tester.widget<Text>(find.byKey(const Key('radarCreditText'))).data,
        startsWith(
          'Radar ${local.hour.toString().padLeft(2, '0')}:'
          '${local.minute.toString().padLeft(2, '0')}',
        ),
      );
      expect(requests.length, operaAsks, reason: 'nothing more from OPERA');
      expect(tester.takeException(), isNull);

      // DWD's 2-hour forecast, from the layers menu: the bar over the
      // bottom tiles, at the picture itself.
      DateTime? pictureTime() =>
          (tester.state(find.byType(RadarOverlay)) as dynamic).pictureTime
              as DateTime?;
      String hhmm(DateTime t) {
        final l = t.toLocal();
        return '${l.hour.toString().padLeft(2, '0')}:'
            '${l.minute.toString().padLeft(2, '0')}';
      }

      expect(pictureTime(), reference);
      await tester.tap(find.byKey(const Key('mapLayersMenu')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('radarForecastItem')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('radarForecastBar')), findsOneWidget);
      expect(
        tester.widget<Text>(find.byKey(const Key('radarForecastOffset'))).data,
        'Radar',
      );
      // An hour ahead (the slider's middle): DWD's forecast made from the
      // picture shown — the request names both — drawn alone, its time on
      // the credit line in the forecast's colour.
      final tilesBefore = dwdAsks.length;
      final slider = find.byKey(const Key('radarForecastSlider'));
      await tester.tapAt(tester.getCenter(slider));
      final ahead = reference.add(const Duration(hours: 1));
      for (var i = 0; i < 50 && pictureTime() != ahead; i++) {
        await tester.pump(const Duration(milliseconds: 200));
      }
      expect(
        tester.widget<Text>(find.byKey(const Key('radarForecastOffset'))).data,
        '+60 min',
      );
      expect(pictureTime(), ahead);
      final forecastTiles = dwdAsks.skip(tilesBefore).toList();
      expect(forecastTiles, isNotEmpty);
      for (final t in forecastTiles) {
        final q = Uri.decodeComponent(t.query);
        expect(q, contains('time("${ahead.toIso8601String()}")'));
        expect(
          q,
          contains('REFERENCE_TIME("${reference.toIso8601String()}")'),
        );
      }
      final forecastCredit = tester.widget<Text>(
        find.byKey(const Key('radarCreditText')),
      );
      expect(forecastCredit.data, 'Forecast ${hhmm(ahead)}');
      expect(forecastCredit.style!.color, kRadarForecastColor);
      expect(find.text(' · © DWD'), findsOneWidget);
      expect(requests.length, operaAsks, reason: 'OPERA has no forecast');

      // Played: it steps on by itself, loading the steps ahead.
      await tester.tap(find.byKey(const Key('radarForecastPlay')));
      for (var i = 0; i < 50 && pictureTime() == ahead; i++) {
        await tester.pump(const Duration(milliseconds: 200));
      }
      expect(pictureTime()!.isAfter(ahead), isTrue);
      await tester.tap(find.byKey(const Key('radarForecastPlay'))); // pause
      await tester.pump();

      // Closed: the picture of now again.
      await tester.tap(find.byKey(const Key('radarForecastClose')));
      for (var i = 0; i < 50 && pictureTime() != reference; i++) {
        await tester.pump(const Duration(milliseconds: 200));
      }
      expect(find.byKey(const Key('radarForecastBar')), findsNothing);
      expect(pictureTime(), reference);
      expect(
        tester.widget<Text>(find.byKey(const Key('radarCreditText'))).data,
        startsWith('Radar ${hhmm(reference)}'),
      );
      expect(tester.takeException(), isNull);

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
