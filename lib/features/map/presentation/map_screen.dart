import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:mapsforge_flutter/mapsforge.dart';
import 'package:mapsforge_flutter/marker.dart';
import 'package:mapsforge_flutter_core/model.dart';

import '../../../core/metrics/wheel_sets.dart';
import '../../../core/models/geo_sample.dart';
import '../../../core/models/home_layout.dart';
import '../../../core/sensors/gatt.dart';
import '../../../core/sensors/sensor_visibility.dart';
import '../../../core/services/bike_profiles/bike_profiles_state.dart';
import '../../../core/services/route_import_service.dart';
import '../../../core/sync/profile_sync.dart';
import '../../../core/theme.dart';
import '../../../core/utils/format.dart';
import '../../../core/utils/geo.dart';
import '../../../core/utils/gps_accuracy_filter.dart';
import '../../../core/widgets/every_second.dart';
import '../../backup/application/backup_providers.dart';
import '../../battery_test/application/battery_test_providers.dart';
import '../../battery_test/presentation/battery_test_screen.dart';
import '../../dashboard/application/auto_start_providers.dart';
import '../../dashboard/application/keep_screen_on_providers.dart';
import '../../dashboard/application/ride_providers.dart';
import '../../dashboard/presentation/ride_notice_presenter.dart';
import '../../places/application/ride_places_providers.dart';
import '../../radar/application/radar_providers.dart';
import '../../radar/presentation/radar_credit.dart';
import '../../radar/presentation/radar_forecast_bar.dart';
import '../../radar/presentation/radar_overlay.dart';
import '../../tracks/application/oruxmaps_import_service.dart';
import '../../weather/presentation/map_wind.dart';
import '../../weather/presentation/route_weather_sheet.dart';
import '../../weather/presentation/weather_info_sheet.dart';
import '../../weather/presentation/weather_credit.dart';
import '../../tracks/application/oruxmaps_providers.dart';
import '../../power/presentation/power_info_sheet.dart';
import '../../routing/application/follow_route_providers.dart';
import '../../routing/domain/follow_route.dart';
import '../../routing/domain/gpx_route_parser.dart';
import '../../routing/domain/route_navigator.dart';
import '../../sensors/application/sensor_providers.dart';
import '../../settings/application/bike_profile_providers.dart';
import '../../settings/application/hardware_button_providers.dart';
import '../../settings/application/settings_providers.dart';
import '../../settings/presentation/widgets/bike_color_dot.dart';
import '../../settings/presentation/widgets/bike_profile_picker.dart';
import '../../tracks/application/track_providers.dart';
import '../../wheels/application/wheel_providers.dart';
import '../../wheels/presentation/wheels_screen.dart';
import '../application/home_layout_providers.dart';
import '../application/map_providers.dart';
import '../application/map_render_service.dart';
import '../domain/map_install_link.dart';
import 'manage_maps_screen.dart';
import 'home_overlay.dart';
import 'live_track_marker.dart';
import 'osm_attribution.dart';
import 'route_arrows_marker.dart';

/// User's choice when a timestamped GPX arrives — it could be either.
enum _GpxChoice { cancel, follow, importRide }

/// The single main screen: a full-screen offline map (with the recorded track
/// and current location) plus the live ride statistics as semi-transparent
/// overlays — map and stats together on one screen.
class MapScreen extends ConsumerStatefulWidget {
  const MapScreen({super.key});

  @override
  ConsumerState<MapScreen> createState() => _MapScreenState();
}

