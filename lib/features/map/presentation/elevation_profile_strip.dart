import 'package:material_ui/material_ui.dart';

import '../../../core/metrics/elevation.dart';
import '../../tracks/presentation/widgets/track_segments.dart';

/// One value in a profile strip's header: a small [label] (none: it goes on
/// from the stat before), the [value] and its [unit] (ELEV 612 m).
class ProfileStat {
  const ProfileStat(this.label, this.value, this.unit, {this.key});

  final String label;
  final String value;
  final String unit;

  /// On the value's text, for tests.
  final Key? key;
}

/// A slim elevation profile drawn over the map like the stat tiles: [label]
/// and [caption] (or the bigger [stats]) on top, the height over distance
/// below with the highest and lowest point at its right. [markerMeters] marks
/// where the rider is (the end of the ride, or the distance along a route); a
/// route's ridden part is drawn brighter up to it. [speedBands] colour the
/// line and the area under it by speed, as the ride's details do. [message]
/// replaces the chart (no data yet).
class ElevationProfileStrip extends StatelessWidget {
  const ElevationProfileStrip({
    super.key,
    required this.label,
    required this.profile,
    this.caption,
    this.stats = const [],
    this.speedBands = const [],
    this.markerMeters,
    this.totalMeters,
    this.message,
    this.lowLabel,
    this.highLabel,
  });

  final String label;
  final ElevationProfile profile;
  final String? caption;

  /// Values big enough to read riding (the ride's height, climb, gradient),
  /// in place of [caption]; scaled down together when the row is too narrow.
  final List<ProfileStat> stats;

  /// The speed colours along the distance (`profileSpeedBands`); empty = the
  /// theme's colour.
  final List<SpeedBand> speedBands;
  final double? markerMeters;

  /// The distance the chart spans (a route's full length); defaults to the
  /// profile's last point.
  final double? totalMeters;
  final String? message;

  /// The lowest/highest height, formatted in the rider's units.
  final String? lowLabel;
  final String? highLabel;

  /// The strip's height: with [stats] the header's values are bigger.
  static const height = 76.0;
  static const heightWithStats = 88.0;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final small = theme.textTheme.bodySmall?.copyWith(color: Colors.white54);
    final labelStyle = theme.textTheme.labelMedium?.copyWith(
      color: Colors.white60,
      letterSpacing: 1.1,
    );
    final showChart = message == null && !profile.isEmpty;
    return Container(
      height: stats.isEmpty ? height : heightWithStats,
      padding: const EdgeInsets.fromLTRB(10, 5, 10, 6),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (stats.isEmpty)
            Row(
              children: [
                Text(label, style: labelStyle),
                if (caption != null) ...[
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      caption!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: Colors.white,
                      ),
                    ),
                  ),
                ],
              ],
            )
          else
            _StatsHeader(label: label, stats: stats, labelStyle: labelStyle),
          const SizedBox(height: 3),
          Expanded(
            child: !showChart
                ? Center(child: Text(message ?? '', style: small))
                : Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(
                        child: CustomPaint(
                          key: const Key('elevationProfileChart'),
                          painter: ProfilePainter(
                            profile: profile,
                            markerMeters: markerMeters,
                            totalMeters: totalMeters,
                            color: theme.colorScheme.primary,
                            speedBands: speedBands,
                          ),
                        ),
                      ),
                      if (highLabel != null || lowLabel != null) ...[
                        const SizedBox(width: 6),
                        Column(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            Text(highLabel ?? '', style: small),
                            Text(lowLabel ?? '', style: small),
                          ],
                        ),
                      ],
                    ],
                  ),
          ),
        ],
      ),
    );
  }
}

/// The label, then each stat's small label, value and unit, on one line;
/// scaled down as a whole when the strip is too narrow (never cut: a cut
/// number would be wrong).
class _StatsHeader extends StatelessWidget {
  const _StatsHeader({
    required this.label,
    required this.stats,
    required this.labelStyle,
  });

  final String label;
  final List<ProfileStat> stats;
  final TextStyle? labelStyle;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final valueStyle = theme.textTheme.titleLarge?.copyWith(
      color: Colors.white,
      fontWeight: FontWeight.w600,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    final unitStyle = theme.textTheme.bodySmall?.copyWith(
      color: Colors.white38,
    );
    return FittedBox(
      fit: BoxFit.scaleDown,
      alignment: Alignment.centerLeft,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.baseline,
        textBaseline: TextBaseline.alphabetic,
        children: [
          Text(label, style: labelStyle),
          for (final s in stats) ...[
            // A stat without a label goes on from the one before (TO GO's
            // distance after its climb).
            if (s.label.isEmpty)
              const SizedBox(width: 8)
            else ...[
              const SizedBox(width: 14),
              Text(s.label, style: labelStyle),
              const SizedBox(width: 5),
            ],
            Text(s.value, key: s.key, style: valueStyle),
            if (s.unit.isNotEmpty) ...[
              const SizedBox(width: 2),
              Text(s.unit, style: unitStyle),
            ],
          ],
        ],
      ),
    );
  }
}

