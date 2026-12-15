import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/app_version.dart';
import '../../../core/project_links.dart';
import '../../../core/services/apple_health_service.dart';
import '../../../core/services/hardware_button_service.dart';
import '../../../core/services/settings/app_settings.dart';
import '../../chains/presentation/chains_screen.dart';
import '../../dashboard/application/ride_providers.dart';
import '../../health/application/apple_health_providers.dart';
import '../../map/presentation/osm_attribution.dart';
import '../../places/application/ride_places_providers.dart';
import '../../radar/presentation/radar_credit.dart';
import '../../weather/presentation/weather_info_sheet.dart';
import '../../tracks/application/track_providers.dart';
import '../../tracks/application/track_repair.dart';
import '../../weather/application/ride_weather_providers.dart';
import '../../power/presentation/power_dialogs.dart';
import '../application/bike_profile_providers.dart';
import '../application/settings_providers.dart';
import 'bike_settings_screen.dart';
import 'widgets/settings_header.dart';

/// App preferences: appearance, units, controls, data. What belongs to a bike
/// (wheel size, auto-pause, auto-start, sensors) is on its bike profile.
class SettingsScreen extends ConsumerWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(settingsProvider);
    final controller = ref.read(settingsProvider.notifier);

    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: ListView(
        children: [
          const SettingsHeader('Appearance'),
          RadioGroup<AppColorScheme>(
            groupValue: settings.colorScheme,
            onChanged: (s) {
              if (s != null) controller.setColorScheme(s);
            },
            child: Column(
              children: [
                for (final scheme in AppColorScheme.values)
                  RadioListTile<AppColorScheme>(
                    key: Key('scheme_${scheme.name}'),
                    value: scheme,
                    title: Text(scheme.label),
                  ),
              ],
            ),
          ),
          ListTile(
            key: const Key('rideMapStyleTile'),
            leading: const Icon(Icons.layers_outlined),
            title: const Text('Map style for ride details'),
            subtitle: Text(settings.rideMapStyle == null
                ? 'As above (${settings.colorScheme.label})'
                : settings.rideMapStyle!.label),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => _pickRideMapStyle(context, ref),
          ),
          SwitchListTile(
            key: const Key('radarOverlaySwitch'),
            secondary: const Icon(Icons.umbrella_outlined),
            title: const Text('Rain radar on the map'),
            subtitle: const Text(
              'Rain reaching the ground, from DWD\'s radars (and the European '
              'ones beyond them), new every 5 min while Radl is open. '
              'Downloads only the area around you, up to ~3 MB an hour in '
              'widespread rain.',
            ),
            value: settings.radarOverlay,
            onChanged: controller.setRadarOverlay,
          ),
          SwitchListTile(
            key: const Key('radarSnowSwitch'),
            secondary: const Icon(Icons.ac_unit),
            title: const Text('Snow on the rain radar'),
            subtitle: const Text(
              'Stars where it snows. Sends the centres '
              'of the ~5 km grid cells where the radar sees rain or snow to '
              'Open-Meteo, at most every 15 min.',
            ),
            value: settings.radarSnow,
            onChanged: settings.radarOverlay ? controller.setRadarSnow : null,
          ),
          SwitchListTile(
            key: const Key('windArrowSwitch'),
            secondary: const Icon(Icons.air),
            title: const Text('Wind arrow on the map'),
            subtitle: const Text(
              'A small arrow beside your position: where the wind blows and '
              'how strong. Riding, the more of it into your face the redder, '
              'the more from behind the greener. Sends your area (about 2 km) '
              'to Open-Meteo, at most every 15 min — the same request as the '
              'TEMP and WIND tiles.',
            ),
            value: settings.windArrow,
            onChanged: controller.setWindArrow,
          ),
          const Divider(),
          const SettingsHeader('Units'),
          RadioGroup<UnitSystem>(
            groupValue: settings.units,
            onChanged: (u) {
              if (u != null) controller.setUnits(u);
            },
            child: Column(
              children: [
                RadioListTile<UnitSystem>(
                  key: const Key('unitsMetric'),
                  value: UnitSystem.metric,
                  title: const Text('Metric (km, km/h)'),
                ),
                RadioListTile<UnitSystem>(
                  key: const Key('unitsImperial'),
                  value: UnitSystem.imperial,
                  title: const Text('Imperial (mi, mph)'),
                ),
              ],
            ),
          ),
          const Divider(),
          const SettingsHeader('Bikes'),
          // Wheel size, auto-pause and auto-start are per bike: the active
          // bike's apply. Its tile is the way in from here.
          Consumer(builder: (context, ref, _) {
            final profiles = ref.watch(bikeProfilesProvider).profiles;
            final active = ref.watch(bikeProfilesProvider).active;
            return Column(
              children: [
                ListTile(
                  key: const Key('bikeProfilesTile'),
                  leading: const Icon(Icons.pedal_bike),
                  title: const Text('Bike profiles'),
                  subtitle: Text(active != null
                      ? '${profiles.length} bike${profiles.length == 1 ? '' : 's'}'
                          ' • active: ${active.name}'
                      : 'No bikes yet'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => context.push('/bike-profiles'),
                ),
                if (active != null)
                  ListTile(
                    key: const Key('activeBikeSettingsTile'),
                    leading: const Icon(Icons.tune),
                    title: Text('Settings for ${active.name}'),
                    subtitle: Text(bikeSettingsSummary(
                        ref.watch(activeBikeSettingsProvider))),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => context.push('/bike-profiles/${active.id}'),
                  ),
                if (active != null)
                  ChainsTile(
                    key: const Key('activeBikeChainsTile'),
                    bikeId: active.id,
                    title: 'Chains for ${active.name}',
                  ),
                ListTile(
                  key: const Key('riderWeightTile'),
                  leading: const Icon(Icons.person_outline),
                  title: const Text('Your weight'),
                  subtitle: Text(
                      '${formatWeight(settings.riderWeightKg, settings.units)}'
                      ' — for the POWER tile\'s estimate, with the bike\'s'),
                  trailing: const Icon(Icons.edit_outlined),
                  onTap: () => editRiderWeight(context, ref),
                ),
              ],
            );
          }),
          const Divider(),
          const SettingsHeader('Controls'),
          // Volume-key start/stop where the platform can capture the keys
          // (Android); the hand-over-screen hold where it's wired (iOS).
          if (volumeKeysSupported)
            SwitchListTile(
              key: const Key('hardwareButtonsSwitch'),
              title: const Text('Volume keys start/stop'),
              subtitle: const Text(
                'Volume up starts a ride, volume down stops it. Works with '
                'gloves.',
              ),
              value: settings.hardwareButtonsEnabled,
              onChanged: controller.setHardwareButtons,
            ),
          if (proximityHoldSupported)
            SwitchListTile(
              key: const Key('proximityHoldSwitch'),
              title: const Text('Hand over screen start/stop'),
              subtitle: const Text(
                'Hold a hand over the top of the screen for 2 seconds to start '
                'a ride. To stop it: hold until it buzzes, take the hand away '
                'and hold again within 6 seconds. Works with gloves. The '
                'screen goes dark while covered.',
              ),
              value: settings.proximityHoldEnabled,
              onChanged: controller.setProximityHoldEnabled,
            ),
          Consumer(builder: (context, ref, _) {
            final places = ref.watch(ridePlacesProvider);
            return ListTile(
              key: const Key('placesTile'),
              leading: const Icon(Icons.place_outlined),
              title: const Text('Start/stop places'),
              subtitle: Text(places.isEmpty
                  ? 'Start a ride by leaving home, stop it on arrival'
                  : '${places.length} place${places.length == 1 ? '' : 's'}'
                      '${settings.placesEnabled ? '' : ' • off'}'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => context.push('/places'),
            );
          }),
          ListTile(
            key: const Key('keepScreenOnTile'),
            leading: const Icon(Icons.light_mode_outlined),
            title: const Text('Keep screen on without a ride'),
            subtitle: Text(settings.keepScreenOnMinutes == 0
                ? 'Off: only while a ride records'
                : 'While Radl is open, until the phone hasn\'t moved for '
                    '${settings.keepScreenOnMinutes} min'),
            onTap: () => _pickMinutes(
              context,
              title: 'Keep screen on without a ride',
              help: 'So Radl is open when you set off — to start a ride by '
                  'leaving a place, or by auto-start. Goes off once the phone '
                  'hasn\'t moved for this long, so a phone left lying around '
                  'still turns its screen and GPS off.',
              keyPrefix: 'keepScreenOn',
              choices: AppSettings.keepScreenOnChoices,
              current: settings.keepScreenOnMinutes,
              onChosen: controller.setKeepScreenOnMinutes,
            ),
          ),
          ListTile(
            key: const Key('continueRideTile'),
            leading: const Icon(Icons.replay),
            title: const Text('Continue a stopped ride'),
            subtitle: Text(settings.continueRideWithinMinutes == 0
                ? 'Off: starting again is always a new ride'
                : 'Starting by hand within '
                    '${settings.continueRideWithinMinutes} min, where it '
                    'stopped, continues the ride'),
            onTap: () => _pickMinutes(
              context,
              title: 'Continue a stopped ride',
              help: 'Starting a ride by hand (tapping TIME, a volume key, a '
                  'hand over the screen) soon after stopping one, still at '
                  'the same place, continues it — an accidental stop or a '
                  'short break '
                  'stays one ride. A notice then offers a new ride instead. '
                  'Rides started by a place or by auto-start are always new. '
                  'Apple Health gets a ride once it can no longer be '
                  'continued.',
              keyPrefix: 'continueRide',
              choices: AppSettings.continueRideChoices,
              current: settings.continueRideWithinMinutes,
              onChosen: controller.setContinueRideWithinMinutes,
            ),
          ),
          SwitchListTile(
            key: const Key('vibrateStartStopSwitch'),
            title: const Text('Vibrate on start/stop'),
            subtitle: const Text(
              'Confirms by feel: 1 buzz = ride started, 2 = stopped, '
              '3 = bike switched.',
            ),
            value: settings.vibrateOnStartStop,
            onChanged: controller.setVibrateOnStartStop,
          ),
          if (appleHealthSupported) ...[
            const Divider(),
            const SettingsHeader('Apple Health'),
            const _AppleHealthSwitch(),
          ],
          const Divider(),
          const SettingsHeader('Data'),
          const _RideWeatherSwitch(),
          ListTile(
            key: const Key('syncTile'),
            leading: const Icon(Icons.sync),
            title: const Text('Sync'),
            subtitle: const Text(
                'Keep rides in step across phones via Nextcloud / WebDAV'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => context.push('/sync'),
          ),
          ListTile(
            key: const Key('recentlyDeletedTile'),
            leading: const Icon(Icons.restore_from_trash_outlined),
            title: const Text('Recently deleted'),
            subtitle: Text(
                'Restore deleted rides (kept ${settings.retentionDays} days)'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => context.push('/recently-deleted'),
          ),
          ListTile(
            key: const Key('retentionTile'),
            leading: const Icon(Icons.history),
            title: const Text('Keep deleted rides & safety backups'),
            subtitle: Text('${settings.retentionDays} days'),
            onTap: () => _editRetention(context, ref, settings),
          ),
          ListTile(
            key: const Key('backupRestoreTile'),
            leading: const Icon(Icons.save_alt),
            title: const Text('Backup & restore'),
            subtitle: const Text('Move your rides to another phone'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => context.push('/backup'),
          ),
          ListTile(
            key: const Key('batteryTestTile'),
            leading: const Icon(Icons.battery_std),
            title: const Text('Battery runtime test'),
            subtitle: const Text('How long the phone lasts on a ride'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => context.push('/battery-test'),
          ),
          ListTile(
            key: const Key('oruxmapsImportTile'),
            leading: const Icon(Icons.map_outlined),
            title: const Text('Import from OruxMaps'),
            subtitle: const Text('Bring in tracks recorded with OruxMaps'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => context.push('/oruxmaps-import'),
          ),
          ListTile(
            key: const Key('recalculateDistancesTile'),
            leading: const Icon(Icons.straighten),
            title: const Text('Recalculate ride distances'),
            subtitle: const Text(
              'Fixes rides recorded before a GPS-jitter distance fix',
            ),
            onTap: () => _recalculateDistances(context, ref),
          ),
          ListTile(
            key: const Key('removeDuplicatesTile'),
            leading: const Icon(Icons.content_copy),
            title: const Text('Remove duplicate rides'),
            subtitle: const Text(
              'Fixes rides imported twice by an overlapping OruxMaps import',
            ),
            onTap: () => _removeDuplicates(context, ref),
          ),
          const Divider(),
          const SettingsHeader('About'),
          const ListTile(
            key: Key('appVersionTile'),
            leading: Icon(Icons.info_outline),
            title: Text('Radl'),
            subtitle: Text('Version $kAppVersion (build $kAppBuild)'),
          ),
          ListTile(
            key: const Key('feedbackTile'),
            leading: const Icon(Icons.forum_outlined),
            title: const Text('Questions, ideas, problems'),
            subtitle: const Text(
              "Post them on Radl's GitHub page — choose Problem, Idea or "
              'Question. Posting needs a free GitHub account.',
            ),
            trailing: const Icon(Icons.open_in_new),
            onTap: () => _openLink(context, openProjectIssues, projectIssuesUri),
          ),
          ListTile(
            key: const Key('sourceCodeTile'),
            leading: const Icon(Icons.code),
            title: const Text('Source code'),
            subtitle: const Text(
              'Radl is free software under the GNU GPL 3.0 or later. Its '
              'source code is on GitHub.',
            ),
            trailing: const Icon(Icons.open_in_new),
            onTap: () => _openLink(context, openProjectRepo, projectRepoUri),
          ),
          const ListTile(
            key: Key('osmCreditTile'),
            leading: Icon(Icons.map_outlined),
            title: Text('Map data © OpenStreetMap contributors'),
            subtitle: Text('Available under the Open Database License (ODbL)'),
            trailing: Icon(Icons.open_in_new),
            onTap: openOsmCopyright,
          ),
          const ListTile(
            key: Key('radarCreditTile'),
            leading: Icon(Icons.umbrella_outlined),
            title: Text('Rain radar: Deutscher Wetterdienst (DWD)'),
            subtitle: Text('DWD\'s radar composite, licensed under CC BY 4.0. '
                'Smoothed and recoloured by Radl.'),
            trailing: Icon(Icons.open_in_new),
            onTap: openDwdTerms,
          ),
          const ListTile(
            key: Key('radarOperaCreditTile'),
            leading: Icon(Icons.public),
            title: Text('Rain radar beyond DWD\'s: © EUMETNET (OPERA)'),
            subtitle: Text('OPERA radar composite, licensed under CC BY 4.0. '
                'Reprojected and recoloured by Radl.'),
            trailing: Icon(Icons.open_in_new),
            onTap: openRadarLicence,
          ),
          const ListTile(
            key: Key('weatherCreditTile'),
            leading: Icon(Icons.thermostat),
            title: Text('Weather data by Open-Meteo.com'),
            subtitle: Text(
              'For the weather tiles, the wind arrow, the snow on the rain '
              "radar, the weather along a route and each ride's weather. "
              'Licensed under CC BY 4.0.',
            ),
            trailing: Icon(Icons.open_in_new),
            onTap: openOpenMeteo,
          ),
        ],
      ),
    );
  }

  /// Opens a link in the browser; when nothing can open it, shows the address
  /// so the rider can type it elsewhere.
  Future<void> _openLink(
    BuildContext context,
    Future<bool> Function() open,
    Uri uri,
  ) async {
    if (await open() || !context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('No browser to open ${uri.host}${uri.path}')),
    );
  }

  /// Picks one of [choices] (minutes; 0 = off) in a dialog.
  Future<void> _pickMinutes(
    BuildContext context, {
    required String title,
    required String help,
    required String keyPrefix,
    required List<int> choices,
    required int current,
    required Future<void> Function(int) onChosen,
  }) async {
    final chosen = await showDialog<int>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        scrollable: true,
        content: RadioGroup<int>(
          groupValue: current,
          onChanged: (m) => Navigator.pop(ctx, m),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(help, style: Theme.of(ctx).textTheme.bodySmall),
              const SizedBox(height: 8),
              for (final m in choices)
                RadioListTile<int>(
                  key: Key('${keyPrefix}_$m'),
                  value: m,
                  contentPadding: EdgeInsets.zero,
                  title: Text(m == 0 ? 'Off' : '$m min'),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
        ],
      ),
    );
    if (chosen != null) await onChosen(chosen);
  }

  Future<void> _recalculateDistances(
    BuildContext context,
    WidgetRef ref,
  ) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Recalculate ride distances?'),
        content: const Text(
          'Recomputes every ride\'s distance/average/max from its recorded '
          'points using the current maths. Use this once after an update '
          'that changes how distance is calculated (e.g. the GPS-jitter '
          'fix) so old rides match new ones.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const Key('recalculateDistancesConfirm'),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Recalculate'),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;

    final messenger = ScaffoldMessenger.of(context);
    final n = await recalculateAllTrackStats(
      ref.read(appDatabaseProvider),
      ref.read(bikeSettingsLookupProvider),
    );
    ref.invalidate(tracksProvider);
    messenger.showSnackBar(
      SnackBar(content: Text('Recalculated $n ride${n == 1 ? '' : 's'}')),
    );
  }

  Future<void> _removeDuplicates(BuildContext context, WidgetRef ref) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Remove duplicate rides?'),
        content: const Text(
          'Removes rides that share the exact same start time as another '
          'ride, keeping the first-recorded copy of each (the copies go to '
          'Recently deleted) — safe to run any time, and a no-op if you have '
          'no duplicates. Use this if an '
          'OruxMaps import ran twice at once (e.g. tapped again before a '
          'slow import finished) and left duplicate rides behind.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const Key('removeDuplicatesConfirm'),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;

    final messenger = ScaffoldMessenger.of(context);
    final n = await removeDuplicateTracks(ref.read(appDatabaseProvider));
    ref.invalidate(tracksProvider);
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          n == 0 ? 'No duplicates found' : 'Removed $n duplicate ride${n == 1 ? '' : 's'}',
        ),
      ),
    );
  }

  Future<void> _editRetention(
    BuildContext context,
    WidgetRef ref,
    AppSettings settings,
  ) async {
    final controllerText =
        TextEditingController(text: settings.retentionDays.toString());
    final days = await showDialog<int>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Keep for (days)'),
        content: TextField(
          key: const Key('retentionField'),
          controller: controllerText,
          keyboardType: TextInputType.number,
          autofocus: true,
          decoration: const InputDecoration(
            helperText: 'Deleted rides stay restorable, and automatic safety '
                'backups are kept, for this long (1–365)',
            helperMaxLines: 3,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const Key('retentionSave'),
            onPressed: () =>
                Navigator.pop(ctx, int.tryParse(controllerText.text.trim())),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    if (days != null && days >= 1 && days <= 365) {
      await ref.read(settingsProvider.notifier).setRetentionDays(days);
    }
  }
}

/// "Save rides to Apple Health" (iOS). Turning it on asks iOS for permission
/// first and stays off if it isn't granted.
class _AppleHealthSwitch extends ConsumerWidget {
  const _AppleHealthSwitch();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final enabled =
        ref.watch(settingsProvider.select((s) => s.saveToAppleHealth));
    return SwitchListTile(
      key: const Key('appleHealthSwitch'),
      title: const Text('Save rides to Apple Health'),
      subtitle: const Text(
        'Each finished ride is saved as a cycling workout with route, distance '
        'and heart rate. Strava can import it from there: in Strava, Settings → '
        'Applications, Services, and Devices → Health.',
      ),
      value: enabled,
      onChanged: (on) async {
        final controller = ref.read(settingsProvider.notifier);
        if (!on) return controller.setSaveToAppleHealth(false);
        final messenger = ScaffoldMessenger.of(context);
        bool allowed;
        String? problem;
        try {
          allowed = await ref.read(appleHealthServiceProvider).requestAccess();
        } on AppleHealthException catch (e) {
          allowed = false;
          problem = e.message;
        }
        if (allowed) {
          await controller.setSaveToAppleHealth(true);
        } else {
          messenger.showSnackBar(SnackBar(
            content: Text(problem ??
                'Apple Health access was not granted. Allow it in the Health '
                'app → Sharing → Apps → Radl.'),
          ));
        }
      },
    );
  }
}

