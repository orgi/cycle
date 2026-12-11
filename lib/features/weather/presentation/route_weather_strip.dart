import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/services/settings/app_settings.dart';
import '../../../core/utils/format.dart';
import '../../../core/weather/hourly_forecast.dart';
import '../../settings/application/settings_providers.dart';
import '../application/route_weather_providers.dart';
import '../domain/route_weather.dart';

/// Rain's colour in the strip and the sheet.
const Color kRouteRainColor = Color(0xFF4FC3F7);

/// Snow's.
const Color kRouteSnowColor = Color(0xFFE6F4FF);

/// Wind against the rider (≥ [kNotableWindKmh] of it).
const Color kHeadwindColor = Color(0xFFFF8A65);

/// Wind from behind.
const Color kTailwindColor = Color(0xFF81C784);

/// Less head- or tailwind than this is drawn neutral.
const double kNotableWindKmh = 8;

/// The tile's one line: where the rain starts or stops ("Rain in 12 km ·
/// ~14:35", "Snow now · dry in 15 km", "Dry to the end"); null without a
/// forecast.
String? routeWeatherCaption(RouteWeatherView view, UnitSystem units) {
  final s = view.summary;
  if (!s.known) return null;
  String km(double m) =>
      '${distanceInUnits(m / 1000, units).round()} ${units.distanceLabel}';
  String kind(StopWeather w) => w.weather!.snowy ? 'Snow' : 'Rain';
  if (s.wetNow) {
    final here = view.ahead.first;
    final dry = s.dryAgain;
    return dry == null
        ? '${kind(here)} to the end'
        : '${kind(here)} now · dry in ${km(dry.aheadMeters)}';
  }
  final wet = s.firstWet;
  if (wet == null) return 'Dry to the end';
  return '${kind(wet)} in ${km(wet.aheadMeters)} · ~${formatClock(wet.eta)}';
}

/// The WEATHER tile: the forecast along the rest of the followed route —
/// rain or snow as bars (faint: only likely), the temperature as a line,
/// the wind as arrows (red against the rider, green from behind) — and the
/// credit Open-Meteo's licence asks for next to its data.
class RouteWeatherStrip extends ConsumerWidget {
  const RouteWeatherStrip({
    super.key,
    required this.label,
    this.following = true,
  });

  final String label;

  /// A route is followed (otherwise only a hint, while editing the layout).
  final bool following;

  static const height = 76.0;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final view = following ? ref.watch(routeWeatherProvider) : null;
    final units = ref.watch(settingsProvider.select((s) => s.units));
    final theme = Theme.of(context);
    final small = theme.textTheme.bodySmall?.copyWith(color: Colors.white54);
    final caption = view == null ? null : routeWeatherCaption(view, units);
    final String? message;
    if (view == null) {
      message = 'Shown while following a route';
    } else if (!view.summary.known) {
      message = switch (view.status) {
        RouteForecastStatus.offline => 'No forecast (no connection)',
        _ => 'Getting the forecast …',
      };
    } else {
      message = null;
    }
    final s = view?.summary;
    String temp(double c) =>
        '${formatTemperature(c, units)}${units.temperatureLabel}';
    return Container(
      key: const Key('routeWeatherTile'),
      height: height,
      padding: const EdgeInsets.fromLTRB(10, 5, 10, 6),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Text(
                label,
                style: theme.textTheme.labelMedium?.copyWith(
                  color: Colors.white60,
                  letterSpacing: 1.1,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  caption ?? '',
                  key: const Key('routeWeatherCaption'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: s != null && (s.wetNow || s.firstWet != null)
                        ? kRouteRainColor
                        : Colors.white,
                  ),
                ),
              ),
              if (view != null)
                const Text(
                  'Open-Meteo',
                  style: TextStyle(fontSize: 9, color: Colors.white38),
                ),
            ],
          ),
          const SizedBox(height: 3),
          Expanded(
            child: message != null
                ? Center(child: Text(message, style: small))
                : Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(
                        child: CustomPaint(
                          key: const Key('routeWeatherChart'),
                          painter: RouteWeatherPainter(view!.ahead),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Column(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Text(temp(s!.maxC!), style: small),
                          // The same once rounded: said once.
                          if (temp(s.minC!) != temp(s.maxC!))
                            Text(temp(s.minC!), style: small),
                        ],
                      ),
                    ],
                  ),
          ),
        ],
      ),
    );
  }
}

/// Draws [ahead] over its distance: bars, the temperature line, wind arrows.
class RouteWeatherPainter extends CustomPainter {
  RouteWeatherPainter(this.ahead);

  final List<StopWeather> ahead;

  /// Height kept for the wind arrows at the bottom.
  static const _windRow = 13.0;

  /// A day's spread still gets this much room, so a degree isn't a cliff.
  static const _minRangeC = 6.0;

  /// No more arrows than this (they'd touch).
  static const _maxArrows = 12;

