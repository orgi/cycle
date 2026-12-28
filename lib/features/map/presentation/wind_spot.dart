import 'dart:math' as math;

import 'package:mapsforge_flutter_core/model.dart';
import 'package:mapsforge_flutter_core/projection.dart';

/// Called with a line segment's ends, in screen pixels relative to the dot.
typedef SegmentVisitor =
    void Function(double ax, double ay, double bx, double by);

/// A line on the map that the wind arrow beside the location dot keeps clear
/// of: the recorded track, the followed route.
abstract interface class MapLine {
  /// Changes whenever the line does (a fix appended), so a placement made for
  /// it can be reused until then.
  int get lineVersion;

  /// Calls [visit] for every segment that comes within [radius] pixels of
  /// ([x], [y]) — absolute map pixels at [projection]'s zoom — with its ends
  /// relative to that point.
  void segmentsNear(
    PixelProjection projection,
    double x,
    double y,
    double radius,
    SegmentVisitor visit,
  );
}

/// Calls [visit] for the segments of [pixels] (absolute map pixels) that come
/// within [radius] of ([x], [y]), relative to it. For [MapLine]s.
void visitSegmentsNear(
  List<Mappoint> pixels,
  double x,
  double y,
  double radius,
  SegmentVisitor visit,
) {
  for (var i = 1; i < pixels.length; i++) {
    final a = pixels[i - 1], b = pixels[i];
    if (math.min(a.x, b.x) > x + radius ||
        math.max(a.x, b.x) < x - radius ||
        math.min(a.y, b.y) > y + radius ||
        math.max(a.y, b.y) < y - radius) {
      continue;
    }
    visit(a.x - x, a.y - y, b.x - x, b.y - y);
  }
}

/// Where the wind arrow and its speed go beside the location dot.
///
/// One of eight places around the dot, by screen bearing (0, 45, … 315;
/// 0 = up, clockwise — the map is north up): the arrow centred there, turned
/// where the wind blows, the speed further out the same way. The place is
/// chosen to keep both clear of the lines near the dot (the track behind the
/// rider, the route ahead and behind) — not on the upwind side, which put
/// the arrow onto the route in a headwind and onto the track in a tailwind.
class WindSpot {
  WindSpot({
    required this.dotRadius,
    required this.labelWidth,
    required this.labelHeight,
  });

  /// The dot's extent (with its edge and halo), in pixels.
  final double dotRadius;

  /// The speed's size, in pixels.
  final double labelWidth;
  final double labelHeight;

  /// The arrow's length (tail to tip), in pixels.
  static const double arrowLength = 24;

  /// Room taken around the arrow's centre: half its length, its dark edge and
  /// a little more.
  static const double arrowRadius = arrowLength / 2 + 3;

  /// Between the dot's edge and the arrow's room.
  static const double gap = 3;

  /// Between the arrow's room and the speed.
  static const double labelGap = 1;

  /// Around the speed (its dark edge).
  static const double labelMargin = 2;

  /// A place is clear when every line stays this far from the arrow's and
  /// the speed's room.
  static const double clearEnough = 2;

  /// Only lines this close to the dot can touch a place.
  double get reach =>
      dotRadius + gap + 2 * arrowRadius + labelGap + labelWidth + labelMargin;

  static (double, double) _unit(int bearing) {
    final a = bearing * math.pi / 180;
    return (math.sin(a), -math.cos(a));
  }

  /// The arrow's centre at [bearing], relative to the dot.
  (double, double) arrowAt(int bearing) {
    final (ux, uy) = _unit(bearing);
    final d = dotRadius + gap + arrowRadius;
    return (ux * d, uy * d);
  }

  /// The speed's centre at [bearing], relative to the dot: just beyond the
  /// arrow's room, however wide the text is in that direction.
  (double, double) labelAt(int bearing) {
    final (ux, uy) = _unit(bearing);
    final d =
        dotRadius +
        gap +
        2 * arrowRadius +
        labelGap +
        ux.abs() * labelWidth / 2 +
        uy.abs() * labelHeight / 2;
    return (ux * d, uy * d);
  }

