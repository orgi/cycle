import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:cycle/core/weather/hourly_forecast.dart';
import 'package:cycle/core/weather/ride_weather.dart';
import 'package:cycle/features/tracks/presentation/widgets/ride_wind_marker.dart';
import 'package:cycle/features/weather/presentation/wind_arrow.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mapsforge_flutter_core/model.dart';
import 'package:mapsforge_flutter_core/projection.dart';
import 'package:mapsforge_flutter_renderer/ui.dart';

final _degPerMeter =
    1 / (6371000 * math.pi / 180 * math.cos(48 * math.pi / 180));

/// 2 km east along 48° N at 25 km/h and back, a point a second.
List<RideSample> outAndBack() {
  final out = <RideSample>[];
  var lon = 11.0;
  var t = DateTime.utc(2026, 12, 12, 8, 20);
  const mps = 25 / 3.6;
  void add() => out.add((
        time: t,
        latitude: 48.0,
        longitude: lon,
        altitude: 500,
        speedMps: mps,
      ));
  add();
  for (final sign in [1, -1]) {
    for (var s = 0; s < (2000 / mps).round(); s++) {
      lon += sign * mps * _degPerMeter;
      t = t.add(const Duration(seconds: 1));
      add();
    }
  }
  return out;
}

void main() {
  final samples = outAndBack();
  final forecast = HourlyForecast(
    times: [for (var h = 8; h <= 10; h++) DateTime.utc(2026, 12, 12, h)],
    temperatureC: List.filled(3, 10),
    precipitationMm: List.filled(3, 0),
    snowfallCm: List.filled(3, 0),
    probabilityPercent: List.filled(3, null),
    weatherCode: List.filled(3, 3),
    windKmh: List.filled(3, 20),
    windFromDegrees: List.filled(3, 90), // from the east
  );
  final places = rideWeatherPlaces(samples);
  final weather = RideWeather(places, [for (final _ in places) forecast]);

  /// Renders [marker] at [zoom] with the canvas centred on [x], [y]
  /// (absolute map pixels) and returns the centre pixel (RGBA).
  Future<int> renderAt(RideWindArrowsMarker marker, int zoom,
      {double? x, double? y}) async {
    const side = 64;
    final projection = PixelProjection(zoom);
    final c = projection.latLonToPixel(const LatLong(48, 11));
    final recorder = ui.PictureRecorder();
    marker.render(UiRenderContext(
      canvas: UiCanvas(ui.Canvas(recorder), const ui.Size(64, 64)),
      reference: Mappoint((x ?? c.x) - side / 2, (y ?? c.y) - side / 2),
      projection: projection,
    ));
    final image = await recorder.endRecording().toImage(side, side);
    final bytes = (await image.toByteData())!;
    image.dispose();
    return bytes.getUint32((side ~/ 2 * side + side ~/ 2) * 4);
  }

  testWidgets('blowing west along the track, red out and green back',
      (tester) async {
    final marker = RideWindArrowsMarker(samples: samples, weather: weather);
    await tester.runAsync(() => renderAt(marker, 16));
    final arrows = marker.arrows;
    // 70 px at zoom 16 is ~117 m here: 4 km of ride → ~34 arrows.
    expect(arrows.length, inInclusiveRange(30, 36));
    expect(arrows.every((a) => a.toward == 270), isTrue);
    final half = arrows.length ~/ 2;
    for (final a in arrows.take(half - 1)) {
      expect(a.color.toARGB32(), kHeadwindColor.toARGB32());
    }
    for (final a in arrows.skip(half + 1)) {
      expect(a.color.toARGB32(), kTailwindColor.toARGB32());
    }

    // Drawn where it says: the first arrow's middle is its colour.
    final first = arrows.first;
    final rgba = (await tester.runAsync(
        () => renderAt(marker, 16, x: first.x, y: first.y)))!;
    expect(rgba >>> 24, greaterThan(200)); // red
    expect((rgba >> 16) & 0xFF, inInclusiveRange(60, 150)); // green
    expect(rgba & 0xFF, 255); // opaque
  });

  testWidgets('beside the track, right of the way: out below an eastward '
      'track, back above it', (tester) async {
    final marker = RideWindArrowsMarker(samples: samples, weather: weather);
    await tester.runAsync(() => renderAt(marker, 16));
    final trackY =
        PixelProjection(16).latLonToPixel(const LatLong(48, 11)).y;
    final arrows = marker.arrows;
    final half = arrows.length ~/ 2;
    for (final a in arrows.take(half - 1)) {
      expect(a.y - trackY, closeTo(12, 0.01)); // south of the way east
    }
    for (final a in arrows.skip(half + 1)) {
      expect(a.y - trackY, closeTo(-12, 0.01)); // north of the way west
    }
  });

  testWidgets('zoomed in: every arrow stays, one more between', (tester) async {
    // Without the sideways offset, which doesn't grow with the zoom.
    final marker =
        RideWindArrowsMarker(samples: samples, weather: weather, offsetPx: 0);
    await tester.runAsync(() => renderAt(marker, 16));
    final z16 = [for (final a in marker.arrows) (a.x * 2, a.y * 2)];
    await tester.runAsync(() => renderAt(marker, 17));
    final z17 = [for (final a in marker.arrows) (a.x, a.y)];
    expect(z17.length, inInclusiveRange(z16.length * 2 - 1, z16.length * 2 + 1));
    for (final (x, y) in z16) {
      expect(
          z17.any((p) => (p.$1 - x).abs() < 0.01 && (p.$2 - y).abs() < 0.01),
          isTrue);
    }
  });
}
