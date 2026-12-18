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
import '../../../core/weather/precip_grid.dart';
import '../../settings/application/settings_providers.dart';
import '../application/precip_providers.dart';
import '../application/radar_providers.dart';

/// The rain radar over the home map, below the track and location dot.
///
/// The radar picture is drawn into one image covering the screen plus half a
/// screen on every side, at the current zoom level, off the UI thread. Moving
/// the map within that only shifts the image; leaving it, changing the zoom
/// level, or a new radar picture (or newly loaded tiles) draws it again.
/// Until a new image is ready the old one stays, scaled to the new zoom, so
/// the radar doesn't blink while zooming. With the snow on, each picture
/// tells [PrecipController] which weather-grid points it needs, and is drawn
/// again when their values come in (stars where it snows).
class RadarOverlay extends ConsumerStatefulWidget {
  const RadarOverlay({super.key, required this.mapModel});

  final MapModel mapModel;

  @override
  ConsumerState<RadarOverlay> createState() => _RadarOverlayState();
}

/// The picture is at most this many pixels on a side (~4 MB): about two map
/// pixels a picture pixel on a phone, since it spans two screens each way.
const int _maxImageSide = 1024;

class _RadarOverlayState extends ConsumerState<RadarOverlay> {
  _Picture? _picture;

  /// Snow marks on the picture shown (for the GUI test).
  @visibleForTesting
  int get markCount => _picture?.marks.count ?? 0;

