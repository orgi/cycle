import '../../models/bike_settings.dart';

/// The rider's weight until they set theirs (kg).
const double kDefaultRiderWeightKg = 75;

/// The weights the setting takes (kg).
const double kMinRiderWeightKg = 20, kMaxRiderWeightKg = 250;

/// Distance/speed unit system the UI displays in.
enum UnitSystem {
  metric('km', 'km/h', 'm', '°C'),
  imperial('mi', 'mph', 'ft', '°F');

  const UnitSystem(this.distanceLabel, this.speedLabel, this.elevationLabel,
      this.temperatureLabel);
  final String distanceLabel;
  final String speedLabel;

  /// Heights and climb.
  final String elevationLabel;

  /// Air temperature.
  final String temperatureLabel;
}

/// App + map colour scheme. Each restyles the UI, the offline map render theme,
/// and the track/route/location accent colours.
enum AppColorScheme {
  /// True-black OLED dark scheme (default).
  dark('Dark', 'assets/render_themes/dark.xml'),

  /// Light, non-dark scheme.
  light('Light', 'assets/render_themes/light.xml'),

  /// Black & white: dark background with a grayscale map.
  bw('Black & white', 'assets/render_themes/bw.xml'),

  /// Detailed light map: the mapsforge default theme (POI symbols, area
  /// patterns, more labels). Richer but busier and heavier than the minimal
  /// themes. LGPL-3.0, from mapsforge_flutter (see the file's header).
  detailed('Detailed', 'assets/render_themes/detailed.xml'),

  /// Detailed dark map: mapsforge_flutter's dark theme.
  detailedDark('Detailed — Dark', 'assets/render_themes/detailed_dark.xml');

  const AppColorScheme(this.label, this.renderThemeAsset);
  final String label;
  final String renderThemeAsset;
}

/// Decodes a stored [AppColorScheme] name. The detailed OpenAndroMaps
/// "Elements" themes (`elements`, `elementsDark`) were replaced by the mapsforge
/// detailed themes, so a rider who had picked one keeps a detailed map of the
/// same brightness. Anything unknown falls back to [AppColorScheme.dark].
AppColorScheme _colorSchemeFromName(Object? name) => switch (name) {
      'elements' => AppColorScheme.detailed,
      'elementsDark' => AppColorScheme.detailedDark,
      _ => AppColorScheme.values.firstWhere(
          (s) => s.name == name,
          orElse: () => AppColorScheme.dark,
        ),
    };

/// Sentinel so [AppSettings.copyWith] can set a nullable field back to null.
const Object _unset = Object();

/// User preferences. Immutable; persisted by a [SettingsStore].
class AppSettings {
  const AppSettings({
    this.units = UnitSystem.metric,
    this.hardwareButtonsEnabled = true,
    this.selectedMapFileName,
    this.colorScheme = AppColorScheme.dark,
    this.rideMapStyle,
    this.mapZoom = 16,
    this.proximityHoldEnabled = false,
    this.vibrateOnStartStop = true,
    this.retentionDays = 30,
    this.saveToAppleHealth = false,
    this.keepScreenOnMinutes = 0,
    this.continueRideWithinMinutes = 30,
    this.placesEnabled = true,
    this.radarOverlay = false,
    this.radarSnow = true,
    this.windArrow = false,
    this.rideWeather = false,
    this.riderWeightKg = kDefaultRiderWeightKg,
    this.legacyBikeSettings,
  });

  /// The choices offered for [keepScreenOnMinutes] (0 = off).
  static const List<int> keepScreenOnChoices = [0, 5, 15, 30, 60];

  /// The choices offered for [continueRideWithinMinutes] (0 = off).
  static const List<int> continueRideChoices = [0, 10, 30, 60, 120];

  /// Distance/speed units shown in the UI.
  final UnitSystem units;

  /// When true, the phone's volume keys start/stop recording (Android only).
  final bool hardwareButtonsEnabled;


  /// Which installed map to display (its `<id>.map` filename), or null to pick
  /// the map covering the current location automatically.
  final String? selectedMapFileName;

  /// App + map colour scheme.
  final AppColorScheme colorScheme;

  /// The map style of a ride's map (ride details), when it should differ
  /// from the home screen's — e.g. a detailed map to look a ride over, the
  /// minimal dark one to ride with. Null = the same as [colorScheme]. Only
  /// its render theme is used.
  final AppColorScheme? rideMapStyle;

  /// The scheme whose map style a ride's map uses.
  AppColorScheme get rideMapScheme => rideMapStyle ?? colorScheme;

  /// Last map zoom level, restored on the next launch.
  final int mapZoom;

  /// When true, holding a hand over the top of the screen for ~2 s starts or
  /// stops a ride (proximity sensor; iOS). Off by default.
  final bool proximityHoldEnabled;

  /// When true, the phone vibrates to confirm a ride start (1 pulse), stop
  /// (2) or bike-profile switch (3) — whatever triggered it. On by default:
  /// the hands-free triggers are used without looking at the screen.
  final bool vibrateOnStartStop;

