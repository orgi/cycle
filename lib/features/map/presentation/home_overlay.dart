import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/metrics/elevation.dart';
import '../../../core/metrics/power_estimate.dart' show GradeSource;
import '../../../core/models/home_layout.dart';
import '../../../core/sensors/gatt.dart';
import '../../../core/sensors/sensor_service.dart';
import '../../../core/utils/format.dart';
import '../../../core/widgets/every_second.dart';
import '../../battery_test/application/battery_test_providers.dart';
import '../../chains/application/chain_providers.dart';
import '../../dashboard/application/ride_providers.dart';
import '../../motion/application/motion_providers.dart';
import '../../routing/application/follow_route_providers.dart';
import '../../routing/domain/follow_route.dart';
import '../../sensors/application/sensor_providers.dart';
import '../../settings/application/settings_providers.dart';
import '../../tracks/presentation/widgets/track_segments.dart';
import '../../power/application/power_providers.dart';
import '../../weather/application/weather_providers.dart';
import '../../weather/application/wind_providers.dart';
import '../../weather/presentation/route_weather_strip.dart';
import '../../weather/presentation/wind_arrow.dart';
import '../../../core/weather/wind.dart';
import '../application/home_layout_providers.dart';
import 'elevation_profile_strip.dart';
import 'time_stat.dart';

/// The home screen's tiles over the map, laid out as the active bike's
/// [HomeLayout] says: its top rows (then [belowTop], e.g. the route banner)
/// from the top, its bottom rows above [bottomInset].
///
/// Tap TIME to start or stop a ride; its icon shows where the ride stands.
///
/// Long-press a tile to edit the layout right here: drag a tile onto another
/// to swap them, onto a row's "+" to move it there, onto a "+ row" line for a
/// row of its own, or onto the bin to remove it; tap a tile to choose what it
/// shows. The last TIME stays ([HomeLayout.canRemove]).
class HomeOverlay extends ConsumerStatefulWidget {
  const HomeOverlay({
    super.key,
    required this.bottomInset,
    required this.visibleSensors,
    required this.onTileTap,
    this.belowTop = const [],
  });

  final double bottomInset;

  /// The sensors the active bike has: the others' tiles are hidden (they
  /// would only show "—").
  final Set<SensorKind> visibleSensors;

  /// A tile's tap action outside editing (reconnect its sensor), or null.
  /// Not asked for TIME, which starts and stops a ride.
  final VoidCallback? Function(HomeTile tile) onTileTap;
  final List<Widget> belowTop;

  @override
  ConsumerState<HomeOverlay> createState() => _HomeOverlayState();
}

class _HomeOverlayState extends ConsumerState<HomeOverlay> {
  static const _gap = 6.0;

  /// The tile being dragged, while one is.
  TilePos? _dragged;

  HomeLayout get _layout => ref.read(homeLayoutProvider);

  void _save(HomeLayout next) {
    if (next != _layout) saveHomeLayout(ref, next);
  }

  bool _shown(HomeTile t, bool editing, bool following) {
    if (editing) return true;
    return switch (t) {
      HomeTile.heartRate =>
        widget.visibleSensors.contains(SensorKind.heartRate),
      HomeTile.cadence =>
        widget.visibleSensors.contains(SensorKind.speedCadence),
      HomeTile.power => widget.visibleSensors.contains(SensorKind.power),
      HomeTile.routeProfile || HomeTile.routeWeather => following,
      _ => true,
    };
  }

