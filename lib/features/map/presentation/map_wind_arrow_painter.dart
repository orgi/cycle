import 'dart:math' as math;
import 'dart:ui' as ui;

/// The dark edge every wind arrow on a map gets, so it reads over light and
/// dark map styles alike.
const ui.Color kMapWindArrowEdge = ui.Color(0xB3000000);

/// A wind arrow on a map canvas: centred on [centre], pointing
/// [towardDegrees] (where the wind blows; north up, y down), [length] long,
/// in [color] over a dark edge. Used by the dot's arrow on the home map and
/// the arrows along a ride.
void paintMapWindArrow(
  ui.Canvas canvas,
  ui.Offset centre,
  double towardDegrees,
  ui.Color color, {
  double length = 24,
  double head = 9,
  double halfHead = 6.5,
  double shaft = 3,
  double edge = 3,
}) {
  final a = towardDegrees * math.pi / 180;
  final along = ui.Offset(math.sin(a), -math.cos(a));
  final tip = centre + along * (length / 2);
  final tail = centre - along * (length / 2);
  final base = tip - along * head;
  final side = ui.Offset(-along.dy, along.dx) * halfHead;
  final path = ui.Path()
    ..moveTo(tip.dx, tip.dy)
    ..lineTo((base + side).dx, (base + side).dy)
    ..lineTo((base - side).dx, (base - side).dy)
    ..close();
  final outline = ui.Paint()
    ..color = kMapWindArrowEdge
    ..style = ui.PaintingStyle.stroke
    ..strokeCap = ui.StrokeCap.round
    ..strokeJoin = ui.StrokeJoin.round
    ..isAntiAlias = true;
  canvas
    ..drawLine(tail, base, outline..strokeWidth = shaft + edge)
    ..drawPath(path, outline..strokeWidth = edge)
    ..drawLine(
      tail,
      base,
      ui.Paint()
        ..color = color
        ..strokeWidth = shaft
        ..strokeCap = ui.StrokeCap.round
        ..isAntiAlias = true,
    )
    ..drawPath(
      path,
      ui.Paint()
        ..color = color
        ..isAntiAlias = true,
    );
}