  /// How long deleted rides stay restorable in "Recently deleted", and how
  /// long automatic safety backups are kept, in days.
  final int retentionDays;

  /// iOS: save each finished ride to Apple Health as a cycling workout (route,
  /// distance, heart rate). Strava and others can import it from there. Off by
  /// default: turning it on asks iOS for write access.
  final bool saveToAppleHealth;

  /// Keep the screen on while Radl is open without a ride, so it can wait on
  /// the handlebar for a ride to start (by leaving a start place, or by
  /// auto-start), until the phone hasn't moved for this many minutes. 0 = off
  /// (the default): the screen is only kept on while a ride records.
  final int keepScreenOnMinutes;

  /// Starting a ride by hand within this many minutes of stopping one, where
  /// it stopped, continues that ride (see `shouldContinueRide`). 0 = off.
  final int continueRideWithinMinutes;

  /// Whether rides start and stop at the saved places (`RidePlace`). On by
  /// default; without places it does nothing.
  final bool placesEnabled;

  /// Whether the home map shows the rain radar (DWD's composite, OPERA's
  /// beyond it).
  /// Off by default: it downloads a radar picture every 5 minutes while the
  /// app is open.
  final bool radarOverlay;

  /// Whether the rain radar shows where it snows (stars, and snow's own
  /// colour scale), from Open-Meteo's weather for the ~5 km grid cells where
  /// the radar sees precipitation. On by default; only matters with
  /// [radarOverlay] on.
  final bool radarSnow;

  /// Whether the home map shows a small arrow beside the location dot where
  /// the wind blows (north up) with its speed, from Open-Meteo's weather for
  /// the rider's area — the same request as the TEMP/WIND tiles. Off by
  /// default.
  final bool windArrow;

  /// Whether every finished ride gets its weather — temperature, wind, rain —
  /// from Open-Meteo, past rides too (`RideWeatherController`). Sends the
  /// ride's places (~2 km grid) and times, so off by default.
  final bool rideWeather;

  /// The rider's weight with clothes and what they carry (kg), for the power
  /// estimate (with the bike's own weight, `BikeSettings.weightKg`).
  final double riderWeightKg;

  /// [continueRideWithinMinutes] as a duration, or null when off.
  Duration? get continueRideWindow => continueRideWithinMinutes > 0
      ? Duration(minutes: continueRideWithinMinutes)
      : null;

  /// The wheel size / auto-pause / auto-start this phone used app-wide before
  /// they became per-bike settings (0.7.x and older), or null on an install
  /// that never had them. Read-only: a bike whose own [BikeSettings] were
  /// never set uses these (`bikeSettingsFor`), so upgrading changes nothing
  /// until the rider edits a bike. Kept under the old keys, so an older build
  /// installed over this one still finds them.
  final BikeSettings? legacyBikeSettings;

  AppSettings copyWith({
    UnitSystem? units,
    bool? hardwareButtonsEnabled,
    Object? selectedMapFileName = _unset,
    AppColorScheme? colorScheme,
    Object? rideMapStyle = _unset,
    int? mapZoom,
    bool? proximityHoldEnabled,
    bool? vibrateOnStartStop,
    int? retentionDays,
    bool? saveToAppleHealth,
    int? keepScreenOnMinutes,
    int? continueRideWithinMinutes,
    bool? placesEnabled,
    bool? radarOverlay,
    bool? radarSnow,
    bool? windArrow,
    bool? rideWeather,
    double? riderWeightKg,
  }) =>
      AppSettings(
        units: units ?? this.units,
        hardwareButtonsEnabled:
            hardwareButtonsEnabled ?? this.hardwareButtonsEnabled,
        selectedMapFileName: identical(selectedMapFileName, _unset)
            ? this.selectedMapFileName
            : selectedMapFileName as String?,
        colorScheme: colorScheme ?? this.colorScheme,
        rideMapStyle: identical(rideMapStyle, _unset)
            ? this.rideMapStyle
            : rideMapStyle as AppColorScheme?,
        mapZoom: mapZoom ?? this.mapZoom,
        proximityHoldEnabled: proximityHoldEnabled ?? this.proximityHoldEnabled,
        vibrateOnStartStop: vibrateOnStartStop ?? this.vibrateOnStartStop,
        retentionDays: retentionDays ?? this.retentionDays,
        saveToAppleHealth: saveToAppleHealth ?? this.saveToAppleHealth,
        keepScreenOnMinutes: keepScreenOnMinutes ?? this.keepScreenOnMinutes,
        continueRideWithinMinutes:
            continueRideWithinMinutes ?? this.continueRideWithinMinutes,
        placesEnabled: placesEnabled ?? this.placesEnabled,
        radarOverlay: radarOverlay ?? this.radarOverlay,
        radarSnow: radarSnow ?? this.radarSnow,
        windArrow: windArrow ?? this.windArrow,
        rideWeather: rideWeather ?? this.rideWeather,
        riderWeightKg: riderWeightKg ?? this.riderWeightKg,
        legacyBikeSettings: legacyBikeSettings,
      );

