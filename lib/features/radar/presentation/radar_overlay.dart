import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mapsforge_flutter/mapsforge.dart';
// The same transform the map's tiles and markers are drawn through (pinch
// scale, position shift); not exported by the package.
// ignore: implementation_imports
import 'package:mapsforge_flutter/src/transform_widget.dart';
import 'package:mapsforge_flutter_core/utils.dart';

import '../../../core/radar/radar_frame.dart';
import '../../../core/radar/radar_raster.dart';
import '../application/radar_providers.dart';

/// The rain radar over the home map, below the track and location dot.
///
/// The radar picture is drawn into one image covering the screen plus half a
/// screen on every side, at the current zoom level, off the UI thread. Moving
/// the map within that only shifts the image; leaving it, changing the zoom
/// level, or a new radar picture (or newly loaded tiles) draws it again.
/// Until a new image is ready the old one stays, scaled to the new zoom, so
/// the radar doesn't blink while zooming.
class RadarOverlay extends ConsumerStatefulWidget {
  const RadarOverlay({super.key, required this.mapModel});

  final MapModel mapModel;

  @override
  ConsumerState<RadarOverlay> createState() => _RadarOverlayState();
}

/// An image picture pixel is at most this many map pixels…
const int _maxImageSide = 1024;

/// …and a radar pixel spans about this many picture pixels when zoomed in
/// (the map smooths the rest when scaling the image up).
const double _pixelsPerRadarPixel = 3;

class _RadarOverlayState extends ConsumerState<RadarOverlay> {
  _Picture? _picture;

  /// The image being drawn, and the last plan dealt with — drawn, nothing to
  /// draw there, or waiting for its tiles (they arrive as a new frame).
  _Plan? _rendering;
  _Plan? _settled;
  bool _replan = false;

  @override
  void dispose() {
    _picture?.image.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final frame = ref.watch(radarControllerProvider.select((s) => s.frame));
    if (frame == null) {
      _setPicture(null);
      _settled = null;
      return const SizedBox.shrink();
    }
    return IgnorePointer(
      child: LayoutBuilder(
        builder: (context, constraints) {
          final size = constraints.biggest;
          return StreamBuilder<MapPosition>(
            stream: widget.mapModel.positionStream,
            initialData: widget.mapModel.lastPosition,
            builder: (context, snapshot) {
              final position = snapshot.data;
              if (position == null || size.isEmpty) {
                return const SizedBox.shrink();
              }
              _consider(position, size, frame);
              final picture = _picture;
              if (picture == null) return const SizedBox.shrink();
              return TransformWidget(
                mapCenter: position.getCenter(),
                mapPosition: position,
                screensize: size,
                child: CustomPaint(
                  key: const Key('radarPicture'),
                  painter: _RadarPainter(picture, position),
                  child: const SizedBox.expand(),
                ),
              );
            },
          );
        },
      ),
    );
  }

  /// Plans a new image if the shown one doesn't fit [position] any more.
  void _consider(MapPosition position, Size size, RadarFrame frame) {
    final view = _viewRect(position, size);
    final current = _rendering ?? _settled;
    if (current != null &&
        identical(current.frame, frame) &&
        current.zoom == position.zoomlevel &&
        _contains(current.rect, view)) {
      return;
    }
    if (_rendering != null) {
      _replan = true;
      return;
    }
    final plan = _Plan.of(frame, position, view);
    _rendering = plan;
    // Not during build: asking for tiles can change the radar's state.
    WidgetsBinding.instance.addPostFrameCallback((_) => _render(plan));
  }

  Future<void> _render(_Plan plan) async {
    try {
      if (!mounted) return;
      ref.read(radarControllerProvider.notifier).request(plan.area);
      final (:level, :tiles) = radarTilesFor(plan.frame.image, plan.area);
      if (tiles.isEmpty) {
        // Outside the radar's coverage: nothing to draw.
        if (mounted) setState(() => _setPicture(null));
        return;
      }
      if (!tiles.any(
        (i) => plan.frame.tiles.containsKey(RadarTileKey(level, i)),
      )) {
        // Tiles still loading: keep the old image; the loaded tiles come as
        // a new frame, which plans again.
        return;
      }
      final cellMeters = plan.frame.image.pixelSizeXOf(level);
      var pixelSize = math.max(
        1.0,
        cellMeters / plan.metersPerMapPixel / _pixelsPerRadarPixel,
      );
      pixelSize = math.max(
        pixelSize,
        math.max(plan.rect.width, plan.rect.height) / _maxImageSide,
      );
      final width = (plan.rect.width / pixelSize).ceil();
      final height = (plan.rect.height / pixelSize).ceil();
      final job = RadarRasterJob.of(
        plan.frame,
        level,
        mapSize: plan.mapSize,
        left: plan.rect.left,
        top: plan.rect.top,
        pixelSize: pixelSize,
        width: width,
        height: height,
      );
      final rgba = await ref.read(radarRasterizerProvider)(job);
      final image = await _decode(rgba, width, height);
      if (!mounted) {
        image.dispose();
        return;
      }
      setState(
        () => _setPicture(
          _Picture(
            image,
            plan,
            Rect.fromLTWH(
              plan.rect.left,
              plan.rect.top,
              width * pixelSize,
              height * pixelSize,
            ),
          ),
        ),
      );
    } finally {
      _settled = plan;
      _rendering = null;
      if (_replan && mounted) {
        // The map moved on meanwhile: plan from its newest position.
        _replan = false;
        setState(() {});
      }
    }
  }