  @override
  Widget build(BuildContext context) {
    final layout = ref.watch(homeLayoutProvider);
    final editing = ref.watch(homeLayoutEditingProvider);
    final following = ref.watch(followRouteProvider) != null;
    List<Widget> area(HomeArea a) {
      final rows = layout.rows(a);
      final out = <Widget>[];
      for (var r = 0; r <= rows.length; r++) {
        if (editing) {
          out.add(_NewRowTarget(
            key: Key('homeNewRow_${a.name}_$r'),
            onDrop: (from) => _save(layout.moveToNewRow(from, a, r)),
            onAdd: (tile) => _save(layout.addRow(a, r, tile)),
          ));
        }
        if (r == rows.length) break;
        final row = _row(layout, a, r, editing, following);
        if (row == null) continue;
        if (!editing && out.isNotEmpty) out.add(const SizedBox(height: _gap));
        out.add(row);
      }
      return out;
    }

    return PopScope(
      // Back while editing finishes editing.
      canPop: !editing,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) ref.read(homeLayoutEditingProvider.notifier).set(false);
      },
      child: Stack(
        children: [
          Positioned(
            top: 8,
            left: 8,
            right: 8,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                ...area(HomeArea.top),
                if (widget.belowTop.isNotEmpty) const SizedBox(height: _gap),
                ...widget.belowTop,
              ],
            ),
          ),
          Positioned(
            bottom: widget.bottomInset,
            left: 8,
            right: 8,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: area(HomeArea.bottom),
            ),
          ),
          if (_dragged case final from?)
            Center(
              child: _Bin(
                canDrop: layout.canRemove(from),
                onDrop: (from) => _save(_layout.remove(from)),
              ),
            ),
        ],
      ),
    );
  }

  /// One row; null when none of its tiles is shown. Each tile keeps the width
  /// it has in a full row of its own count (a bike without a power meter
  /// doesn't stretch HR and CAD), centred.
  Widget? _row(
      HomeLayout layout, HomeArea a, int r, bool editing, bool following) {
    final tiles = layout.rows(a)[r];
    final shown = [
      for (var i = 0; i < tiles.length; i++)
        if (_shown(tiles[i], editing, following)) i,
    ];
    if (shown.isEmpty) return null;
    if (tiles.first.wide) return _tile(layout, TilePos(a, r, 0), editing);
    final room = editing && tiles.length < HomeLayout.maxPerRow;
    return LayoutBuilder(builder: (context, c) {
      const addWidth = 40.0;
      final free = c.maxWidth - (room ? addWidth + _gap : 0);
      // Never negative: Android lays out the first frame in a zero-size
      // window, and a negative width is an invalid constraint.
      final slot =
          math.max(0.0, (free - _gap * (tiles.length - 1)) / tiles.length);
      return Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          for (final (k, i) in shown.indexed) ...[
            if (k > 0) const SizedBox(width: _gap),
            SizedBox(
                width: slot, child: _tile(layout, TilePos(a, r, i), editing)),
          ],
          if (room) ...[
            const SizedBox(width: _gap),
            SizedBox(
              width: addWidth,
              child: _RowEndTarget(
                key: Key('homeRowAdd_${a.name}_$r'),
                canDrop: (from) => layout.canMoveToRowEnd(from, a, r),
                onDrop: (from) => _save(layout.moveToRowEnd(from, a, r)),
                onAdd: (tile) => _save(layout.addToRow(a, r, tile)),
              ),
            ),
          ],
        ],
      );
    });
  }

  Widget _tile(HomeLayout layout, TilePos pos, bool editing) {
    final tile = layout.at(pos);
    final key = Key('homeTile_${pos.area.name}_${pos.row}_${pos.index}');
    if (!editing) {
      return HomeTileView(
        key: key,
        tile: tile,
        onTap: tile == HomeTile.time
            ? () => ref.read(recordingProvider.notifier).toggle()
            : widget.onTileTap(tile),
        onLongPress: () {
          HapticFeedback.mediumImpact();
          ref.read(homeLayoutEditingProvider.notifier).set(true);
        },
      );
    }
    return DragTarget<TilePos>(
      onWillAcceptWithDetails: (d) => layout.canSwap(d.data, pos),
      onAcceptWithDetails: (d) => _save(layout.swap(d.data, pos)),
      builder: (context, candidates, _) => LayoutBuilder(
        builder: (context, c) {
          final view = _Editable(
            hovered: candidates.isNotEmpty,
            child: HomeTileView(tile: tile),
          );
          return Draggable<TilePos>(
            data: pos,
            onDragStarted: () => setState(() => _dragged = pos),
            onDragEnd: (_) => setState(() => _dragged = null),
            feedback: Material(
              type: MaterialType.transparency,
              child: SizedBox(
                width: c.maxWidth,
                child: Opacity(opacity: 0.85, child: view),
              ),
            ),
            childWhenDragging: Opacity(opacity: 0.3, child: view),
            child: GestureDetector(
              key: key,
              behavior: HitTestBehavior.opaque,
              onTap: () async {
                if (!layout.canRemove(pos)) {
                  ScaffoldMessenger.of(context)
                    ..hideCurrentSnackBar()
                    ..showSnackBar(const SnackBar(
                      key: Key('homeTimeStays'),
                      content: Text('TIME starts and stops a ride, so it '
                          'stays on the screen. Drag it to move it.'),
                    ));
                  return;
                }
                final pick = await showHomeTilePicker(context,
                    current: tile, allowWide: true);
                if (pick == null) return;
                _save(pick.remove
                    ? _layout.remove(pos)
                    : _layout.replace(pos, pick.tile!));
              },
              child: view,
            ),
          );
        },
      ),
    );
  }
}

