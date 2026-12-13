import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/utils/format.dart';
import '../../../core/weather/wind.dart';
import '../../settings/application/settings_providers.dart';
import '../application/weather_providers.dart';
import '../application/wind_providers.dart';
import '../domain/map_wind.dart';
import 'wind_arrow.dart';

/// The wind arrow beside the location dot, or null: switched off, or no wind
/// data yet. North up (the map never rotates), so it says where the wind
/// blows whether or not the rider moves; coloured while riding by how much of
/// it is into the face or from behind (like the WIND tile), white standing or
/// straight from the side. The same Open-Meteo request as the TEMP/WIND
/// tiles, which it keeps alive only while switched on.
final mapWindProvider = Provider.autoDispose<MapWind?>((ref) {
  if (!ref.watch(settingsProvider.select((s) => s.windArrow))) return null;
  final wind = ref.watch(
    currentWeatherProvider.select((w) {
      final c = w.current;
      return c?.windKmh == null || c?.windFromDegrees == null
          ? null
          : (c!.windKmh!, c.windFromDegrees!);
    }),
  );
  if (wind == null) return null;
  final (kmh, from) = wind;
  final units = ref.watch(settingsProvider.select((s) => s.units));
  final heading = ref.watch(travelHeadingProvider);
  return MapWind(
    towardDegrees: windArrowDegrees(from, 0),
    colorArgb: windColor(
      heading == null ? null : headwindPart(kmh, from, heading),
      neutral: Colors.white,
    ).toARGB32(),
    label: '${speedInUnits(kmh, units).round()} ${units.speedLabel}',
    headingDegrees: heading,
  );
});
