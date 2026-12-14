import 'package:material_ui/material_ui.dart';
import 'package:go_router/go_router.dart';

import '../../../../core/models/bike_profile.dart';
import '../../../../core/models/wheel_log.dart';
import 'bike_color_dot.dart';

/// Shows a bottom sheet to pick a bike profile from [profiles] (a checkmark
/// marks [currentId]), with a trailing "Manage bike profiles" entry.
///
/// Returns the chosen profile's id, or `null` if dismissed without picking —
/// including when "Manage" was tapped, since that navigates to
/// `/bike-profiles` itself rather than returning a value. Shared by the home
/// screen's app-bar chip and the per-ride picker on the ride-detail screen so
/// both stay in sync.
///
/// With [wheelSets] (the home chip: the active bike's) the sheet also lists
/// them to switch wheels with one tap ([wheelsOnId] = the set on the bike,
/// checked); a tap calls [onWheels] and returns null.
Future<String?> showBikeProfilePicker(
  BuildContext context, {
  required List<BikeProfile> profiles,
  required String? currentId,
  List<WheelSet> wheelSets = const [],
  String? wheelsOnId,
  void Function(WheelSet set)? onWheels,
}) async {
  const manageSentinel = '__manage__';
  const wheelsPrefix = '__wheels__:';
  final chosen = await showModalBottomSheet<String>(
    context: context,
    builder: (ctx) => SafeArea(
      // Scrolls once the bikes and wheel sets are taller than the sheet.
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final p in profiles)
              ListTile(
                key: Key('bikeProfileOption_${p.id}'),
                leading: BikeColorDot(colorArgb: p.colorArgb, radius: 10),
                title: Text(p.name),
                trailing: p.id == currentId ? const Icon(Icons.check) : null,
                onTap: () => Navigator.pop(ctx, p.id),
              ),
            if (wheelSets.isNotEmpty && onWheels != null) ...[
              const Divider(height: 1),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 2),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: Text(
                    'Wheels',
                    style: Theme.of(ctx).textTheme.labelMedium,
                  ),
                ),
              ),
              for (final s in wheelSets)
                ListTile(
                  key: Key('wheelSetOption_${s.id}'),
                  leading: const Icon(Icons.trip_origin),
                  title: Text(s.name),
                  subtitle: s.tyre == null ? null : Text(s.tyre!.label),
                  trailing: s.id == wheelsOnId ? const Icon(Icons.check) : null,
                  onTap: () => Navigator.pop(ctx, '$wheelsPrefix${s.id}'),
                ),
            ],
            const Divider(height: 1),
            ListTile(
              key: const Key('manageBikeProfilesTile'),
              leading: const Icon(Icons.settings_outlined),
              title: const Text('Manage bike profiles'),
              onTap: () => Navigator.pop(ctx, manageSentinel),
            ),
          ],
        ),
      ),
    ),
  );
  if (chosen == manageSentinel) {
    if (context.mounted) context.push('/bike-profiles');
    return null;
  }
  if (chosen != null && chosen.startsWith(wheelsPrefix)) {
    final id = chosen.substring(wheelsPrefix.length);
    final set = wheelSets.where((s) => s.id == id).firstOrNull;
    if (set != null && id != wheelsOnId) onWheels?.call(set);
    return null;
  }
  return chosen;
}