/// A tile in edit mode: outlined, with a move handle.
class _Editable extends StatelessWidget {
  const _Editable({required this.child, this.hovered = false});

  final Widget child;
  final bool hovered;

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    return Stack(
      // The tile keeps its slot's full width, as outside editing.
      fit: StackFit.passthrough,
      children: [
        Container(
          foregroundDecoration: BoxDecoration(
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: hovered ? accent : Colors.white38,
              width: hovered ? 2 : 1,
            ),
          ),
          child: child,
        ),
        const Positioned(
          top: 3,
          right: 4,
          child: Icon(Icons.open_with, size: 14, color: Colors.white54),
        ),
      ],
    );
  }
}

/// The "+" at the end of a row with room: drop a tile to move it there, tap
/// to add one.
class _RowEndTarget extends StatelessWidget {
  const _RowEndTarget({
    super.key,
    required this.canDrop,
    required this.onDrop,
    required this.onAdd,
  });

  final bool Function(TilePos from) canDrop;
  final void Function(TilePos from) onDrop;
  final void Function(HomeTile tile) onAdd;

  @override
  Widget build(BuildContext context) {
    return DragTarget<TilePos>(
      onWillAcceptWithDetails: (d) => canDrop(d.data),
      onAcceptWithDetails: (d) => onDrop(d.data),
      builder: (context, candidates, _) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () async {
          final pick = await showHomeTilePicker(context, allowWide: false);
          if (pick?.tile != null) onAdd(pick!.tile!);
        },
        child: Container(
          height: 52,
          decoration: BoxDecoration(
            color: Colors.black.withValues(alpha: 0.4),
            borderRadius: BorderRadius.circular(10),
            border: Border.all(
              color: candidates.isNotEmpty
                  ? Theme.of(context).colorScheme.primary
                  : Colors.white24,
              width: candidates.isNotEmpty ? 2 : 1,
            ),
          ),
          child: const Icon(Icons.add, color: Colors.white70),
        ),
      ),
    );
  }
}

/// The "+ row" line above, between and below the rows: drop a tile to give
/// it a row of its own there, tap to add a new row.
class _NewRowTarget extends StatelessWidget {
  const _NewRowTarget({
    super.key,
    required this.onDrop,
    required this.onAdd,
  });

  final void Function(TilePos from) onDrop;
  final void Function(HomeTile tile) onAdd;