/// Draws an elevation profile: the line and the area under it, in the
/// [speedBands]' colours or [color]; with a [markerMeters] dot. Public for
/// tests.
class ProfilePainter extends CustomPainter {
  ProfilePainter({
    required this.profile,
    required this.color,
    this.markerMeters,
    this.totalMeters,
    this.speedBands = const [],
  });

  final ElevationProfile profile;
  final Color color;
  final double? markerMeters;
  final double? totalMeters;
  final List<SpeedBand> speedBands;

  /// A flat ride still gets this much height range, so a metre of jitter
  /// doesn't look like a mountain.
  static const _minRangeMeters = 20.0;

  @override
  void paint(Canvas canvas, Size size) {
    final pts = profile.points;
    if (pts.length < 2 || size.width <= 0 || size.height <= 0) return;
    final start = pts.first.distanceMeters;
    final span = ((totalMeters ?? pts.last.distanceMeters) - start).clamp(
      1.0,
      double.infinity,
    );
    var lo = profile.minElevation, hi = profile.maxElevation;
    if (hi - lo < _minRangeMeters) {
      final mid = (hi + lo) / 2;
      lo = mid - _minRangeMeters / 2;
      hi = mid + _minRangeMeters / 2;
    }
    double x(double d) => (d - start) / span * size.width;
    double y(double e) => size.height - (e - lo) / (hi - lo) * size.height;

    final line = Path()
      ..moveTo(x(pts.first.distanceMeters), y(pts.first.elevationMeters));
    for (final p in pts.skip(1)) {
      line.lineTo(x(p.distanceMeters), y(p.elevationMeters));
    }
    final area = Path.from(line)
      ..lineTo(x(pts.last.distanceMeters), size.height)
      ..lineTo(x(pts.first.distanceMeters), size.height)
      ..close();
    Paint stroke(Color c, double width) => Paint()
      ..color = c
      ..style = PaintingStyle.stroke
      ..strokeWidth = width;

    final marker = markerMeters;
    final markerX = marker == null ? null : x(marker).clamp(0.0, size.width);

    if (speedBands.isNotEmpty) {
      // Each band in its colour, with hard edges (as in the ride's details);
      // a hair of overlap so no seam shows between two.
      for (final (i, b) in speedBands.indexed) {
        final c = Color(b.argb);
        final right = x(b.toMeters) + (i == speedBands.length - 1 ? 2 : 0.5);
        canvas.save();
        canvas.clipRect(
          Rect.fromLTRB(x(b.fromMeters) - 1, -2, right, size.height + 2),
        );
        canvas.drawPath(area, Paint()..color = c.withValues(alpha: 0.3));
        canvas.drawPath(line, stroke(c, 2));
        canvas.restore();
      }
      if (markerX == null) return;
      // White with a black ring, like the dot on the ride's map: it shows on
      // every speed colour.
      final at = Offset(markerX, y(_elevationAt(marker!)));
      canvas.drawCircle(at, 4.5, Paint()..color = Colors.black);
      canvas.drawCircle(at, 3.2, Paint()..color = Colors.white);
      return;
    }

    // Ahead of the marker (the rest of a route): dimmer.
    canvas.drawPath(area, Paint()..color = color.withValues(alpha: 0.12));
    canvas.drawPath(
      line,
      stroke(color.withValues(alpha: markerX == null ? 1 : 0.45), 1.5),
    );
    if (markerX == null) return;
    // Behind the marker (ridden): bright.
    canvas.save();
    canvas.clipRect(Rect.fromLTWH(0, 0, markerX, size.height));
    canvas.drawPath(area, Paint()..color = color.withValues(alpha: 0.3));
    canvas.drawPath(line, stroke(color, 2));
    canvas.restore();
    final markerY = y(_elevationAt(marker!));
    canvas.drawCircle(
      Offset(markerX, markerY),
      4,
      Paint()..color = Colors.white,
    );
    canvas.drawCircle(Offset(markerX, markerY), 2.5, Paint()..color = color);
  }

  double _elevationAt(double d) {
    final pts = profile.points;
    if (d <= pts.first.distanceMeters) return pts.first.elevationMeters;
    for (var i = 1; i < pts.length; i++) {
      final b = pts[i];
      if (d <= b.distanceMeters) {
        final a = pts[i - 1];
        final span = b.distanceMeters - a.distanceMeters;
        final t = span <= 0 ? 0.0 : (d - a.distanceMeters) / span;
        return a.elevationMeters + (b.elevationMeters - a.elevationMeters) * t;
      }
    }
    return pts.last.elevationMeters;
  }

  @override
  bool shouldRepaint(ProfilePainter old) =>
      old.profile != profile ||
      old.markerMeters != markerMeters ||
      old.totalMeters != totalMeters ||
      old.color != color ||
      !identical(old.speedBands, speedBands);
}