class _MapScreenState extends ConsumerState<MapScreen>
    with WidgetsBindingObserver {
  final _ScreenMarkerDatastore _markers = _ScreenMarkerDatastore();
  // The recorded track and the location dot: one long-lived marker each,
  // updated in place on every fix (see live_track_marker.dart for why).
  late final LiveTrackMarker _track = LiveTrackMarker(
    color: _accents.track,
    arrowColor: _accents.meStroke,
  );
  late final LivePositionMarker _me = LivePositionMarker(
    fillColor: _accents.me,
    strokeColor: _accents.meStroke,
    haloColor: _dotHalo(ref.read(settingsProvider).radarOverlay),
  );

  /// The location dot, for the GUI tests: it's drawn on the map's canvas,
  /// not a widget they can find.
  @visibleForTesting
  LivePositionMarker get locationDot => _me;

  /// A dark ring around the location dot while the rain radar is on: its
  /// light blue is close to the dark style's cyan dot, and its bright colours
  /// to the dot's white edge.
  static int _dotHalo(bool radar) => radar ? 0xFF000000 : 0;

  CircleMarker? _ghostMarker;
  // The followed route (a custom dashed-arrow marker, pixel-spaced + correctly
  // rotated).
  RouteArrowsMarker? _routeArrowsMarker;
  bool _initialPositionSet = false;
  LatLong? _centeredOn;
  // Follow mode: the map re-centres on each GPS fix. Panning the map turns it
  // off (so you can scout routes) until you tap the recenter button.
  bool _follow = true;
  LatLong? _lastFix;

  /// The "hand over the screen again to stop" countdown, while it shows.
  ScaffoldFeatureController<SnackBar, SnackBarClosedReason>? _stopArmedSnack;

  /// Ride notices as snackbars (a reminder isn't dropped by a newer one).
  late final _notices = RideNoticePresenter(
    onNewRide: () =>
        ref.read(recordingProvider.notifier).startNewRideInstead(),
    onOpen: (route) => context.push(route),
  );
  StreamSubscription<Object>? _manualMoveSub;
  MapModel? _manualMoveModel;

  /// Overlay accent colours for the active colour scheme.
  MapAccents get _accents =>
      MapAccents.of(ref.read(settingsProvider).colorScheme);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _markers
      ..addMarker(_track)
      ..addMarker(_me)
      ..topMarkers = [_track, _me];
    _me.avoid = [_track];
    // The wind arrow beside the dot (layers menu): redrawn in place, like
    // the dot, never a widget rebuild per fix.
    ref.listenManual(mapWindProvider, (_, wind) {
      _me.wind = wind;
      _markers.requestRepaint();
    }, fireImmediately: true);
    _seedFromCurrentRecording();
    // Pick up a GPX / ride-backup / OruxMaps db / map install link the app was
    // opened/shared with.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _checkIncomingGpx();
      _checkIncomingBackup();
      _checkIncomingOruxMaps();
      _checkIncomingMapLink();
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _manualMoveSub?.cancel();
    _markers.disposeForReal();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // A GPX / ride-backup may have been opened/shared while we were backgrounded.
    if (state == AppLifecycleState.resumed) {
      _checkIncomingGpx();
      _checkIncomingBackup();
      _checkIncomingOruxMaps();
      _checkIncomingMapLink();
    }
    // Remember the current zoom when leaving the foreground.
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused) {
      final z = ref
          .read(activeMapModelProvider)
          .value
          ?.model
          .lastPosition
          ?.zoomlevel;
      if (z != null) ref.read(settingsProvider.notifier).setMapZoom(z);
    }
  }

  /// Follows a GPX the app was opened with ("Open with Cycle" / "Share to
  /// Cycle"), if any. A GPX with per-point timestamps (a *recorded* track,
  /// e.g. an OruxMaps per-track export — see `GpxRideImportService`'s doc
  /// comment) could equally be a past ride, so the user is asked; a plain
  /// (untimed) route is followed directly, same as before.
  Future<void> _checkIncomingGpx() async {
    if (!mounted) return;
    final incoming = await ref
        .read(incomingGpxServiceProvider)
        .consumePending();
    if (incoming == null) return;

    FollowRoute route;
    try {
      route = parseGpxRoute(incoming.xml, fallbackName: incoming.name);
    } on FormatException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: Text('Invalid GPX: ${e.message}')));
      }
      return;
    } on Object catch (_) {
      return;
    }
    if (!mounted) return;

    if (!route.isTimed) {
      await _followIncoming(route, incoming.xml);
      return;
    }

    final choice = await showDialog<_GpxChoice>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Shared GPX file'),
        content: Text(
          '"${route.name}" has recorded times — is this a route to follow '
          'live, or a past ride to add to your history?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, _GpxChoice.cancel),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, _GpxChoice.follow),
            child: const Text('Follow route'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, _GpxChoice.importRide),
            child: const Text('Import as ride'),
          ),
        ],
      ),
    );
    if (!mounted || choice == null || choice == _GpxChoice.cancel) return;

    if (choice == _GpxChoice.follow) {
      await _followIncoming(route, incoming.xml);
      return;
    }

    final messenger = ScaffoldMessenger.of(context);
    try {
      final imported = await ref
          .read(gpxRideImportServiceProvider)
          .importRide(incoming.xml, fallbackName: incoming.name);
      if (!mounted) return;
      ref.invalidate(tracksProvider);
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            imported
                ? 'Imported ride "${route.name}"'
                : 'That ride is already in your history',
          ),
        ),
      );
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('Import failed: $e')));
    }
  }

  /// Follows an opened GPX and keeps it in the saved routes.
  Future<void> _followIncoming(FollowRoute route, String xml) async {
    final messenger = ScaffoldMessenger.of(context);
    try {
      await ref.read(followRouteProvider.notifier).followAndSave(route, xml);
      messenger.showSnackBar(SnackBar(content: Text('Following ${route.name}')));
    } catch (e) {
      messenger.showSnackBar(SnackBar(
          content: Text('Following ${route.name}, but it could not be saved: $e')));
    }
  }

  /// Imports a `.sqlite` ride-backup the app was opened/shared with (e.g.
  /// "Open with Cycle" after downloading one from OneDrive on another phone).
  Future<void> _checkIncomingBackup() async {
    if (!mounted) return;
    int? imported;
    try {
      imported = await ref
          .read(backupImportControllerProvider.notifier)
          .importIncomingIfAny();
    } on Object catch (_) {
      return;
    }
    if (imported != null && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            imported == 0
                ? 'No new rides in that backup'
                : 'Imported $imported ride${imported == 1 ? '' : 's'} from backup',
          ),
        ),
      );
    }
  }

  /// Imports an OruxMaps `oruxmapstracks.db` the app was opened/shared with
  /// (e.g. "Open with Cycle" from a file manager — no PC/adb needed).
  Future<void> _checkIncomingOruxMaps() async {
    if (!mounted) return;
    ({int imported, int backfilledRides})? result;
    try {
      result = await ref
          .read(oruxMapsImportControllerProvider.notifier)
          .importIncomingIfAny();
    } on Object catch (_) {
      return;
    }
    if (result != null && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            summarizeOruxImport(
              imported: result.imported,
              backfilledRides: result.backfilledRides,
            ),
          ),
        ),
      );
    }
  }

  /// An OpenAndroMaps install button the rider tapped in the browser
  /// (`mf-V4-map://…`): confirm, then download (see Manage maps).
  Future<void> _checkIncomingMapLink() async {
    final link =
        await ref.read(incomingMapLinkServiceProvider).consumePending();
    if (link == null || !mounted) return;
    await confirmAndDownloadMapLink(context, ref, link);
  }

  Future<void> _seedFromCurrentRecording() async {
    final trackId = ref.read(recordingProvider.notifier).currentTrackId;
    if (trackId == null) return;
    final points = await ref.read(appDatabaseProvider).pointsFor(trackId);
    if (!mounted) return;
    _track.setAll(points.map((p) => LatLong(p.latitude, p.longitude)));
    _markers.requestRepaint();
  }

  /// Prompts to resume a ride a crash/kill interrupted (recovered at startup).
  void _offerResume(int trackId) {
    if (!mounted || ref.read(recordingProvider)) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: const Text('Last ride was interrupted'),
        duration: const Duration(seconds: 12),
        action: SnackBarAction(
          label: 'RESUME',
          onPressed: () => ref.read(recordingProvider.notifier).resume(trackId),
        ),
      ),
    );
  }

  void _onPosition(MapModel model, GeoSample sample) {
    final firstFix = !_initialPositionSet;
    _initialPositionSet = true;
    final here = LatLong(sample.latitude, sample.longitude);

    // Only grow the recorded track while a ride is being recorded — otherwise
    // the map would draw a line just from idling/moving with the app open. A
    // battery test draws its simulated ride's track too: drawing it is part of
    // what a ride costs.
    // The line shows what is recorded, so it skips a fix the recording drops
    // as too inaccurate (see RideController); the dot below shows every fix.
    if ((ref.read(recordingProvider) || ref.read(batteryTestProvider) != null) &&
        isAccurateEnough(sample)) {
      final last = _track.last;
      if (last == null ||
          haversineMeters(
                last.latitude,
                last.longitude,
                here.latitude,
                here.longitude,
              ) >
              2) {
        _track.add(here);
      }
    }

    // Every fix moves the dot, however inaccurate: it shows where the GPS
    // thinks we are right now (stopped included), not the last recorded point.
    _me.position = here;
    _markers.requestRepaint();

    // Follow the rider, but keep the zoom they chose. Only the first fix sets a
    // zoom (the remembered one); later fixes use moveTo, which preserves the
    // current zoom — otherwise a manual zoom snaps back on the next 1 Hz fix.
    _lastFix = here;
    final center = model.lastPosition;
    if (firstFix || center == null) {
      final zoom = ref.read(settingsProvider).mapZoom;
      model.setPosition(MapPosition(sample.latitude, sample.longitude, zoom));
    } else if (_follow && _movedBeyondDeadband(center, here)) {
      model.moveTo(sample.latitude, sample.longitude);
    }
    // Inside the deadband we skip moveTo: the dot (updated above) drifts within
    // the static map, so the tiles aren't re-stamped/redrawn on every fix.
  }

  /// While following, only re-centre once the rider has drifted past a fraction
  /// of the visible map toward the nearest edge — not on every 1 Hz fix. Skips a
  /// tile redraw per second to save battery; the map jumps back to centre only
  /// when the dot approaches the edge.
  static const double _followDeadbandFraction = 0.45;
  bool _movedBeyondDeadband(MapPosition center, LatLong here) {
    if (!mounted) return true;
    // metres per pixel at this latitude/zoom (web-mercator).
    final mpp =
        156543.03392 *
        math.cos(center.latitude * math.pi / 180.0) /
        math.pow(2, center.zoomlevel);
    final size = MediaQuery.sizeOf(context);
    final halfMinPx = math.min(size.width, size.height) / 2.0;
    final threshold = _followDeadbandFraction * halfMinPx * mpp;
    final offset = haversineMeters(
      center.latitude,
      center.longitude,
      here.latitude,
      here.longitude,
    );
    return offset > threshold;
  }

  /// Subscribe to the map's manual-move (pan/zoom gesture) events so panning
  /// pauses follow. Re-subscribes when the active map model is swapped.
  void _watchManualMove(MapModel model) {
    if (identical(_manualMoveModel, model)) return;
    _manualMoveSub?.cancel();
    _manualMoveModel = model;
    _manualMoveSub = model.manualMoveStream.listen((_) {
      if (_follow && mounted) setState(() => _follow = false);
    });
  }

  /// Recenter on the last GPS fix and resume following.
  void _recenter() {
    final model = ref.read(activeMapModelProvider).value?.model;
    final fix = _lastFix;
    if (model != null && fix != null) {
      model.moveTo(fix.latitude, fix.longitude);
    }
    setState(() => _follow = true);
  }

  /// Tapping a sensor stat tile: quick one-shot manual reconnect of that
  /// sensor (direct connect, no scanning — so it doesn't disturb the GPS),
  /// for when a paired sensor hasn't auto-linked. [action] returns how many
  /// sensors were kicked (0 → nothing of that kind here).
  Future<void> _runReconnect(Future<int> Function() action, String label) async {
    final messenger = ScaffoldMessenger.of(context);
    final kicked = await action();
    if (!mounted) return;
    messenger.showSnackBar(SnackBar(
      duration: const Duration(seconds: 2),
      content: Text(kicked > 0
          ? 'Reconnecting $label sensor…'
          : 'No $label sensor paired for this bike'),
    ));
  }

  /// Centre on the demo location once, after the map is ready — only while no
  /// real GPS fix has arrived. After that the map follows the position fixes
  /// and build() never moves it again.
  void _ensureInitialCenter(MapModel model, LatLong mapCenter) {
    // Once a GPS fix has positioned the camera, it owns it — don't yank back.
    if (_initialPositionSet) return;
    // Re-centre whenever a *different* map loads (e.g. after a download swaps
    // the active map), not just once — otherwise the camera stays parked over
    // the previous map's area and shows blank tiles.
    if (_centeredOn?.latitude == mapCenter.latitude &&
        _centeredOn?.longitude == mapCenter.longitude) {
      return;
    }
    _centeredOn = mapCenter;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_initialPositionSet) {
        // Centre on the loaded map's own area (not a fixed demo location), so a
        // downloaded region renders immediately even before a GPS fix, at the
        // remembered zoom; a GPS fix then snaps to the rider's position.
        model.setPosition(
          MapPosition(
            mapCenter.latitude,
            mapCenter.longitude,
            ref.read(settingsProvider).mapZoom,
          ),
        );
      }
    });
  }

  /// Wipes the recorded track from the map (on a recording start/stop).
  void _clearTrack() {
    _track.clear();
    _markers.requestRepaint();
  }

  /// Draws (or clears) the route being followed as a dashed blue guide line. The
  /// recorded track and location dot keep drawing on top of it.
  void _onRouteChanged(MapModel? model, FollowRoute? route) {
    if (_routeArrowsMarker != null) {
      _markers.removeMarker(_routeArrowsMarker!);
      _routeArrowsMarker = null;
    }
    if (route != null) {
      final pts = [
        for (final p in route.points) LatLong(p.latitude, p.longitude),
      ];
      // The route is a dashed line of small arrows — pixel-spaced so the gap
      // stays tiny at any zoom, each pointing in the travel direction. Bright
      // route colour so it stands out.
      _routeArrowsMarker = RouteArrowsMarker(path: pts, color: _accents.route);
      _markers.addMarker(_routeArrowsMarker!);
      // If we have no GPS fix yet, show the route by centring on its start.
      if (model != null && !_initialPositionSet) {
        final start = route.points.first;
        model.setPosition(MapPosition(start.latitude, start.longitude, 16));
      }
    }
    // The wind arrow beside the dot keeps off the track and the route.
    _me.avoid = [_track, ?_routeArrowsMarker];
    _markers.requestRepaint();
  }

  /// Moves (or clears) the ghost-rider marker — a translucent dot racing along
  /// the route.
  void _onGhost(GhostState? ghost) {
    final previous = _ghostMarker;
    if (previous != null) {
      _markers.removeMarker(previous);
      _ghostMarker = null;
    }
    if (ghost != null) {
      _ghostMarker = CircleMarker(
        latLong: LatLong(ghost.latitude, ghost.longitude),
        radius: 2.6,
        // translucent fill of the ghost accent so it shows on light & dark maps
        fillColor: 0x99000000 | (_accents.ghost & 0x00FFFFFF),
        strokeColor: _accents.ghost,
        strokeWidth: 0.8,
      );
      _markers.addMarker(_ghostMarker!);
    }
    _markers.requestRepaint();
  }

  @override
  Widget build(BuildContext context) {
    final mapModelAsync = ref.watch(activeMapModelProvider);
    // Keeps the ride metrics (and with them the recorded points' sensor
    // values) running whatever tiles the layout shows; each tile watches its
    // own value, so the map screen doesn't rebuild per fix.
    ref.listen(rideMetricsProvider, (_, _) {});
    final route = ref.watch(followRouteProvider);
    final progress = ref.watch(routeProgressProvider);
    final ghost = ref.watch(ghostProvider);
    final editing = ref.watch(homeLayoutEditingProvider);
    // Bottom stats with the OpenStreetMap credit below them, clear of the
    // system bar (see osmCreditLayout). Rides start and stop on the TIME tile
    // (see HomeOverlay); there is no Start/Stop button below.
    // Only whether the rain forecast's bar is open (not its every step).
    final forecastOpen = ref.watch(
      radarControllerProvider.select((s) => s.forecastMinutes != null),
    );
    final bottomLayout = osmCreditLayout(
      inset: MediaQuery.of(context).viewPadding.bottom,
      insetIsSeeThrough: defaultTargetPlatform == TargetPlatform.iOS,
    );
    final statsBottom = bottomLayout.statsBottom;
    // Keep the volume-key/proximity control, auto-start + wheel-size sync
    // alive while the home screen is mounted.
    ref.watch(hardwareButtonControllerProvider);
    ref.watch(autoStartControllerProvider);
    ref.watch(placeTriggerControllerProvider);
    ref.watch(keepScreenOnProvider);
    // A ride a place started/stopped, a manual start that continued the
    // last ride (offering a new ride instead), or the chain check due after
    // a ride.
    ref.listen(rideNoticeProvider, (_, notice) {
      if (notice != null) _notices.show(ScaffoldMessenger.of(context), notice);
    });
    // The chain reminder stays until dismissed — or the next ride starts;
    // so does the rain forecast's bar (it covers the bottom tiles).
    ref.listen(recordingProvider, (was, recording) {
      if (recording && was != true) {
        _notices.dismissReminder(ScaffoldMessenger.of(context));
        if (ref.read(radarControllerProvider).forecastMinutes != null) {
          ref.read(radarControllerProvider.notifier).closeForecast();
        }
      }
    });
    // The first hold of a stop by the hand over the screen: how long the
    // second may take (the screen is dark while covered, so this shows in
    // between).
    ref.listen(proximityStopProvider, (_, until) {
      _stopArmedSnack?.close();
      _stopArmedSnack = null;
      if (until == null) return;
      final left = until.difference(DateTime.now());
      if (left <= Duration.zero) return;
      _stopArmedSnack = (ScaffoldMessenger.of(context)..clearSnackBars())
          .showSnackBar(SnackBar(
        key: const Key('proximityStopArmed'),
        duration: left,
        behavior: SnackBarBehavior.floating,
        content: EverySecond(builder: (context) {
          final s = (until.difference(DateTime.now()).inMilliseconds / 1000)
              .ceil()
              .clamp(0, 99);
          return Text('Stop the ride? Hand over the screen again · $s s');
        }),
      ));
    });
    final batteryTest = ref.watch(batteryTestProvider);
    // A battery test that ended with the phone switching off: announce the
    // result once, the first time the home screen is up again.
    ref.listen(unseenShutdownResultProvider, (_, next) {
      final r = next.value;
      if (r == null) return;
      unawaited(ref.read(batteryTestProvider.notifier).markSeen(r.id));
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        key: const Key('batteryTestResultSnack'),
        duration: const Duration(seconds: 12),
        content: Text('Battery test: the phone lasted '
            '${formatRuntime(r.runtime)}'
            '${r.startLevel == null ? '' : ' (from ${r.startLevel} %)'}.'),
        action: SnackBarAction(
          label: 'Details',
          onPressed: () => context.push('/battery-test'),
        ),
      ));
    });
    ref.watch(sensorSettingsSyncProvider);
    // Reconnect previously-paired BLE sensors on launch.
    final pairedSensors = ref.watch(sensorConnectionProvider);
    final activeBike = ref.watch(bikeProfilesProvider).active;
    final visibleSensors = visibleSensorKinds(
      paired: pairedSensors,
      allowedSensorIds: activeBike?.sensorIds,
    );
    // A speed sensor's data feeds the top SPEED metric, not a dedicated tile,
    // so make SPEED tappable to reconnect it. Also enable it when a paired
    // sensor's kind isn't known yet (a flaky speed sensor that never linked
    // cleanly) so it's reachable at all.
    final allow = activeBike?.sensorIds;
    final canReconnectSpeed =
        visibleSensors.contains(SensorKind.speedCadence) ||
            pairedSensors.any((p) =>
                p.kinds.isEmpty && (allow == null || allow.contains(p.id)));

    ref.listen(currentPositionProvider, (_, next) {
      next.whenData((sample) {
        // Read the model fresh so early fixes aren't dropped against a stale
        // (still-loading) snapshot.
        final model = ref.read(activeMapModelProvider).value?.model;
        if (model != null) _onPosition(model, sample);
      });
    });

    // Draw / clear the followed route's guide line when it changes.
    ref.listen(followRouteProvider, (_, next) {
      _onRouteChanged(ref.read(activeMapModelProvider).value?.model, next);
    });

    // Move the ghost-rider marker as the race progresses.
    ref.listen(ghostProvider, (_, next) => _onGhost(next));

    // Start fresh on each recording start, and clear the line when it stops.
    ref.listen(recordingProvider, (prev, next) {
      if (prev == next) return;
      // On stop, clear the track. On start/resume, reload from the current
      // ride's saved points — empty for a fresh ride, the existing trail when
      // resuming an interrupted one.
      if (next) {
        _seedFromCurrentRecording();
      } else {
        _clearTrack();
      }
    });

    // A battery test's simulated track starts empty and goes with the test.
    ref.listen(batteryTestProvider.select((t) => t?.id), (prev, next) {
      if (prev != next) _clearTrack();
    });

    // Offer to resume a ride that a crash/kill interrupted (recovered above).
    ref.listen(interruptedTrackRecoveryProvider, (_, next) {
      next.whenData((resumableId) {
        if (resumableId != null) _offerResume(resumableId);
      });
    });

    ref.listen(settingsProvider.select((s) => s.radarOverlay), (_, radar) {
      _me.haloColor = _dotHalo(radar);
      _markers.requestRepaint();
    });

    // Recolour the overlays when the colour scheme changes (the map itself
    // reloads with the new render theme via activeMapModelProvider).
    ref.listen(settingsProvider.select((s) => s.colorScheme), (_, _) {
      final accents = _accents;
      _track
        ..color = accents.track
        ..arrowColor = accents.meStroke;
      _me
        ..fillColor = accents.me
        ..strokeColor = accents.meStroke;
      _onRouteChanged(
        ref.read(activeMapModelProvider).value?.model,
        ref.read(followRouteProvider),
      );
      _onGhost(ref.read(ghostProvider));
      _markers.requestRepaint();
    });

    return Scaffold(
      appBar: editing
          ? AppBar(
              automaticallyImplyLeading: false,
              title: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    activeBike == null
                        ? 'Edit layout'
                        : 'Layout for ${activeBike.name}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  Text(
                    'Drag to move, tap to change',
                    style: Theme.of(context)
                        .textTheme
                        .bodySmall
                        ?.copyWith(color: Colors.white60),
                  ),
                ],
              ),
              actions: [
                TextButton(
                  key: const Key('homeEditDone'),
                  onPressed: () =>
                      ref.read(homeLayoutEditingProvider.notifier).set(false),
                  child: const Text('Done'),
                ),
              ],
            )
          : AppBar(
        title: const Text('Radl'),
        // A dedicated, fixed-width slot for the bike-profile chip — putting it
        // in the title Row instead overflowed on a narrow phone once the title +
        // the chip + the 5 action icons all competed for the same app bar
        // width (verified on the emulator).
        leadingWidth: 96,
        leading: const Padding(
          padding: EdgeInsets.only(left: 8),
          child: Align(
              alignment: Alignment.centerLeft, child: _BikeProfileChip()),
        ),
        actions: [
          _FollowRouteMenu(active: route != null),
          const _MapPickerMenu(),
          IconButton(
            key: const Key('openTracksButton'),
            icon: const Icon(Icons.history),
            tooltip: 'Rides',
            onPressed: () => context.push('/tracks'),
          ),
          IconButton(
            key: const Key('openSensorsButton'),
            icon: const Icon(Icons.bluetooth),
            tooltip: 'Sensors',
            onPressed: () => context.push('/sensors'),
          ),
          const _MapLayersMenu(),
          IconButton(
            key: const Key('openSettingsButton'),
            icon: const Icon(Icons.settings_outlined),
            tooltip: 'Settings',
            onPressed: () => context.push('/settings'),
          ),
        ],
      ),
      body: Stack(
        children: [
          Positioned.fill(
            child: mapModelAsync.when(
              loading: () =>
                  const Center(child: CircularProgressIndicator()),
              error: (error, stack) =>
                  ErrorhelperWidget(error: error, stackTrace: stack),
              data: (loaded) {
                final model = loaded.model;
                _ensureInitialCenter(model, loaded.center);
                _watchManualMove(model);
                return MapsforgeView(
                  // Keyed on the model so swapping the active map (e.g. a
                  // GPS fix selects a more-local map) recreates the view
                  // instead of updating it — mapsforge's TileView throws
                  // "MapModel cannot be changed" if its model is swapped
                  // in place, which blanked the map.
                  key: ObjectKey(model),
                  mapModel: model,
                  children: [
                    // Below the track and location dot.
                    RadarOverlay(mapModel: model),
                    MarkerDatastoreOverlay(
                      mapModel: model,
                      datastore: _markers,
                      zoomlevelRange: kZoomRange,
                    ),
                  ],
                );
              },
            ),
          ),
          // The bike's stat tiles (see HomeOverlay; long-press one to
          // edit the layout), with the route/battery-test banners and
          // the recenter button below the top rows.
          Positioned.fill(
            child: HomeOverlay(
              // Clear of the system inset (Android nav bar, iPhone
              // home indicator).
              bottomInset: statsBottom,
              visibleSensors: visibleSensors,
              onTileTap: (tile) => switch (tile) {
                // A speed sensor's data lands in SPEED, which has no
                // tile of its own: tap it to reconnect the sensor.
                HomeTile.speed => canReconnectSpeed
                    ? () => _runReconnect(
                        () => ref
                            .read(sensorConnectionProvider.notifier)
                            .reconnectCsc(wantSpeed: true),
                        'speed')
                    : null,
                HomeTile.heartRate => () => _runReconnect(
                    () => ref
                        .read(sensorConnectionProvider.notifier)
                        .reconnectKind(SensorKind.heartRate),
                    'HR'),
                HomeTile.cadence => () => _runReconnect(
                    () => ref
                        .read(sensorConnectionProvider.notifier)
                        .reconnectCsc(wantSpeed: false),
                    'cadence'),
                HomeTile.power => () => _runReconnect(
                    () => ref
                        .read(sensorConnectionProvider.notifier)
                        .reconnectKind(SensorKind.power),
                    'power'),
                // The active bike's chains: swap, log a waxing.
                HomeTile.chain => () {
                    final bike = ref.read(bikeProfilesProvider).activeId;
                    if (bike != null) context.push('/bike-profiles/$bike/chains');
                  },
                // The phone's mount: set it up for the best gradient.
                HomeTile.grade => () {
                    final bike = ref.read(bikeProfilesProvider).activeId;
                    if (bike != null) context.push('/bike-profiles/$bike/mount');
                  },
                // The temperature's time, source and licence.
                HomeTile.temperature ||
                HomeTile.wind ||
                HomeTile.tempWind =>
                  () => unawaited(showWeatherInfo(context)),
                // The forecast along the route, stop by stop.
                HomeTile.routeWeather => () =>
                    unawaited(showRouteWeather(context)),
                // What the estimate is made of, the weights to change.
                HomeTile.estPower => () => unawaited(showPowerInfo(context)),
                _ => null,
              },
              belowTop: [
                // Follow-route navigation banner (only while following
                // a route).
                if (route != null)
                  Center(
                    child: _RouteBanner(
                      route: route,
                      progress: progress,
                      ghost: ghost,
                    ),
                  ),
                if (route != null && batteryTest != null)
                  const SizedBox(height: 6),
                if (batteryTest != null)
                  Center(
                    child: GestureDetector(
                      onTap: () => context.push('/battery-test'),
                      child: Container(
                        key: const Key('batteryTestBanner'),
                        padding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 7),
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: 0.62),
                          borderRadius: BorderRadius.circular(20),
                        ),
                        child: Text(
                          'BATTERY TEST · simulated ride · '
                          '${batteryTest.currentLevel == null ? '' : '${batteryTest.currentLevel} %'}',
                          style: Theme.of(context)
                              .textTheme
                              .labelLarge
                              ?.copyWith(color: Colors.orangeAccent),
                        ),
                      ),
                    ),
                  ),
                // Recenter button: shown once you've panned away
                // (follow paused). Tap to recentre on your location and
                // resume following.
                if (!_follow)
                  Align(
                    alignment: Alignment.centerRight,
                    child: Padding(
                      padding: const EdgeInsets.only(top: 6, right: 6),
                      child: FloatingActionButton.small(
                        heroTag: 'recenter',
                        tooltip: 'Recenter & follow',
                        onPressed: _recenter,
                        child: const Icon(Icons.my_location),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          // Required map-data credit (ODbL), below the stats: in the
          // iPhone's home-indicator strip, or just above Android's
          // navigation bar (see osmCreditLayout). The rain radar's credit
          // (CC BY), while it's on, on the same line to the left; on a
          // narrow phone its status is shortened, never the credit.
          // Open-Meteo's (CC BY) for weather without a credit of its own
          // beside it (the wind arrow at the dot, the TEMP/WIND tile) before
          // OSM's.
          // The rain forecast's time line, while it's open: just above the
          // credit line, over the bottom tiles (closed when a ride starts).
          if (forecastOpen)
            Positioned(
              left: 8,
              right: 8,
              bottom: bottomLayout.creditBottom + 20,
              child: const RadarForecastBar(),
            ),
          Positioned(
            left: 8,
            right: 8,
            bottom: bottomLayout.creditBottom,
            child: const Row(
              children: [
                Expanded(
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: RadarCredit(),
                  ),
                ),
                WeatherCredit(),
                SizedBox(width: 8),
                OsmAttribution(),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// App-bar menu to start/stop following a GPX route.
/// A marker datastore owned by the map screen for its whole lifetime.
///
/// The displayed [MapModel] disposes every registered marker datastore when it
/// is itself disposed — which happens each time the active map is swapped (the
/// user or auto-select picks a different region, or a download replaces it).
/// That would wrongly tear down the screen's shared markers (track, location,
/// route, ghost) and crash the next render with "used after disposed". So this
/// datastore swallows the model's swap-time disposal; the screen disposes it for
/// real via [disposeForReal] from its own `dispose()`.
class _ScreenMarkerDatastore extends DefaultMarkerDatastore {
  bool _allowDispose = false;

  /// Painted last, in this order, i.e. above everything else: the recorded
  /// track, then the location dot. The datastore otherwise paints in insertion
  /// order, and the route/ghost markers are re-added whenever they change —
  /// they'd end up over the long-lived track and dot.
  List<Marker> topMarkers = const [];

  @override
  Iterable<Marker> askRetrieveMarkersToPaint() {
    final all = super.askRetrieveMarkersToPaint();
    if (topMarkers.isEmpty) return all;
    return [
      ...all.where((m) => !topMarkers.contains(m)),
      ...topMarkers.where(all.contains),
    ];
  }

  @override
  void dispose() {
    if (_allowDispose && !disposed) super.dispose();
  }

  void disposeForReal() {
    _allowDispose = true;
    dispose();
  }
}

/// A small coloured chip in the app bar showing the active bike profile.
/// Tapping it opens a picker (also reachable without hardware buttons, e.g.
/// iOS) to explicitly choose a profile, or to manage them. Hidden when there
/// are no profiles yet (before the async load settles on a fresh install).
class _BikeProfileChip extends ConsumerWidget {
  const _BikeProfileChip();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final data = ref.watch(bikeProfilesProvider);
    final active = data.active;
    if (active == null) return const SizedBox.shrink();
    final color = Color(active.colorArgb);
    return InkWell(
      key: const Key('bikeProfileChip'),
      borderRadius: BorderRadius.circular(14),
      onTap: () => _pick(context, ref, data),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.20),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: color),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            BikeColorDot(colorArgb: active.colorArgb, radius: 4),
            const SizedBox(width: 6),
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 52),
              child: Text(
                active.name,
                overflow: TextOverflow.ellipsis,
                maxLines: 1,
                style: const TextStyle(fontSize: 13),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _pick(
      BuildContext context, WidgetRef ref, BikeProfilesState data) async {
    // The active bike's wheel sets, to switch wheels from here too.
    final log = ref.read(wheelLogProvider);
    String? resolve(String? id) => ProfilesDoc.resolve(data.aliases, id);
    final active = data.active;
    final chosen = await showBikeProfilePicker(
      context,
      profiles: data.profiles,
      currentId: data.activeId,
      wheelSets: active == null
          ? const []
          : log.setsOf(active.id, resolveBike: resolve),
      wheelsOnId: active == null
          ? null
          : wheelSetOnBike(log, active.id, resolveBike: resolve)?.id,
      onWheels: (s) {
        if (context.mounted) putWheelsOn(context, ref, s, active!.name);
      },
    );
    if (chosen == null) return;
    await ref.read(recordingProvider.notifier).setBikeProfile(chosen);
  }
}

/// Sentinel value for the "Automatic" entry of the map picker.
const String _kAutoMap = '__auto__';

/// App-bar menu to choose which installed map is displayed; only shown when
/// more than one map is installed. "Automatic" picks the map whose coverage
/// contains the current location.
class _MapPickerMenu extends ConsumerWidget {
  const _MapPickerMenu();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final installed = ref.watch(installedMapsProvider).value ?? const [];
    if (installed.length < 2) return const SizedBox.shrink();
    final selected = ref.watch(
      settingsProvider.select((s) => s.selectedMapFileName),
    );
    return PopupMenuButton<String>(
      key: const Key('mapPickerButton'),
      icon: const Icon(Icons.map_outlined),
      tooltip: 'Displayed map',
      onSelected: (v) => ref
          .read(settingsProvider.notifier)
          .setSelectedMap(v == _kAutoMap ? null : v),
      itemBuilder: (_) => [
        CheckedPopupMenuItem<String>(
          value: _kAutoMap,
          checked: selected == null,
          child: const Text('Automatic (by location)'),
        ),
        const PopupMenuDivider(),
        ...installed.map(
          (m) => CheckedPopupMenuItem<String>(
            value: m.fileName,
            checked: selected == m.fileName,
            child: Text(mapDisplayName(m.fileName)),
          ),
        ),
      ],
    );
  }
}

/// App-bar menu for what the map shows: the rain radar and the wind arrow on
/// top of it, and the installed maps ("Manage maps…"). The icon is filled
/// while either is on.
class _MapLayersMenu extends ConsumerWidget {
  const _MapLayersMenu();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final (radar, wind) = ref.watch(
        settingsProvider.select((s) => (s.radarOverlay, s.windArrow)));
    final forecastOpen = ref.watch(
        radarControllerProvider.select((s) => s.forecastMinutes != null));
    return PopupMenuButton<String>(
      key: const Key('mapLayersMenu'),
      icon: Icon(radar || wind ? Icons.layers : Icons.layers_outlined),
      tooltip: 'Map layers',
      onSelected: (value) => switch (value) {
        'radar' => ref.read(settingsProvider.notifier).setRadarOverlay(!radar),
        'forecast' => forecastOpen
            ? ref.read(radarControllerProvider.notifier).closeForecast()
            : ref.read(radarControllerProvider.notifier).openForecast(),
        'wind' => ref.read(settingsProvider.notifier).setWindArrow(!wind),
        _ => context.push('/maps'),
      },
      itemBuilder: (_) => [
        CheckedPopupMenuItem<String>(
          key: const Key('radarToggleItem'),
          value: 'radar',
          checked: radar,
          child: const Text('Rain radar'),
        ),
        // DWD's 2-hour forecast, on the radar.
        if (radar)
          CheckedPopupMenuItem<String>(
            key: const Key('radarForecastItem'),
            value: 'forecast',
            checked: forecastOpen,
            child: const Text('Rain forecast (2 h)'),
          ),
        CheckedPopupMenuItem<String>(
          key: const Key('windArrowToggleItem'),
          value: 'wind',
          checked: wind,
          child: const Text('Wind arrow'),
        ),
        const PopupMenuDivider(),
        const PopupMenuItem<String>(
          key: Key('manageMapsItem'),
          value: 'maps',
          child: _MenuRow(icon: Icons.layers_outlined, label: 'Manage maps…'),
        ),
      ],
    );
  }
}

class _FollowRouteMenu extends ConsumerWidget {
  const _FollowRouteMenu({required this.active});

  final bool active;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return PopupMenuButton<String>(
      key: const Key('followRouteMenu'),
      icon: Icon(active ? Icons.navigation : Icons.navigation_outlined),
      tooltip: 'Follow a route',
      onSelected: (value) => _onSelected(context, ref, value),
      itemBuilder: (context) => [
        const PopupMenuItem(
          key: Key('followSavedItem'),
          value: 'saved',
          child: _MenuRow(icon: Icons.bookmarks_outlined, label: 'Saved routes…'),
        ),
        const PopupMenuItem(
          key: Key('followImportItem'),
          value: 'import',
          child: _MenuRow(icon: Icons.file_open_outlined, label: 'Import GPX…'),
        ),
        const PopupMenuItem(
          key: Key('followDemoItem'),
          value: 'demo',
          child: _MenuRow(
            icon: Icons.route_outlined,
            label: 'Follow demo route',
          ),
        ),
        if (active)
          const PopupMenuItem(
            key: Key('followWeatherItem'),
            value: 'weather',
            child: _MenuRow(
              icon: Icons.cloud_outlined,
              label: 'Weather along the route',
            ),
          ),
        if (active)
          const PopupMenuItem(
            key: Key('followClearItem'),
            value: 'clear',
            child: _MenuRow(icon: Icons.close, label: 'Stop following'),
          ),
      ],
    );
  }

  Future<void> _onSelected(
    BuildContext context,
    WidgetRef ref,
    String value,
  ) async {
    final controller = ref.read(followRouteProvider.notifier);
    final messenger = ScaffoldMessenger.of(context);
    try {
      switch (value) {
        case 'saved':
          await context.push('/routes');
        case 'demo':
          await controller.loadDemo();
        case 'weather':
          await showRouteWeather(context);
        case 'import':
          await _importFlow(context, ref);
        case 'clear':
          controller.clear();
      }
    } on FormatException catch (e) {
      messenger.showSnackBar(
        SnackBar(content: Text('Invalid GPX: ${e.message}')),
      );
    } on Object catch (e) {
      messenger.showSnackBar(
        SnackBar(content: Text('Could not load route: $e')),
      );
    }
  }

  /// Lists the `.gpx` files in the routes folder and follows the chosen one.
  /// If the folder is empty, tells the user where to drop files.
  Future<void> _importFlow(BuildContext context, WidgetRef ref) async {
    final controller = ref.read(followRouteProvider.notifier);
    final files = await controller.importableRoutes();
    if (!context.mounted) return;

    if (files.isEmpty) {
      final folder = await controller.routesFolderPath();
      if (!context.mounted) return;
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('No routes found'),
          content: Text('Put .gpx files into:\n\n$folder\n\nthen try again.'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('OK'),
            ),
          ],
        ),
      );
      return;
    }

    final chosen = await showDialog<RouteFile>(
      context: context,
      builder: (ctx) => SimpleDialog(
        key: const Key('routeChooser'),
        title: const Text('Follow a route'),
        children: [
          for (final f in files)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, f),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Row(
                  children: [
                    const Icon(Icons.route_outlined, size: 20),
                    const SizedBox(width: 12),
                    Expanded(child: Text(f.name)),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
    if (chosen != null) await controller.followFile(chosen);
  }
}

class _MenuRow extends StatelessWidget {
  const _MenuRow({required this.icon, required this.label});

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [Icon(icon, size: 20), const SizedBox(width: 12), Text(label)],
    );
  }
}

/// Compact semi-transparent banner shown while following a route: name, remaining
/// distance and an off-route warning.
class _RouteBanner extends StatelessWidget {
  const _RouteBanner({
    required this.route,
    required this.progress,
    required this.ghost,
  });

  final FollowRoute route;
  final RouteProgress? progress;
  final GhostState? ghost;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final off = progress?.offRoute ?? false;
    final remaining = progress?.remainingMeters;
    return Container(
      key: const Key('routeBanner'),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
      decoration: BoxDecoration(
        color: (off ? const Color(0xFF7F1414) : Colors.black).withValues(
          alpha: 0.62,
        ),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            off ? Icons.warning_amber_rounded : Icons.navigation,
            size: 16,
            color: off ? Colors.orangeAccent : const Color(0xFF448AFF),
          ),
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              off ? 'OFF ROUTE · ${route.name}' : route.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelLarge?.copyWith(color: Colors.white),
            ),
          ),
          if (remaining != null) ...[
            const SizedBox(width: 10),
            Text(
              '${formatDistanceKm(remaining / 1000)} km left',
              style: theme.textTheme.labelLarge?.copyWith(
                color: Colors.white70,
              ),
            ),
          ],
          if (ghost != null) ...[
            const SizedBox(width: 10),
            _GhostDelta(ghost: ghost!),
          ],
        ],
      ),
    );
  }
}

/// "ghost" chip in the banner: how far ahead/behind the ghost rider you are.
class _GhostDelta extends StatelessWidget {
  const _GhostDelta({required this.ghost});

  final GhostState ghost;

  @override
  Widget build(BuildContext context) {
    final ahead = ghost.youAreAhead;
    final meters = ghost.deltaMeters.abs();
    final text = meters >= 1000
        ? '${(meters / 1000).toStringAsFixed(1)} km'
        : '${meters.round()} m';
    final color = ahead ? const Color(0xFF66BB6A) : const Color(0xFFEF5350);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Icon(Icons.circle, size: 11, color: Color(0xFFBDBDBD)), // ghost
        const SizedBox(width: 4),
        Text(
          '${ahead ? '+' : '−'}$text',
          style: Theme.of(context).textTheme.labelLarge?.copyWith(
            color: color,
            fontWeight: FontWeight.w600,
          ),
        ),
      ],
    );
  }
}