  @override
  Widget build(BuildContext context) {
    return DragTarget<TilePos>(
      onAcceptWithDetails: (d) => onDrop(d.data),
      builder: (context, candidates, _) {
        final color = candidates.isNotEmpty
            ? Theme.of(context).colorScheme.primary
            : Colors.white54;
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () async {
            final pick = await showHomeTilePicker(context, allowWide: true);
            if (pick?.tile != null) onAdd(pick!.tile!);
          },
          child: SizedBox(
            height: 26,
            child: Row(
              children: [
                Expanded(child: Divider(color: color)),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 1),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.6),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Text('+ row',
                      style: TextStyle(color: color, fontSize: 12)),
                ),
                Expanded(child: Divider(color: color)),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// Shown while a tile is dragged: drop it here to remove it — unless it
/// can't go (the last TIME), which the bin says.
class _Bin extends StatelessWidget {
  const _Bin({required this.canDrop, required this.onDrop});

  final bool canDrop;
  final void Function(TilePos from) onDrop;

  @override
  Widget build(BuildContext context) {
    return DragTarget<TilePos>(
      key: const Key('homeBin'),
      onWillAcceptWithDetails: (_) => canDrop,
      onAcceptWithDetails: (d) => onDrop(d.data),
      builder: (context, candidates, _) {
        final hot = candidates.isNotEmpty;
        return Container(
          width: 88,
          height: 88,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: (hot ? Colors.redAccent : Colors.black)
                .withValues(alpha: hot ? 0.85 : 0.6),
            border: Border.all(color: Colors.white38),
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(canDrop ? Icons.delete_outline : Icons.block,
                  color: canDrop ? Colors.white : Colors.white54, size: 30),
              Text(canDrop ? 'Remove' : 'TIME stays',
                  style: const TextStyle(color: Colors.white70, fontSize: 11)),
            ],
          ),
        );
      },
    );
  }
}

/// The rider's choice in [showHomeTilePicker]: a tile, or (for an existing
/// one) to remove it.
typedef HomeTilePick = ({HomeTile? tile, bool remove});

/// Lets the rider choose what a tile shows. [current] (an existing tile)
/// adds "Remove"; without [allowWide] the elevation profiles (which need a
/// row of their own) aren't offered.
Future<HomeTilePick?> showHomeTilePicker(
  BuildContext context, {
  HomeTile? current,
  required bool allowWide,
}) =>
    showModalBottomSheet<HomeTilePick>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: ConstrainedBox(
          constraints:
              BoxConstraints(maxHeight: MediaQuery.of(ctx).size.height * 0.75),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final t in HomeTile.values)
                  if (allowWide || !t.wide)
                    ListTile(
                      key: Key('homeTileOption_${t.id}'),
                      leading: Icon(_icon(t)),
                      title: Text(t.title),
                      subtitle: Text(t.description),
                      selected: t == current,
                      onTap: () => Navigator.pop(ctx, (tile: t, remove: false)),
                    ),
                if (current != null) ...[
                  const Divider(),
                  ListTile(
                    key: const Key('homeTileRemove'),
                    leading: const Icon(Icons.delete_outline),
                    title: const Text('Remove this tile'),
                    onTap: () => Navigator.pop(ctx, (tile: null, remove: true)),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );

IconData _icon(HomeTile t) => switch (t) {
      HomeTile.speed => Icons.speed,
      HomeTile.time => Icons.timer_outlined,
      HomeTile.distance => Icons.straighten,
      HomeTile.avgSpeed => Icons.av_timer,
      HomeTile.maxSpeed => Icons.trending_up,
      HomeTile.avgMaxSpeed => Icons.query_stats,
      HomeTile.elevation => Icons.terrain,
      HomeTile.climb => Icons.north_east,
      HomeTile.grade => Icons.signal_cellular_4_bar,
      HomeTile.heartRate => Icons.favorite_border,
      HomeTile.cadence => Icons.autorenew,
      HomeTile.power => Icons.bolt,
      HomeTile.estPower => Icons.bolt_outlined,
      HomeTile.chain => Icons.link,
      HomeTile.temperature => Icons.thermostat,
      HomeTile.wind => Icons.air,
      HomeTile.tempWind => Icons.wb_sunny_outlined,
      HomeTile.rideProfile => Icons.area_chart_outlined,
      HomeTile.routeProfile => Icons.landscape_outlined,
      HomeTile.routeWeather => Icons.cloud_outlined,
    };

/// The gradient the home screen shows, in whole percent, and where it comes
/// from: the phone's motion sensors' in a calibrated mount, else on a
/// followed route with heights the route's (no GPS noise, no lag), else the
/// GPS's. One place, so the GRADE tile and the RIDE profile always agree.
(int?, GradeSource?) _watchGrade(WidgetRef ref) {
  final motion = ref
      .watch(motionTrackingProvider.select((r) => r?.shownGradePercent));
  final route = ref.watch(routeGradeProvider);
  final gps = ref.watch(rideMetricsProvider.select((m) => m.gradePercent));
  if (motion != null) return (motion, GradeSource.motion);
  if (route != null) return (route, GradeSource.route);
  return (gps, gps == null ? null : GradeSource.gps);
}

/// What one home-screen tile shows, live. Each watches only what it needs.
class HomeTileView extends ConsumerWidget {
  const HomeTileView({
    super.key,
    required this.tile,
    this.onTap,
    this.onLongPress,
  });

  final HomeTile tile;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final units = ref.watch(settingsProvider.select((s) => s.units));
    final speedUnit = units.speedLabel;
    MapStat stat(String value, String unit,
            {Key? key,
            String? label,
            String? detail,
            Color? detailColor,
            Widget? detailLeading,
            bool emphasized = false,
            Color? valueColor,
            Widget? trailing}) =>
        MapStat(
          key: key,
          label: label ?? tile.label,
          detail: detail,
          detailColor: detailColor,
          detailLeading: detailLeading,
          value: value,
          unit: unit,
          emphasized: emphasized,
          valueColor: valueColor,
          trailing: trailing,
          onTap: onTap,
          onLongPress: onLongPress,
        );
    int? sensorValue(num? Function(SensorSnapshot s) pick) =>
        ref.watch(sensorSnapshotProvider
            .select((s) => s.value == null ? null : pick(s.value!)?.round()));
    String elevation(double meters) => formatElevation(meters, units);

    switch (tile) {
      case HomeTile.speed:
        final (kmh, fromSensor) = ref.watch(rideMetricsProvider
            .select((m) => (m.currentSpeedKmh, m.speedFromSensor)));
        return stat(formatSpeed(kmh, units), speedUnit,
            emphasized: true,
            // Green when the speed comes from the BLE wheel sensor
            // (accurate); default accent when it's GPS.
            valueColor: fromSensor ? const Color(0xFF4CD964) : null);
      case HomeTile.time:
        final (elapsed, paused) =
            ref.watch(rideMetricsProvider.select((m) => (m.elapsed, m.paused)));
        final recording = ref.watch(recordingProvider);
        final testStart =
            ref.watch(batteryTestProvider.select((t) => t?.startedAt));
        return EverySecond(builder: (context) {
          // Auto-paused (below the threshold): flagged in amber; the time is
          // frozen while paused. During a battery test: the test's running
          // time — which needs its own 1 s tick: the simulated ride's
          // constant speed never changes the metrics, so nothing else
          // rebuilds this.
          final t = timeStat(
            rideElapsed: elapsed,
            recording: recording,
            paused: paused,
            batteryTestStartedAt: testStart,
            now: DateTime.now(),
          );
          return stat(t.value, '',
              key: const Key('rideTimeTile'),
              label: t.label,
              valueColor: t.amber ? _pausedColor : null,
              trailing: t.state == null ? null : RideActionIcon(t.state!));
        });
      case HomeTile.distance:
        final km = ref.watch(rideMetricsProvider.select((m) => m.distanceKm));
        return stat(formatDistance(km, units), units.distanceLabel);
      case HomeTile.avgSpeed:
        final kmh = ref.watch(rideMetricsProvider.select((m) => m.avgSpeedKmh));
        return stat(formatSpeed(kmh, units), speedUnit);
      case HomeTile.maxSpeed:
        final kmh = ref.watch(rideMetricsProvider.select((m) => m.maxSpeedKmh));
        return stat(formatSpeed(kmh, units), speedUnit);
      case HomeTile.avgMaxSpeed:
        // Like CHAIN: AVG big, as on its own tile; MAX small on the label
        // line.
        final (avg, max) = ref.watch(rideMetricsProvider
            .select((m) => (m.avgSpeedKmh, m.maxSpeedKmh)));
        return stat(formatSpeed(avg, units), speedUnit,
            key: const Key('avgMaxTile'),
            label: 'AVG',
            detail: 'MAX ${formatSpeed(max, units)}');
      case HomeTile.elevation:
        final m =
            ref.watch(rideMetricsProvider.select((m) => m.elevationMeters));
        return stat(m == null ? '—' : elevation(m), units.elevationLabel);
      case HomeTile.climb:
        final m = ref.watch(rideMetricsProvider.select((m) => m.climbMeters));
        return stat(elevation(m), units.elevationLabel);
      case HomeTile.grade:
        // Where it comes from small on the label line: the phone's is right
        // at once, the GPS's lags and needs a ride.
        final (grade, source) = _watchGrade(ref);
        return stat(grade == null ? '—' : '$grade', grade == null ? '' : '%',
            key: const Key('gradeTile'),
            detail: switch (source) {
              GradeSource.motion => 'phone',
              GradeSource.route => 'route',
              GradeSource.gps => 'GPS',
              null => null,
            });
      case HomeTile.heartRate:
        final v = sensorValue((s) => s.heartRate);
        return stat(v?.toString() ?? '—', 'bpm');
      case HomeTile.cadence:
        final v = sensorValue((s) => s.cadenceRpm);
        return stat(v?.toString() ?? '—', 'rpm');
      case HomeTile.power:
        final v = sensorValue((s) => s.power);
        return stat(v?.toString() ?? '—', 'W');
      case HomeTile.estPower:
        // A power meter's reading while there is one; else the estimate,
        // to 5 W — it's rough, and whole watts would flicker.
        final metered = sensorValue((s) => s.power);
        if (metered != null) {
          return stat('$metered', 'W',
              key: const Key('estPowerTile'), detail: 'meter');
        }
        final w = ref.watch(livePowerProvider
            .select((e) => e == null ? null : (e.watts / 5).round() * 5));
        return stat(w == null ? '—' : '$w', w == null ? '' : 'W',
            key: const Key('estPowerTile'), detail: 'est.');
      case HomeTile.chain:
        // Since waxing (big, with a drop), Σ in total (small, on the label
        // line); red once the chain's check is due.
        final v = ref.watch(activeChainTileProvider);
        String whole(double m) =>
            distanceInUnits(m / 1000, units).round().toString();
        return stat(
          v == null ? '—' : whole(v.sinceWaxMeters),
          v == null ? '' : units.distanceLabel,
          key: const Key('chainTile'),
          detail: v == null ? null : 'Σ ${whole(v.totalMeters)}',
          valueColor: v != null && v.checkDue ? _dueColor : null,
          trailing: v == null
              ? null
              : const Icon(Icons.water_drop_outlined,
                  size: 14, color: Colors.white38),
        );
      case HomeTile.temperature:
        // A weather model's value for the rider's area; the source's credit
        // (CC BY: next to the data) on the label line.
        final c = ref.watch(
            currentWeatherProvider.select((w) => w.current?.temperatureC));
        return stat(
          c == null ? '—' : formatTemperature(c, units),
          c == null ? '' : units.temperatureLabel,
          key: const Key('temperatureTile'),
          detail: 'Open-Meteo',
        );
      case HomeTile.wind:
        // The wind where the rider is, coloured by how much of it is into
        // the face or from behind (windColor); the arrow where it blows, the
        // direction of travel up. Standing still (no direction): where it
        // comes from, in compass words.
        final wind = ref.watch(currentWeatherProvider.select((w) {
          final c = w.current;
          return c?.windKmh == null || c?.windFromDegrees == null
              ? null
              : (c!.windKmh!, c.windFromDegrees!);
        }));
        final heading = ref.watch(travelHeadingProvider);
        if (wind == null) {
          return stat('—', '', key: const Key('windTile'), detail: 'Open-Meteo');
        }
        final (kmh, from) = wind;
        final color = windColor(
            heading == null ? null : headwindPart(kmh, from, heading));
        return stat(
          speedInUnits(kmh, units).round().toString(),
          speedUnit,
          key: const Key('windTile'),
          detail: 'Open-Meteo',
          valueColor: color,
          trailing: heading == null
              ? Text(compassName(from),
                  key: const Key('windFrom'),
                  style: const TextStyle(fontSize: 13, color: kCalmWindColor))
              : WindArrow(
                  key: const Key('windArrow'),
                  degrees: windArrowDegrees(from, heading),
                  color: color),
        );
      case HomeTile.tempWind:
        // Like CHAIN: the temperature big; the wind small on the label line,
        // as the WIND tile shows it (coloured by its head- or tailwind, the
        // arrow where it blows; standing still, where it comes from). The
        // label line has no room for the credit, so it's on the map's credit
        // line (WeatherCredit).
        final (c, wind) = ref.watch(currentWeatherProvider.select((w) {
          final c = w.current;
          return (
            c?.temperatureC,
            c?.windKmh == null || c?.windFromDegrees == null
                ? null
                : (c!.windKmh!, c.windFromDegrees!),
          );
        }));
        final heading = ref.watch(travelHeadingProvider);
        String? windText;
        Color? windTint;
        Widget? windArrow;
        if (wind != null) {
          final (kmh, from) = wind;
          final speed = '${speedInUnits(kmh, units).round()} $speedUnit';
          if (heading == null) {
            windText = '${compassName(from)} $speed';
          } else {
            windTint = windColor(headwindPart(kmh, from, heading));
            windText = speed;
            windArrow = WindArrow(
                key: const Key('tempWindArrow'),
                degrees: windArrowDegrees(from, heading),
                color: windTint,
                size: 15);
          }
        }
        return stat(
          c == null ? '—' : formatTemperature(c, units),
          c == null ? '' : units.temperatureLabel,
          key: const Key('tempWindTile'),
          label: 'TEMP',
          detail: windText,
          detailColor: windTint,
          detailLeading: windArrow,
        );
      case HomeTile.rideProfile:
        // The ride's profile in its speed colours, with the height here, the
        // climb so far and the gradient on top: ELEV, CLIMB and GRADE in one
        // tile. The height shows before a ride too.
        final (grade, _) = _watchGrade(ref);
        final (profile, climb, height) = ref.watch(rideMetricsProvider.select(
            (m) => (m.elevationProfile, m.climbMeters, m.elevationMeters)));
        final unit = units.elevationLabel;
        return _gestures(ElevationProfileStrip(
          label: tile.label,
          profile: profile,
          stats: [
            ProfileStat('ELEV', height == null ? '—' : elevation(height),
                height == null ? '' : unit,
                key: const Key('rideProfileElev')),
            ProfileStat('CLIMB', elevation(climb), unit,
                key: const Key('rideProfileClimb')),
            ProfileStat('GRADE', grade == null ? '—' : '$grade',
                grade == null ? '' : '%',
                key: const Key('rideProfileGrade')),
          ],
          speedBands: _speedBands(profile),
          markerMeters:
              profile.isEmpty ? null : profile.points.last.distanceMeters,
          message: profile.isEmpty ? 'Starts with the ride' : null,
          lowLabel: profile.isEmpty ? null : elevation(profile.minElevation),
          highLabel: profile.isEmpty ? null : elevation(profile.maxElevation),
        ));
      case HomeTile.routeProfile:
        final route = ref.watch(followRouteProvider);
        final progress = ref.watch(routeProgressProvider);
        if (route == null || !route.hasElevation) {
          return _gestures(ElevationProfileStrip(
            label: tile.label,
            profile: const ElevationProfile.empty(),
            message: route == null
                ? 'Shown while following a route'
                : 'This route has no heights',
          ));
        }
        // The climb and distance still to go, and the road's gradient here
        // from the route's own heights (none off the route).
        final traveled = progress?.traveledMeters;
        final profile = _chartProfile(route);
        final ahead = route.climbRemainingMeters(traveled ?? 0);
        final left = progress?.remainingMeters ?? route.totalMeters;
        final grade = ref.watch(routeGradeProvider);
        return _gestures(ElevationProfileStrip(
          label: tile.label,
          profile: profile,
          totalMeters: route.totalMeters,
          markerMeters: traveled,
          stats: [
            ProfileStat(
                'TO GO', '↑ ${elevation(ahead)}', units.elevationLabel,
                key: const Key('routeProfileClimb')),
            ProfileStat('', formatDistance(left / 1000, units),
                units.distanceLabel,
                key: const Key('routeProfileLeft')),
            ProfileStat('GRADE', grade == null ? '—' : '$grade',
                grade == null ? '' : '%',
                key: const Key('routeProfileGrade')),
          ],
          lowLabel: elevation(profile.minElevation),
          highLabel: elevation(profile.maxElevation),
        ));
      case HomeTile.routeWeather:
        // The forecast where the rider will be along the route.
        final following = ref.watch(followRouteProvider) != null;
        return _gestures(
            RouteWeatherStrip(label: tile.label, following: following));
    }
  }

  Widget _gestures(Widget child) => onLongPress == null && onTap == null
      ? child
      : GestureDetector(onTap: onTap, onLongPress: onLongPress, child: child);
}

/// Auto-paused: the PAUSED time.
const _pausedColor = Color(0xFFFFC107);

/// The CHAIN tile's value once the chain's check is due.
const _dueColor = Color(0xFFFF6B6B);

/// The TIME box's icon: what a tap does, like a button's — a green triangle
/// (start) while stopped, a red square (stop) during a ride. Auto-paused too:
/// a tap stops the ride (it resumes by itself on moving), and the amber PAUSED
/// already says it's paused. Keyed by the ride's state for tests.
class RideActionIcon extends StatelessWidget {
  const RideActionIcon(this.state, {super.key});

  final RideState state;

  @override
  Widget build(BuildContext context) {
    final (icon, color, label) = switch (state) {
      RideState.stopped =>
        (Icons.play_arrow, const Color(0xFF4CD964), 'Start ride'),
      RideState.recording ||
      RideState.paused =>
        (Icons.stop, const Color(0xFFFF453A), 'Stop ride'),
    };
    return Icon(icon,
        key: Key('rideState_${state.name}'),
        size: 24,
        color: color,
        semanticLabel: label);
  }
}

/// A ride's profile's speed colours, worked out once per profile (a new one
/// comes with every fix; up to 400 points).
final _speedBandsOf = Expando<List<SpeedBand>>();
List<SpeedBand> _speedBands(ElevationProfile profile) =>
    _speedBandsOf[profile] ??= profileSpeedBands(profile);

/// A route's profile, thinned once for the chart (a route can have
/// thousands of points; the chart is a phone's width).
final _chartProfiles = Expando<ElevationProfile>();
ElevationProfile _chartProfile(FollowRoute route) =>
    _chartProfiles[route] ??= route.elevationProfile.thinned(400);

/// A compact, semi-transparent live stat drawn over the map. Fills the width
/// it is given.
class MapStat extends StatelessWidget {
  const MapStat({
    super.key,
    required this.label,
    required this.value,
    required this.unit,
    this.detail,
    this.detailColor,
    this.detailLeading,
    this.emphasized = false,
    this.valueColor,
    this.trailing,
    this.onTap,
    this.onLongPress,
  });

  final String label;
  final String value;
  final String unit;

  /// A second, small value at the right of the label line (CHAIN's total,
  /// AVG/MAX's top speed, TEMP/WIND's wind).
  final String? detail;

  /// The [detail]'s colour (the wind's side), else the label's.
  final Color? detailColor;

  /// Before the [detail] (TEMP/WIND's wind arrow).
  final Widget? detailLeading;
  final bool emphasized;

  /// Shown after the value (TIME's start/stop icon).
  final Widget? trailing;

  /// Overrides the value colour (e.g. to show the speed source). Falls back to
  /// the emphasized/normal default.
  final Color? valueColor;

  /// Optional tap handler (TIME → start/stop, a sensor tile → quick manual
  /// reconnect).
  final VoidCallback? onTap;

  /// Long-press: edit the home screen's layout.
  final VoidCallback? onLongPress;

  /// The least a [detail] keeps of the label line.
  static const _minDetail = 30.0;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final valueStyle = (emphasized
            ? theme.textTheme.headlineMedium
            : theme.textTheme.headlineSmall)
        ?.copyWith(
      fontWeight: FontWeight.w600,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    // The value line's and the label line's heights at full size, measured
    // as a Text lays them out: a line scaled down to fit (a narrow phone, a
    // long label or detail) keeps its height, so the tile stays as tall as
    // the others in its row.
    final scaler = MediaQuery.textScalerOf(context);
    double heightOf(TextStyle? style) {
      final painter = TextPainter(
          text: TextSpan(text: '0', style: style),
          textScaler: scaler,
          textDirection: TextDirection.ltr)
        ..layout();
      final h = painter.height;
      painter.dispose();
      return h;
    }

    final lineHeight = heightOf(valueStyle);
    final labelLineHeight = heightOf(theme.textTheme.labelMedium);
    final tile = Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // The label scales down rather than overflow (AVG/MAX on a narrow
          // phone, or with large system text), leaving the detail some room.
          LayoutBuilder(
            builder: (context, c) => ConstrainedBox(
              constraints: BoxConstraints(minHeight: labelLineHeight),
              child: Row(
              mainAxisSize:
                  detail == null ? MainAxisSize.min : MainAxisSize.max,
              children: [
                ConstrainedBox(
                  constraints: BoxConstraints(
                      maxWidth: math.max(0.0,
                          c.maxWidth - (detail == null ? 0 : 6 + _minDetail))),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Text(
                      label,
                      maxLines: 1,
                      style: theme.textTheme.labelMedium?.copyWith(
                        color: Colors.white60,
                        letterSpacing: 1.1,
                      ),
                    ),
                  ),
                ),
                if (detail != null) ...[
                  const SizedBox(width: 6),
                  // Smaller on a narrow tile, never cut: a cut number would
                  // be wrong (CHAIN's Σ), and TEMP's credit must stay
                  // readable.
                  Expanded(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerRight,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (detailLeading != null) ...[
                            detailLeading!,
                            const SizedBox(width: 2),
                          ],
                          Text(
                            detail!,
                            key: const Key('mapStatDetail'),
                            maxLines: 1,
                            style: theme.textTheme.labelMedium?.copyWith(
                              color: detailColor ?? Colors.white60,
                              fontFeatures: const [
                                FontFeature.tabularFigures()
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ],
            ),
            ),
          ),
          ConstrainedBox(
            constraints: BoxConstraints(minHeight: lineHeight),
            child: Align(
              alignment: Alignment.centerLeft,
              child: FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.baseline,
                  textBaseline: TextBaseline.alphabetic,
                  children: [
                    Text(
                      value,
                      style: valueStyle?.copyWith(
                          color: valueColor ??
                              (emphasized
                                  ? theme.colorScheme.primary
                                  : Colors.white)),
                    ),
                    if (unit.isNotEmpty) ...[
                      const SizedBox(width: 3),
                      Text(
                        unit,
                        style: theme.textTheme.bodySmall
                            ?.copyWith(color: Colors.white38),
                      ),
                    ],
                    if (trailing != null) ...[
                      const SizedBox(width: 4),
                      trailing!,
                    ],
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
    if (onTap == null && onLongPress == null) return tile;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        onLongPress: onLongPress,
        borderRadius: BorderRadius.circular(10),
        child: tile,
      ),
    );
  }
}