  Map<String, dynamic> toJson() => {
        'units': units.name,
        'hardware_buttons': hardwareButtonsEnabled,
        if (selectedMapFileName != null) 'selected_map': selectedMapFileName,
        'color_scheme': colorScheme.name,
        if (rideMapStyle != null) 'ride_map_style': rideMapStyle!.name,
        'map_zoom': mapZoom,
        'proximity_hold': proximityHoldEnabled,
        'vibrate_start_stop': vibrateOnStartStop,
        'retention_days': retentionDays,
        'apple_health': saveToAppleHealth,
        'keep_screen_on_min': keepScreenOnMinutes,
        'continue_ride_min': continueRideWithinMinutes,
        'places': placesEnabled,
        'radar_overlay': radarOverlay,
        'radar_snow': radarSnow,
        'wind_arrow': windArrow,
        'ride_weather': rideWeather,
        'rider_weight_kg': riderWeightKg,
        ...?legacyBikeSettings?.toJson(),
      };

  factory AppSettings.fromJson(Map<String, dynamic> json) => AppSettings(
        units: UnitSystem.values.firstWhere(
          (u) => u.name == json['units'],
          orElse: () => UnitSystem.metric,
        ),
        hardwareButtonsEnabled: json['hardware_buttons'] as bool? ?? true,
        selectedMapFileName: json['selected_map'] as String?,
        colorScheme: _colorSchemeFromName(json['color_scheme']),
        rideMapStyle: json['ride_map_style'] == null
            ? null
            : _colorSchemeFromName(json['ride_map_style']),
        mapZoom: (json['map_zoom'] as num?)?.toInt() ?? 16,
        proximityHoldEnabled: json['proximity_hold'] as bool? ?? false,
        vibrateOnStartStop: json['vibrate_start_stop'] as bool? ?? true,
        retentionDays: (json['retention_days'] as num?)?.toInt() ?? 30,
        saveToAppleHealth: json['apple_health'] as bool? ?? false,
        keepScreenOnMinutes: _minutes(json['keep_screen_on_min']) ?? 0,
        continueRideWithinMinutes: _minutes(json['continue_ride_min']) ?? 30,
        placesEnabled: json['places'] as bool? ?? true,
        radarOverlay: json['radar_overlay'] as bool? ?? false,
        radarSnow: json['radar_snow'] as bool? ?? true,
        windArrow: json['wind_arrow'] as bool? ?? false,
        rideWeather: json['ride_weather'] as bool? ?? false,
        riderWeightKg: _weight(json['rider_weight_kg']) ?? kDefaultRiderWeightKg,
        legacyBikeSettings: _legacyBikeKeys.any(json.containsKey)
            ? BikeSettings.fromJson(json)
            : null,
      );

  static int? _minutes(Object? v) => v is num && v >= 0 ? v.toInt() : null;
  static double? _weight(Object? v) =>
      v is num && v >= kMinRiderWeightKg && v <= kMaxRiderWeightKg
          ? v.toDouble()
          : null;

  /// The keys the per-bike settings were stored under while app-wide.
  static const _legacyBikeKeys = [
    'wheel_circumference_m',
    'auto_pause',
    'auto_pause_kmh',
    'auto_start',
  ];

  @override
  bool operator ==(Object other) =>
      other is AppSettings &&
      other.units == units &&
      other.hardwareButtonsEnabled == hardwareButtonsEnabled &&
      other.selectedMapFileName == selectedMapFileName &&
      other.colorScheme == colorScheme &&
      other.rideMapStyle == rideMapStyle &&
      other.mapZoom == mapZoom &&
      other.proximityHoldEnabled == proximityHoldEnabled &&
      other.vibrateOnStartStop == vibrateOnStartStop &&
      other.retentionDays == retentionDays &&
      other.saveToAppleHealth == saveToAppleHealth &&
      other.keepScreenOnMinutes == keepScreenOnMinutes &&
      other.continueRideWithinMinutes == continueRideWithinMinutes &&
      other.placesEnabled == placesEnabled &&
      other.radarOverlay == radarOverlay &&
      other.radarSnow == radarSnow &&
      other.windArrow == windArrow &&
      other.rideWeather == rideWeather &&
      other.riderWeightKg == riderWeightKg &&
      other.legacyBikeSettings == legacyBikeSettings;

  @override
  int get hashCode => Object.hash(
      units,
      hardwareButtonsEnabled,
      selectedMapFileName,
      colorScheme,
      rideMapStyle,
      mapZoom,
      proximityHoldEnabled,
      vibrateOnStartStop,
      retentionDays,
      saveToAppleHealth,
      keepScreenOnMinutes,
      continueRideWithinMinutes,
      placesEnabled,
      radarOverlay,
      radarSnow,
      windArrow,
      rideWeather,
      riderWeightKg,
      legacyBikeSettings);
}
