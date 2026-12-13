import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:mapsforge_flutter/marker.dart';
import 'package:mapsforge_flutter_core/model.dart';
import 'package:mapsforge_flutter_core/projection.dart';
import 'package:mapsforge_flutter_renderer/ui.dart';

import '../../../../core/weather/ride_weather.dart';
import '../../../map/presentation/map_wind_arrow_painter.dart';
import '../../../weather/presentation/wind_arrow.dart';

/// Small wind arrows along a ride on its map: where the wind blew (north
/// up) when the rider was there, coloured by its part along their way
/// (`windColor`: red against, green behind, white across or standing).
///
/// About [spacingPx] apart on screen at every zoom: the arrows sit at whole
/// multiples of a distance that halves with each zoom step, so zooming in
/// keeps every arrow and adds one between.
///
/// Each sits [offsetPx] to the right of the way the rider went there, beside
/// the track rather than on it: the speed colours stay visible, and on a
/// road ridden out and back the two ways' arrows (often different colours)
/// sit on either side instead of on top of each other.
class RideWindArrowsMarker extends Marker<Object> {
  RideWindArrowsMarker({
    required this.samples,
    required this.weather,
    this.spacingPx = 70,
    this.offsetPx = 12,
    super.zoomlevelRange,
  });

  final List<RideSample> samples;
  final RideWeather weather;
  final double spacingPx;
  final double offsetPx;

  // Per zoom: each arrow's place in absolute map pixels, where it points and
  // its colour.
  int? _zoom;
  List<({double x, double y, double toward, ui.Color color})> _arrows =
      const [];

  /// The arrows at the zoom last drawn, for tests.
  @visibleForTesting
  List<({double x, double y, double toward, ui.Color color})> get arrows =>
      _arrows;

  @override
  Future<void> changeZoomlevel(int zoomlevel, PixelProjection projection) async {}

  @override
  bool shouldPaint(BoundingBox boundary, int zoomlevel) =>
      samples.length >= 2 && zoomlevelRange.isWithin(zoomlevel);

  void _place(PixelProjection projection) {
    final zoom = projection.scalefactor.zoomlevel;
    if (_zoom == zoom) return;
    _zoom = zoom;
    final mid = samples[samples.length ~/ 2];
    final metersPerPixel =
        projection.meterPerPixel(LatLong(mid.latitude, mid.longitude));
    final out = <({double x, double y, double toward, ui.Color color})>[];
    for (final a in rideWindArrows(samples, weather,
        spacingMeters: spacingPx * metersPerPixel)) {
      final p = projection.latLonToPixel(LatLong(a.latitude, a.longitude));
      final (dx, dy) = _rightOf(a.headingDegrees);
      out.add((
        x: p.x + dx,
        y: p.y + dy,
        toward: (a.windFromDegrees + 180) % 360,
        color: windColor(a.headwindKmh, neutral: const ui.Color(0xFFFFFFFF)),
      ));
    }
    _arrows = out;
  }

  /// [offsetPx] to the right of [headingDegrees] in map pixels (north up,
  /// y down); none where the rider stood.
  (double, double) _rightOf(double? headingDegrees) {
    if (headingDegrees == null) return (0, 0);
    final right = (headingDegrees + 90) * math.pi / 180;
    return (math.sin(right) * offsetPx, -math.cos(right) * offsetPx);
  }

  @override
  void render(UiRenderContext renderContext) {
    final projection = renderContext.projection;
    if (!zoomlevelRange.isWithin(projection.scalefactor.zoomlevel)) return;
    if (samples.length < 2) return;
    _place(projection);
    final canvas = renderContext.canvas.expose();
    final rx = renderContext.reference.x;
    final ry = renderContext.reference.y;
    const cull = 1800.0;
    for (final a in _arrows) {
      final x = a.x - rx, y = a.y - ry;
      if (x < -cull || x > cull || y < -cull || y > cull) continue;
      paintMapWindArrow(
        canvas,
        ui.Offset(x, y),
        a.toward,
        a.color,
        length: 16,
        head: 6.5,
        halfHead: 4.5,
        shaft: 2.2,
        edge: 2.5,
      );
    }
  }
}