  void _setPicture(_Picture? picture) {
    _picture?.image.dispose();
    _picture = picture;
  }

  static Future<ui.Image> _decode(Uint8List rgba, int width, int height) {
    final done = Completer<ui.Image>();
    ui.decodeImageFromPixels(
      rgba,
      width,
      height,
      ui.PixelFormat.rgba8888,
      done.complete,
    );
    return done.future;
  }

  /// The map pixels on screen at [position] (pinch scale included).
  static Rect _viewRect(MapPosition position, Size size) {
    final dsf = MapsforgeSettingsMgr().getDeviceScaleFactor();
    final c = position.getCenter();
    final halfW = size.width * dsf / 2 / position.scale;
    final halfH = size.height * dsf / 2 / position.scale;
    return Rect.fromLTRB(c.x - halfW, c.y - halfH, c.x + halfW, c.y + halfH);
  }

  static bool _contains(Rect outer, Rect inner) =>
      inner.left >= outer.left &&
      inner.top >= outer.top &&
      inner.right <= outer.right &&
      inner.bottom <= outer.bottom;
}

/// One image to draw: the screen plus half a screen around it.
class _Plan {
  _Plan(
    this.frame,
    this.zoom,
    this.rect,
    this.mapSize,
    this.area,
    this.metersPerMapPixel,
  );

  factory _Plan.of(RadarFrame frame, MapPosition position, Rect view) {
    final projection = position.projection;
    final mapSize = projection.longitudeToPixelX(180);
    final rect = Rect.fromCenter(
      center: view.center,
      width: view.width * 2,
      height: view.height * 2,
    ).intersect(Rect.fromLTWH(0, 0, mapSize, mapSize));
    final north = projection.pixelYToLatitude(rect.top);
    final south = projection.pixelYToLatitude(rect.bottom);
    final west = projection.pixelXToLongitude(rect.left);
    final east = projection.pixelXToLongitude(rect.right);
    final lat = projection.pixelYToLatitude(view.center.dy);
    final metersPerMapPixel =
        2 * math.pi * 6378137 * math.cos(lat * math.pi / 180) / mapSize;
    return _Plan(
      frame,
      position.zoomlevel,
      rect,
      mapSize,
      RadarArea(
        south: south,
        west: west,
        north: north,
        east: east,
        metersPerPixel: metersPerMapPixel,
      ),
      metersPerMapPixel,
    );
  }

  final RadarFrame frame;
  final int zoom;

  /// In map pixels at [zoom].
  final Rect rect;
  final double mapSize;
  final RadarArea area;
  final double metersPerMapPixel;
}

class _Picture {
  _Picture(this.image, this.plan, this.rect);
  final ui.Image image;
  final _Plan plan;

  /// Where [image] goes, in map pixels at [plan]'s zoom.
  final Rect rect;
}

class _RadarPainter extends CustomPainter {
  _RadarPainter(this.picture, this.position);

  final _Picture picture;
  final MapPosition position;

  @override
  void paint(Canvas canvas, Size size) {
    final center = position.getCenter();
    // The image may be from another zoom level until the new one is drawn.
    final f = math.pow(2, position.zoomlevel - picture.plan.zoom).toDouble();
    final r = picture.rect;
    final image = picture.image;
    canvas.drawImageRect(
      image,
      Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
      Rect.fromLTWH(
        r.left * f - center.x,
        r.top * f - center.y,
        r.width * f,
        r.height * f,
      ),
      Paint()..filterQuality = FilterQuality.medium,
    );
  }

  @override
  bool shouldRepaint(_RadarPainter old) =>
      !identical(old.picture, picture) || old.position != position;
}
