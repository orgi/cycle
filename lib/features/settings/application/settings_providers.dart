import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/services/settings/app_settings.dart';
import '../../../core/services/settings/settings_store.dart';

/// Persists settings. Overridable in tests.
final settingsStoreProvider =
    Provider<SettingsStore>((ref) => SharedPrefsSettingsStore());

/// Live app settings. Loads once from the store, then updates flow through
/// [SettingsController.update]. Starts at defaults until the load completes.
final settingsProvider =
    NotifierProvider<SettingsController, AppSettings>(SettingsController.new);

class SettingsController extends Notifier<AppSettings> {
  @override
  AppSettings build() {
    // Load asynchronously; the UI rebuilds when the stored values arrive.
    ref.read(settingsStoreProvider).load().then((loaded) => state = loaded);
    return const AppSettings();
  }

  Future<void> update(AppSettings settings) async {
    state = settings;
    await ref.read(settingsStoreProvider).save(settings);
  }

  Future<void> setUnits(UnitSystem units) =>
      update(state.copyWith(units: units));

  Future<void> setHardwareButtons(bool enabled) =>
      update(state.copyWith(hardwareButtonsEnabled: enabled));

  Future<void> setProximityHoldEnabled(bool enabled) =>
      update(state.copyWith(proximityHoldEnabled: enabled));

  Future<void> setVibrateOnStartStop(bool enabled) =>
      update(state.copyWith(vibrateOnStartStop: enabled));

  Future<void> setSaveToAppleHealth(bool enabled) =>
      update(state.copyWith(saveToAppleHealth: enabled));

  Future<void> setKeepScreenOnMinutes(int minutes) =>
      update(state.copyWith(keepScreenOnMinutes: minutes));

  Future<void> setContinueRideWithinMinutes(int minutes) =>
      update(state.copyWith(continueRideWithinMinutes: minutes));

  Future<void> setPlacesEnabled(bool enabled) =>
      update(state.copyWith(placesEnabled: enabled));

  Future<void> setRadarOverlay(bool enabled) =>
      update(state.copyWith(radarOverlay: enabled));

  Future<void> setRadarSnow(bool enabled) =>
      update(state.copyWith(radarSnow: enabled));

  Future<void> setWindArrow(bool enabled) =>
      update(state.copyWith(windArrow: enabled));

  Future<void> setRideWeather(bool enabled) =>
      update(state.copyWith(rideWeather: enabled));

  /// Kept within [kMinRiderWeightKg]…[kMaxRiderWeightKg].
  Future<void> setRiderWeight(double kg) => update(state.copyWith(
      riderWeightKg: kg.clamp(kMinRiderWeightKg, kMaxRiderWeightKg).toDouble()));

  Future<void> setRetentionDays(int days) =>
      update(state.copyWith(retentionDays: days.clamp(1, 365)));

  /// [fileName] of the map to display, or null to auto-pick by location.
  Future<void> setSelectedMap(String? fileName) =>
      update(state.copyWith(selectedMapFileName: fileName));

  Future<void> setColorScheme(AppColorScheme scheme) =>
      update(state.copyWith(colorScheme: scheme));

  /// The map style of ride maps; null = the same as the app's.
  Future<void> setRideMapStyle(AppColorScheme? style) =>
      update(state.copyWith(rideMapStyle: style));

  /// Persists the current map zoom (restored on next launch). No-op if unchanged.
  Future<void> setMapZoom(int zoom) async {
    if (zoom == state.mapZoom) return;
    await update(state.copyWith(mapZoom: zoom));
  }
}
