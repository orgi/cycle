import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'core/theme.dart';
import 'features/backup/presentation/backup_screen.dart';
import 'features/battery_test/presentation/battery_test_screen.dart';
import 'features/chains/presentation/chain_stats_screen.dart';
import 'features/chains/presentation/chains_screen.dart';
import 'features/settings/application/settings_providers.dart';
import 'features/map/presentation/manage_maps_screen.dart';
import 'features/map/presentation/map_screen.dart';
import 'features/motion/presentation/mount_calibration_screen.dart';
import 'features/places/presentation/ride_places_screen.dart';
import 'features/routing/presentation/saved_routes_screen.dart';
import 'features/sensors/presentation/sensors_screen.dart';
import 'features/settings/presentation/bike_profiles_screen.dart';
import 'features/settings/presentation/bike_settings_screen.dart';
import 'features/tracks/presentation/oruxmaps_import_screen.dart';
import 'features/tracks/presentation/ride_classifier_screen.dart';
import 'features/tracks/presentation/track_detail_screen.dart';
import 'features/settings/presentation/settings_screen.dart';
import 'features/tracks/presentation/tracks_screen.dart';
import 'features/sync/presentation/sync_settings_screen.dart';
import 'features/tracks/presentation/recently_deleted_screen.dart';
import 'features/wheels/presentation/wheels_screen.dart';

/// App-wide router. The home screen combines the map + live stats; the download
/// manager, sensors and rides are reachable from its app bar.
final GoRouter appRouter = GoRouter(
  routes: [
    GoRoute(path: '/', builder: (context, state) => const MapScreen()),
    GoRoute(
      path: '/maps',
      builder: (context, state) => const ManageMapsScreen(),
    ),
    GoRoute(
      path: '/routes',
      builder: (context, state) => const SavedRoutesScreen(),
    ),
    GoRoute(
      path: '/places',
      builder: (context, state) => const RidePlacesScreen(),
    ),
    GoRoute(
      path: '/sensors',
      builder: (context, state) => const SensorsScreen(),
    ),
    GoRoute(path: '/tracks', builder: (context, state) => const TracksScreen()),
    GoRoute(
      path: '/tracks/:id',
      builder: (context, state) =>
          TrackDetailScreen(trackId: int.parse(state.pathParameters['id']!)),
    ),
    GoRoute(
      path: '/settings',
      builder: (context, state) => const SettingsScreen(),
    ),
    GoRoute(
      path: '/bike-profiles',
      builder: (context, state) => const BikeProfilesScreen(),
    ),
    GoRoute(
      path: '/bike-profiles/:id',
      builder: (context, state) =>
          BikeSettingsScreen(bikeId: state.pathParameters['id']!),
    ),
    GoRoute(
      path: '/bike-profiles/:id/wheels',
      builder: (context, state) =>
          WheelsScreen(bikeId: state.pathParameters['id']!),
    ),
    GoRoute(
      path: '/bike-profiles/:id/mount',
      builder: (context, state) =>
          MountCalibrationScreen(bikeId: state.pathParameters['id']!),
    ),
    GoRoute(
      path: '/bike-profiles/:id/chains',
      builder: (context, state) =>
          ChainsScreen(bikeId: state.pathParameters['id']!),
    ),
    GoRoute(
      path: '/chain-stats',
      builder: (context, state) =>
          ChainStatsScreen(bikeId: state.uri.queryParameters['bike']),
    ),
    GoRoute(
      path: '/classify-rides',
      builder: (context, state) => const RideClassifierScreen(),
    ),
    GoRoute(path: '/backup', builder: (context, state) => const BackupScreen()),
    GoRoute(
      path: '/battery-test',
      builder: (context, state) => const BatteryTestScreen(),
    ),
    GoRoute(
      path: '/sync',
      builder: (context, state) => const SyncSettingsScreen(),
    ),
    GoRoute(
      path: '/recently-deleted',
      builder: (context, state) => const RecentlyDeletedScreen(),
    ),
    GoRoute(
      path: '/oruxmaps-import',
      builder: (context, state) => const OruxMapsImportScreen(),
    ),
  ],
);

class CycleApp extends ConsumerWidget {
  const CycleApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scheme = ref.watch(settingsProvider.select((s) => s.colorScheme));
    final theme = buildAppTheme(scheme);
    return MaterialApp.router(
      title: 'Radl',
      debugShowCheckedModeBanner: false,
      // `theme` always wins under ThemeMode.light; the scheme's ThemeData already
      // carries the right brightness (light vs true-black).
      theme: theme,
      themeMode: ThemeMode.light,
      routerConfig: appRouter,
    );
  }
}