  /// How far the nearest of [segments] stays from the arrow's and the speed's
  /// room at [bearing], in pixels (negative: across it); infinite without
  /// any.
  double clearance(
    int bearing,
    List<(double, double, double, double)> segments,
  ) {
    final (sx, sy) = arrowAt(bearing);
    final (lx, ly) = labelAt(bearing);
    // The speed's room as a horizontal capsule.
    final half = math.max(0.0, labelWidth / 2 - labelHeight / 2);
    final r = labelHeight / 2 + labelMargin;
    var best = double.infinity;
    for (final (ax, ay, bx, by) in segments) {
      final toArrow = _pointToSegment(sx, sy, ax, ay, bx, by) - arrowRadius;
      final toLabel =
          _segmentToSegment(lx - half, ly, lx + half, ly, ax, ay, bx, by) - r;
      best = math.min(best, math.min(toArrow, toLabel));
    }
    return best;
  }

  /// The places in the order they're tried: beside the direction of travel
  /// ([headingDegrees], right first), the ones behind before the ones ahead
  /// (the rider looks ahead); standing, right of the dot first.
  static List<int> preferred(double? headingDegrees) {
    const all = [0, 45, 90, 135, 180, 225, 270, 315];
    final h = headingDegrees;
    if (h == null) return const [90, 270, 135, 225, 45, 315, 180, 0];
    double off(int b, double to) {
      final d = (b - to) % 360;
      return d > 180 ? 360 - d : d;
    }

    double key(int b) =>
        math.min(off(b, h + 90), off(b, h - 90) + 0.5) +
        (off(b, h) < 90 ? 0.25 : 0);
    return [...all]..sort((a, b) => key(a).compareTo(key(b)));
  }

  /// The place to draw at: [current] while it's still clear (the arrow
  /// doesn't hop about), else the first clear one in [preferred] order, else
  /// the clearest. While riding ([headingDegrees]) the way ahead counts as a
  /// line too, route or not: it's the road the rider is about to be on.
  int choose(
    List<(double, double, double, double)> segments, {
    double? headingDegrees,
    int? current,
  }) {
    final h = headingDegrees;
    if (h != null) {
      final a = h * math.pi / 180;
      segments = [
        ...segments,
        (0.0, 0.0, math.sin(a) * reach, -math.cos(a) * reach),
      ];
    }
    if (current != null && clearance(current, segments) >= clearEnough) {
      return current;
    }
    final order = preferred(headingDegrees);
    var best = order.first;
    var bestClearance = double.negativeInfinity;
    for (final b in order) {
      final c = clearance(b, segments);
      if (c >= clearEnough) return b;
      if (c > bestClearance) {
        best = b;
        bestClearance = c;
      }
    }
    return best;
  }
}

double _pointToSegment(
  double px,
  double py,
  double ax,
  double ay,
  double bx,
  double by,
) {
  final dx = bx - ax, dy = by - ay;
  final len2 = dx * dx + dy * dy;
  var t = len2 == 0 ? 0.0 : ((px - ax) * dx + (py - ay) * dy) / len2;
  t = t.clamp(0.0, 1.0);
  final cx = ax + t * dx - px, cy = ay + t * dy - py;
  return math.sqrt(cx * cx + cy * cy);
}

double _cross(
  double ax,
  double ay,
  double bx,
  double by,
  double cx,
  double cy,
) => (bx - ax) * (cy - ay) - (by - ay) * (cx - ax);

double _segmentToSegment(
  double ax,
  double ay,
  double bx,
  double by,
  double cx,
  double cy,
  double dx,
  double dy,
) {
  final d1 = _cross(cx, cy, dx, dy, ax, ay);
  final d2 = _cross(cx, cy, dx, dy, bx, by);
  final d3 = _cross(ax, ay, bx, by, cx, cy);
  final d4 = _cross(ax, ay, bx, by, dx, dy);
  if (((d1 > 0 && d2 < 0) || (d1 < 0 && d2 > 0)) &&
      ((d3 > 0 && d4 < 0) || (d3 < 0 && d4 > 0))) {
    return 0; // they cross
  }
  return math.min(
    math.min(
      _pointToSegment(ax, ay, cx, cy, dx, dy),
      _pointToSegment(bx, by, cx, cy, dx, dy),
    ),
    math.min(
      _pointToSegment(cx, cy, ax, ay, bx, by),
      _pointToSegment(dx, dy, ax, ay, bx, by),
    ),
  );
}