/// Lets the rider give ride maps (ride details) a style of their own — e.g.
/// a detailed map to look a ride over while riding with a minimal one.
Future<void> _pickRideMapStyle(BuildContext context, WidgetRef ref) async {
  final settings = ref.read(settingsProvider);
  Widget option(Key key, String label, bool selected, AppColorScheme? value) =>
      ListTile(
        key: key,
        title: Text(label),
        trailing: selected ? const Icon(Icons.check) : null,
        onTap: () => Navigator.pop(context, (value,)),
      );
  final picked = await showDialog<(AppColorScheme?,)>(
    context: context,
    builder: (ctx) => SimpleDialog(
      title: const Text('Map style for ride details'),
      children: [
        option(const Key('rideMapStyleOption_app'),
            'As the app (${settings.colorScheme.label})',
            settings.rideMapStyle == null, null),
        for (final s in AppColorScheme.values)
          option(Key('rideMapStyleOption_${s.name}'), s.label,
              settings.rideMapStyle == s, s),
      ],
    ),
  );
  if (picked != null) {
    await ref.read(settingsProvider.notifier).setRideMapStyle(picked.$1);
  }
}

/// "Weather for rides", with how far the past rides have got.
class _RideWeatherSwitch extends ConsumerWidget {
  const _RideWeatherSwitch();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final on = ref.watch(settingsProvider.select((s) => s.rideWeather));
    final status = on ? ref.watch(rideWeatherControllerProvider) : null;
    final waiting = status?.waiting;
    final String? progress = status == null
        ? null
        : status.failing
            ? 'Waiting for a connection'
            : waiting == null
                ? null
                : waiting == 0
                    ? 'Every ride has its weather'
                    : '$waiting ride${waiting == 1 ? '' : 's'} still to get '
                        'their weather (while Radl is open)';
    return SwitchListTile(
      key: const Key('rideWeatherSwitch'),
      secondary: const Icon(Icons.cloud_outlined),
      title: const Text('Weather for rides'),
      subtitle: Text(
        'Temperature, wind and rain of every ride, past ones too, from '
        "Open-Meteo — with wind arrows on the ride's map. Sends each ride's "
        'places (~2 km) and times.'
        '${progress == null ? '' : '\n$progress'}',
        key: const Key('rideWeatherSubtitle'),
      ),
      isThreeLine: true,
      value: on,
      onChanged: ref.read(settingsProvider.notifier).setRideWeather,
    );
  }
}