  @override
  void paint(Canvas canvas, Size size) {
    final known = [
      for (final s in ahead)
        if (s.weather != null) s,
    ];
    if (known.isEmpty || size.width <= 0 || size.height <= _windRow) return;
    final span = math.max(1.0, ahead.last.aheadMeters);
    final single = ahead.length < 2;
    double x(StopWeather s) =>
        single ? size.width / 2 : s.aheadMeters / span * size.width;
    final top = size.height - _windRow;

    // Rain and snow: a bar per stop, as tall as the hour's amount (5 mm and
    // more fill it); likely but not in the model's amount: faint.
    final barWidth = math.max(3.0, size.width / ahead.length * 0.55);
    // Whole bars at the ends too.
    double bx(StopWeather s) => x(
      s,
    ).clamp(barWidth / 2, math.max(barWidth / 2, size.width - barWidth / 2));
    for (final s in known) {
      final w = s.weather!;
      final color = w.snowy ? kRouteSnowColor : kRouteRainColor;
      final p = (w.probabilityPercent ?? 0) / 100;
      if (p >= 0.3) {
        canvas.drawRect(
          Rect.fromCenter(
            center: Offset(bx(s), top / 2),
            width: barWidth,
            height: top,
          ),
          Paint()..color = color.withValues(alpha: 0.05 + 0.12 * p),
        );
      }
      if (w.precipitationMm >= 0.1) {
        final h = math.max(
          3.0,
          math.sqrt(math.min(w.precipitationMm, 5) / 5) * top,
        );
        canvas.drawRect(
          Rect.fromLTWH(bx(s) - barWidth / 2, top - h, barWidth, h),
          Paint()..color = color.withValues(alpha: 0.85),
        );
      }
    }

    // Temperature.
    var lo = known.map((s) => s.weather!.temperatureC).reduce(math.min);
    var hi = known.map((s) => s.weather!.temperatureC).reduce(math.max);
    if (hi - lo < _minRangeC) {
      final mid = (hi + lo) / 2;
      lo = mid - _minRangeC / 2;
      hi = mid + _minRangeC / 2;
    }
    double y(double c) => 3 + (hi - c) / (hi - lo) * (top - 6);
    final line = Paint()
      ..color = Colors.white
      ..strokeWidth = 1.5
      ..style = PaintingStyle.stroke;
    final path = Path();
    for (final (i, s) in known.indexed) {
      final o = Offset(x(s), y(s.weather!.temperatureC));
      i == 0 ? path.moveTo(o.dx, o.dy) : path.lineTo(o.dx, o.dy);
    }
    canvas.drawPath(path, line);
    if (known.length == 1) {
      canvas.drawCircle(
        Offset(x(known.first), y(known.first.weather!.temperatureC)),
        2.5,
        Paint()..color = Colors.white,
      );
    }

    // Wind: where it blows, seen with the route running to the right.
    final every = (known.length / _maxArrows).ceil();
    for (var i = 0; i < known.length; i += every) {
      final s = known[i];
      final cx = x(s).clamp(6.0, size.width - 6);
      paintWindArrow(
        canvas,
        Offset(cx, size.height - _windRow / 2),
        s.weather!,
        s.stop.bearingDegrees,
        rightIsAhead: true,
      );
    }
  }

  @override
  bool shouldRepaint(RouteWeatherPainter old) => old.ahead != ahead;
}

/// An arrow where the wind blows, relative to the rider: with
/// [rightIsAhead] the route runs to the right (the strip), otherwise up (the
/// sheet: as on the handlebar). Long for strong wind; red against the rider,
/// green from behind.
void paintWindArrow(
  Canvas canvas,
  Offset center,
  WeatherAt w,
  double bearingDegrees, {
  required bool rightIsAhead,
}) {
  final rel = (w.windFromDegrees - bearingDegrees) * math.pi / 180;
  // Where it blows to, in (ahead, right of the rider).
  final ahead = -math.cos(rel), right = -math.sin(rel);
  final dir = rightIsAhead ? Offset(ahead, right) : Offset(right, -ahead);
  final head = w.headwindKmh(bearingDegrees);
  final color = head >= kNotableWindKmh
      ? kHeadwindColor
      : head <= -kNotableWindKmh
      ? kTailwindColor
      : Colors.white60;
  final half = 3 + math.min(w.windKmh, 40) / 40 * 3.5;
  final tip = center + dir * half;
  final tail = center - dir * half;
  final paint = Paint()
    ..color = color
    ..strokeWidth = 1.6
    ..strokeCap = StrokeCap.round
    ..style = PaintingStyle.stroke;
  canvas.drawLine(tail, tip, paint);
  final side = Offset(-dir.dy, dir.dx);
  canvas.drawPath(
    Path()
      ..moveTo(tip.dx, tip.dy)
      ..lineTo(
        (tip - dir * 3.5 + side * 2.6).dx,
        (tip - dir * 3.5 + side * 2.6).dy,
      )
      ..lineTo(
        (tip - dir * 3.5 - side * 2.6).dx,
        (tip - dir * 3.5 - side * 2.6).dy,
      )
      ..close(),
    Paint()..color = color,
  );
}