  /// The time the picture shown shows (for the GUI test): its first layer's.
  @visibleForTesting
  DateTime? get pictureTime => _picture?.plan.primary?.time;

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
    final observed = ref.watch(radarControllerProvider.select((s) => s.frame));
    final beyond = ref.watch(
      radarControllerProvider.select((s) => s.fallback),
    );
    // A forecast is drawn alone: only DWD's has one, and beside OPERA's
    // picture of now it would mix two times.
    final forecast = ref.watch(
      radarControllerProvider.select((s) => s.forecast),
    );
    final primary = forecast ?? observed;
    final fallback = forecast != null ? null : beyond;
    final snow = ref.watch(settingsProvider.select((s) => s.radarSnow));
    final precip = snow ? ref.watch(precipControllerProvider) : null;
    if (primary == null && fallback == null) {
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
              _consider(position, size, primary, fallback, precip);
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
  void _consider(
    MapPosition position,
    Size size,
    RadarFrame? primary,
    RadarFrame? fallback,
    PrecipState? precip,
  ) {
    final view = _viewRect(position, size);
    final current = _rendering ?? _settled;
    if (current != null &&
        identical(current.primary, primary) &&
        identical(current.fallback, fallback) &&
        current.zoom == position.zoomlevel &&
        current.precipVersion == precip?.version &&
        (current.precipVersion == null) == (precip == null) &&
        _contains(current.rect, view)) {
      return;
    }
    if (_rendering != null) {
      _replan = true;
      return;
    }
    final plan = _Plan.of(primary, fallback, position, view, precip);
    _rendering = plan;
    // Not during build: asking for tiles can change the radar's state.
    WidgetsBinding.instance.addPostFrameCallback((_) => _render(plan));
  }

  Future<void> _render(_Plan plan) async {
    try {
      if (!mounted) return;
      final controller = ref.read(radarControllerProvider.notifier);
      controller.request(plan.area);
      // DWD's picture first, then OPERA's for beyond it.
      final layers = <RadarRasterLayer>[];
      var anyLoaded = false;
      var primaryOutside = false;
      for (final frame in [?plan.primary, ?plan.fallback]) {
        final (:level, :tiles) = frame.tilesFor(plan.area);
        if (tiles.isEmpty) {
          if (identical(frame, plan.primary)) primaryOutside = true;
          continue;
        }
        layers.add(RadarRasterLayer.of(frame, level));
        if (tiles.any((i) => frame.tiles.containsKey(RadarTileKey(level, i)))) {
          anyLoaded = true;
        }
      }
      final forecast = plan.primary?.isForecast ?? false;
      // Wholly beyond DWD's grid: OPERA's picture is needed (not while a
      // forecast is drawn: it's DWD's alone).
      if (primaryOutside && !forecast) {
        controller.coverage(beyondPrimary: true, primaryDrawn: false);
      }
      if (layers.isEmpty) {
        // Outside every radar's coverage: nothing to draw.
        if (mounted) setState(() => _setPicture(null));
        return;
      }
      if (!anyLoaded) {
        // Tiles still loading: keep the old image; the loaded tiles come as
        // a new frame, which plans again.
        return;
      }
      // As fine as the size limit allows at every zoom: the radar is a
      // smooth field now, and a coarse picture scaled up would show its
      // pixels at the rain's edge.
      final pixelSize = math.max(
        1.0,
        math.max(plan.rect.width, plan.rect.height) / _maxImageSide,
      );
      final width = (plan.rect.width / pixelSize).ceil();
      final height = (plan.rect.height / pixelSize).ceil();
      final job = RadarRasterJob(
        layers: layers,
        mapSize: plan.mapSize,
        left: plan.rect.left,
        top: plan.rect.top,
        pixelSize: pixelSize,
        width: width,
        height: height,
        precip: plan.precip,
      );
      final raster = await ref.read(radarRasterizerProvider)(job);
      final image = await _decode(raster.rgba, width, height);
      if (!mounted) {
        image.dispose();
        return;
      }
      if (plan.primary != null && !primaryOutside && !forecast) {
        // Whether some of it is beyond DWD's coverage, and whether any of
        // it is DWD's (for the credit and the time shown).
        controller.coverage(
          beyondPrimary: raster.beyondFirst,
          primaryDrawn: raster.layersUsed & 1 != 0,
        );
      }
      if (plan.precip != null) {
        // Not during a build: fetching changes the snow's state.
        final centre = plan.area;
        ref.read(precipControllerProvider.notifier).want(
          raster.wanted,
          latitude: (centre.north + centre.south) / 2,
          longitude: (centre.west + centre.east) / 2,
        );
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
            _Marks.of(raster),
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
    this.primary,
    this.fallback,
    this.zoom,
    this.rect,
    this.mapSize,
    this.area,
    this.metersPerMapPixel,
    this.precip,
    this.precipVersion,
  );

  factory _Plan.of(
    RadarFrame? primary,
    RadarFrame? fallback,
    MapPosition position,
    Rect view,
    PrecipState? precip,
  ) {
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
    final step = precipStepFor(
      south: south,
      west: west,
      north: north,
      east: east,
    );
    return _Plan(
      primary,
      fallback,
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
      precip?.fieldFor(step),
      precip?.version,
    );
  }

  /// DWD's picture and OPERA's (beyond DWD's reach); at least one.
  final RadarFrame? primary;
  final RadarFrame? fallback;
  final int zoom;

  /// In map pixels at [zoom].
  final Rect rect;
  final double mapSize;
  final RadarArea area;
  final double metersPerMapPixel;

  /// The snow shares it's drawn with, and which fetch they're from; null
  /// with the snow switched off.
  final PrecipField? precip;
  final int? precipVersion;
}

/// Snow marks as line segments (stars: three crossing strokes) and points
/// (drops between them where it's sleet), in map pixels from the picture's
/// top-left, ready for [Canvas.drawRawPoints].
class _Marks {
  _Marks(this.strokes, this.drops);

  factory _Marks.of(RadarRaster raster) {
    final m = raster.marks;
    var stars = 0;
    for (var i = 2; i < m.length; i += 3) {
      if (m[i] == kRadarMarkSnow) stars++;
    }
    final strokes = Float32List(stars * 12);
    final drops = Float32List((raster.markCount - stars) * 2);
    var s = 0, d = 0;
    for (var i = 0; i + 2 < m.length; i += 3) {
      final x = m[i], y = m[i + 1];
      if (m[i + 2] == kRadarMarkSnow) {
        for (final (dx, dy) in _arms) {
          strokes[s++] = x - dx;
          strokes[s++] = y - dy;
          strokes[s++] = x + dx;
          strokes[s++] = y + dy;
        }
      } else {
        drops[d++] = x;
        drops[d++] = y;
      }
    }
    return _Marks(strokes, drops);
  }

  /// A six-armed star 6.4 px across: three strokes 60° apart.
  static const _arms = [(0.0, 3.2), (2.77, 1.6), (2.77, -1.6)];

  final Float32List strokes;
  final Float32List drops;

  bool get isEmpty => strokes.isEmpty && drops.isEmpty;
  int get count => strokes.length ~/ 12 + drops.length ~/ 2;
}

class _Picture {
  _Picture(this.image, this.plan, this.rect, this.marks);
  final ui.Image image;
  final _Plan plan;

  /// Where [image] goes, in map pixels at [plan]'s zoom.
  final Rect rect;

  /// Stars and drops where it snows.
  final _Marks marks;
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
    final marks = picture.marks;
    if (marks.isEmpty) return;
    // White, with a dark edge so they show on the light map styles too.
    canvas.save();
    canvas.translate(r.left * f - center.x, r.top * f - center.y);
    canvas.scale(f);
    for (final (color, width, dot) in _markPaints) {
      final paint = Paint()
        ..color = color
        ..strokeWidth = width / f
        ..strokeCap = StrokeCap.round;
      canvas.drawRawPoints(ui.PointMode.lines, marks.strokes, paint);
      canvas.drawRawPoints(
        ui.PointMode.points,
        marks.drops,
        paint..strokeWidth = dot / f,
      );
    }
    canvas.restore();
  }

  /// Edge, then fill: colour, stroke width, drop size (screen pixels).
  static const _markPaints = [
    (Color(0x59000000), 2.6, 4.6),
    (Color(0xF2FFFFFF), 1.2, 3.0),
  ];

  @override
  bool shouldRepaint(_RadarPainter old) =>
      !identical(old.picture, picture) || old.position != position;
}
