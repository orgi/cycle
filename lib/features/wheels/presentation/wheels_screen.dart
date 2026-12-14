import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/metrics/wheel_sets.dart';
import '../../../core/models/bike_settings.dart';
import '../../../core/models/bike_tyre.dart';
import '../../../core/models/wheel_log.dart';
import '../../../core/services/settings/app_settings.dart';
import '../../../core/sync/profile_sync.dart';
import '../../../core/utils/format.dart';
import '../../chains/presentation/chains_screen.dart' show pickWhen;
import '../../power/presentation/power_dialogs.dart' show formatWeight;
import '../../settings/application/bike_profile_providers.dart';
import '../../settings/application/settings_providers.dart';
import '../../settings/presentation/widgets/settings_header.dart';
import '../application/wheel_providers.dart';

const double _kgPerLb = 0.45359237;

/// A bike's wheel sets (e.g. summer wheels and winter wheels with spikes):
/// each with its tyres, wheel size and extra weight, which one is on the
/// bike, how far each has gone, and the log of switches.
/// `/bike-profiles/:id/wheels`.
class WheelsScreen extends ConsumerWidget {
  const WheelsScreen({super.key, required this.bikeId});

  final String bikeId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final bikes = ref.watch(bikeProfilesProvider);
    final bike = bikes.profiles.where((p) => p.id == bikeId).firstOrNull;
    if (bike == null) {
      return Scaffold(
        appBar: AppBar(title: const Text('Wheels')),
        body: const Center(child: Text('This bike no longer exists.')),
      );
    }
    final log = ref.watch(wheelLogProvider);
    final stats = ref.watch(wheelStatsProvider);
    final settings = ref.watch(bikeSettingsLookupProvider)(bikeId);
    final units = ref.watch(settingsProvider.select((s) => s.units));
    String? resolve(String? id) => ProfilesDoc.resolve(bikes.aliases, id);
    final sets = log.setsOf(bikeId, resolveBike: resolve);
    final on = wheelSetOnBike(log, bikeId, resolveBike: resolve);
    final names = {for (final s in log.sets.values) s.id: s.name};
    final switches = [
      for (final e in log.liveEvents.reversed)
        if (log.sets[e.setId] case final s? when resolve(s.bikeId) == bikeId) e,
    ];

    return Scaffold(
      appBar: AppBar(title: Text('Wheels — ${bike.name}')),
      floatingActionButton: FloatingActionButton.extended(
        key: const Key('wheelSetAdd'),
        onPressed: () => _add(context, ref, settings, units, sets, on),
        icon: const Icon(Icons.add),
        label: const Text('Wheel set'),
      ),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 88),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: Text(
              'Each set has its own tyres, wheel size and weight. Put one on '
              'when you change wheels: the power estimate and the speed '
              'sensor use it from then on, and every ride keeps the wheels it '
              'was ridden on. Rides before the first switch use the bike\'s '
              'own settings.',
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
          for (final s in sets)
            ListTile(
              key: Key('wheelSet_${s.id}'),
              leading: Icon(
                Icons.trip_origin,
                color: s.id == on?.id
                    ? Theme.of(context).colorScheme.primary
                    : null,
              ),
              title: Text(
                s.id == on?.id ? '${s.name} · on the bike' : s.name,
                key: Key('wheelSetTitle_${s.id}'),
              ),
              subtitle: Text(
                key: Key('wheelSetSummary_${s.id}'),
                wheelSetSummary(
                  s,
                  settings,
                  units,
                  meters: stats[s.id]?.meters,
                ),
              ),
              onTap: () => _edit(context, ref, s, settings, units),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (s.id != on?.id)
                    TextButton(
                      key: Key('wheelSetPutOn_${s.id}'),
                      onPressed: () => putWheelsOn(context, ref, s, bike.name),
                      child: const Text('Put on'),
                    ),
                  IconButton(
                    key: Key('wheelSetDelete_${s.id}'),
                    tooltip: 'Delete',
                    icon: const Icon(Icons.delete_outline),
                    onPressed: () => _delete(context, ref, s),
                  ),
                ],
              ),
            ),
          if (switches.isNotEmpty) ...[
            const SettingsHeader('Switches'),
            for (final e in switches)
              ListTile(
                key: Key('wheelEvent_${e.id}'),
                leading: const Icon(Icons.swap_horiz),
                title: Text('${names[e.setId]} put on'),
                subtitle: Text(formatDateTime(e.at)),
                onTap: () => _editEvent(context, ref, e, names[e.setId]!),
                trailing: IconButton(
                  key: Key('wheelEventDelete_${e.id}'),
                  tooltip: 'Delete entry',
                  icon: const Icon(Icons.delete_outline),
                  onPressed: () => _deleteEvent(context, ref, e),
                ),
              ),
          ],
        ],
      ),
    );
  }

  Future<void> _add(
    BuildContext context,
    WidgetRef ref,
    BikeSettings settings,
    UnitSystem units,
    List<WheelSet> sets,
    WheelSet? on,
  ) async {
    final form = await showDialog<_WheelForm>(
      context: context,
      builder: (_) => _WheelSetDialog(
        title: 'New wheel set',
        settings: settings,
        units: units,
        initialName: '',
        putOnNow: on == null,
      ),
    );
    if (form == null) return;
    await ref
        .read(wheelLogProvider.notifier)
        .addSet(
          bikeId: bikeId,
          name: form.name.isEmpty ? 'Wheels ${sets.length + 1}' : form.name,
          tyre: form.tyre,
          circumferenceMeters: form.circumferenceMeters,
          extraWeightKg: form.extraWeightKg,
          putOnAt: form.putOn ? DateTime.now() : null,
        );
  }

  Future<void> _edit(
    BuildContext context,
    WidgetRef ref,
    WheelSet s,
    BikeSettings settings,
    UnitSystem units,
  ) async {
    final form = await showDialog<_WheelForm>(
      context: context,
      builder: (_) => _WheelSetDialog(
        title: 'Edit wheel set',
        settings: settings,
        units: units,
        initialName: s.name,
        initial: s,
      ),
    );
    if (form == null) return;
    await ref
        .read(wheelLogProvider.notifier)
        .updateSet(
          s.copyWith(
            name: form.name.isEmpty ? s.name : form.name,
            tyre: form.tyre,
            clearTyre: form.tyre == null,
            circumferenceMeters: form.circumferenceMeters,
            clearCircumference: form.circumferenceMeters == null,
            extraWeightKg: form.extraWeightKg,
          ),
        );
  }

  Future<void> _delete(BuildContext context, WidgetRef ref, WheelSet s) async {
    final notifier = ref.read(wheelLogProvider.notifier);
    await notifier.removeSet(s.id);
    if (!context.mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          key: const Key('wheelSetDeletedSnack'),
          content: Text('${s.name} deleted'),
          persist: false,
          action: SnackBarAction(
            key: const Key('wheelSetDeleteUndo'),
            label: 'UNDO',
            onPressed: () => notifier.updateSet(s.copyWith(removed: false)),
          ),
        ),
      );
  }

  Future<void> _editEvent(
    BuildContext context,
    WidgetRef ref,
    WheelEvent e,
    String name,
  ) async {
    final at = await pickWhen(context, title: '$name put on', initial: e.at);
    if (at == null) return;
    await ref.read(wheelLogProvider.notifier).editEvent(e.id, at);
  }

  Future<void> _deleteEvent(
    BuildContext context,
    WidgetRef ref,
    WheelEvent e,
  ) async {
    final notifier = ref.read(wheelLogProvider.notifier);
    await notifier.removeEvent(e.id);
    if (!context.mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          key: const Key('wheelEventDeletedSnack'),
          content: const Text('Switch deleted'),
          persist: false,
          action: SnackBarAction(
            key: const Key('wheelEventDeleteUndo'),
            label: 'UNDO',
            onPressed: () => notifier.removeEvent(e.id, removed: false),
          ),
        ),
      );
  }
}

/// Puts wheel set [s] on its bike now, with an Undo snackbar. Shared by the
/// wheels screen and the home screen's bike chip.
Future<void> putWheelsOn(
  BuildContext context,
  WidgetRef ref,
  WheelSet s,
  String bikeName,
) async {
  final notifier = ref.read(wheelLogProvider.notifier);
  final messenger = ScaffoldMessenger.maybeOf(context);
  final e = await notifier.putOn(s.id, DateTime.now());
  messenger
    ?..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        key: const Key('wheelSetPutOnSnack'),
        content: Text('${s.name} on $bikeName now'),
        persist: false,
        action: SnackBarAction(
          key: const Key('wheelSetPutOnUndo'),
          label: 'UNDO',
          onPressed: () => notifier.removeEvent(e.id),
        ),
      ),
    );
}

/// "Spikes · 2150 mm · +0.8 kg · 1,234 km": a set's values, the bike's own
/// where it has none.
String wheelSetSummary(
  WheelSet s,
  BikeSettings bike,
  UnitSystem units, {
  double? meters,
}) {
  final extra = s.extraWeightKg;
  return [
    s.tyre?.label ??
        'The bike\'s tyres (${bike.tyre?.label.toLowerCase() ?? 'typical'})',
    s.circumferenceMeters == null
        ? 'the bike\'s wheel size'
        : '${(s.circumferenceMeters! * 1000).round()} mm',
    if (extra != 0) formatExtraWeight(extra, units),
    if (meters != null) formatWholeDistance(meters, units),
  ].join(' · ');
}

/// A wheel set's extra weight with its sign and one decimal, in the rider's
/// units: "+0.8 kg", "−1.8 lb".
String formatExtraWeight(double kg, UnitSystem units) =>
    '${kg > 0 ? '+' : '−'}${units == UnitSystem.metric ? '${kg.abs().toStringAsFixed(1)} kg' : '${(kg.abs() / _kgPerLb).toStringAsFixed(1)} lb'}';

/// The wheel sets entry of a bike's settings: which set is on, or what
/// they're for.
class WheelSetsTile extends ConsumerWidget {
  const WheelSetsTile({super.key, required this.bikeId});

  final String bikeId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final log = ref.watch(wheelLogProvider);
    final aliases = ref.watch(bikeProfilesProvider.select((b) => b.aliases));
    final units = ref.watch(settingsProvider.select((s) => s.units));
    String? resolve(String? id) => ProfilesDoc.resolve(aliases, id);
    final on = wheelSetOnBike(log, bikeId, resolveBike: resolve);
    final count = log.setsOf(bikeId, resolveBike: resolve).length;
    final meters = on == null
        ? null
        : ref.watch(wheelStatsProvider)[on.id]?.meters;
    final String subtitle;
    if (on != null) {
      subtitle =
          '${on.name} on the bike'
          '${meters == null ? '' : ' · ${formatWholeDistance(meters, units)}'}';
    } else {
      subtitle = count == 0
          ? 'Switch between wheel sets, e.g. winter wheels with spikes'
          : 'No wheel set on the bike';
    }
    return ListTile(
      leading: const Icon(Icons.trip_origin),
      title: const Text('Wheel sets'),
      subtitle: Text(subtitle),
      trailing: const Icon(Icons.chevron_right),
      onTap: () => context.push('/bike-profiles/$bikeId/wheels'),
    );
  }
}

typedef _WheelForm = ({
  String name,
  BikeTyre? tyre,
  double? circumferenceMeters,
  double extraWeightKg,
  bool putOn,
});

/// Name, tyres, wheel size and extra weight of a wheel set; for a new one
/// also whether it goes on the bike now.
class _WheelSetDialog extends StatefulWidget {
  const _WheelSetDialog({
    required this.title,
    required this.settings,
    required this.units,
    required this.initialName,
    this.initial,
    this.putOnNow,
  });

  final String title;
  final BikeSettings settings;
  final UnitSystem units;
  final String initialName;
  final WheelSet? initial;

  /// Null when editing (no "put on" choice).
  final bool? putOnNow;

  @override
  State<_WheelSetDialog> createState() => _WheelSetDialogState();
}

class _WheelSetDialogState extends State<_WheelSetDialog> {
  late final _name = TextEditingController(text: widget.initialName);
  late final _mm = TextEditingController(
    text: widget.initial?.circumferenceMeters == null
        ? ''
        : (widget.initial!.circumferenceMeters! * 1000).round().toString(),
  );
  late final _extra = TextEditingController(text: _extraText());
  late String _tyre = widget.initial?.tyre?.id ?? '';
  late bool _putOn = widget.putOnNow ?? false;
  String? _error;

  double get _toUnits => widget.units == UnitSystem.metric ? 1.0 : 1 / _kgPerLb;

  String _extraText() {
    final kg = widget.initial?.extraWeightKg ?? 0;
    if (kg == 0) return '';
    final v = kg * _toUnits;
    return '${v > 0 ? '+' : ''}${v.toStringAsFixed(1)}';
  }

  @override
  void dispose() {
    _name.dispose();
    _mm.dispose();
    _extra.dispose();
    super.dispose();
  }

  void _save() {
    final mmText = _mm.text.trim();
    final mm = mmText.isEmpty ? null : int.tryParse(mmText);
    if (mmText.isNotEmpty && (mm == null || mm <= 500 || mm >= 4000)) {
      setState(() => _error = 'Wheel size: between 500 and 4000 mm');
      return;
    }
    final extraText = _extra.text
        .trim()
        .replaceAll(',', '.')
        .replaceAll('−', '-');
    final extraUnits = extraText.isEmpty ? 0.0 : double.tryParse(extraText);
    final extraKg = extraUnits == null ? null : extraUnits / _toUnits;
    if (extraKg == null ||
        extraKg < kMinWheelExtraKg ||
        extraKg > kMaxWheelExtraKg) {
      setState(
        () => _error =
            'Extra weight: between '
            '${(kMinWheelExtraKg * _toUnits).round()} and '
            '${(kMaxWheelExtraKg * _toUnits).round()} '
            '${widget.units == UnitSystem.metric ? 'kg' : 'lb'}',
      );
      return;
    }
    Navigator.pop<_WheelForm>(context, (
      name: _name.text.trim(),
      tyre: BikeTyre.fromId(_tyre),
      circumferenceMeters: mm == null ? null : mm / 1000,
      extraWeightKg: extraKg,
      putOn: _putOn,
    ));
  }

  @override
  Widget build(BuildContext context) {
    final bike = widget.settings;
    final unit = widget.units == UnitSystem.metric ? 'kg' : 'lb';
    return AlertDialog(
      title: Text(widget.title),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              key: const Key('wheelSetName'),
              controller: _name,
              autofocus: widget.initial == null,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(
                labelText: 'Name',
                hintText: 'e.g. Winter wheels',
              ),
            ),
            const SizedBox(height: 8),
            DropdownButtonFormField<String>(
              key: const Key('wheelSetTyre'),
              initialValue: _tyre,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Tyres'),
              items: [
                DropdownMenuItem(
                  value: '',
                  child: Text(
                    'The bike\'s (${bike.tyre?.label.toLowerCase() ?? 'typical'})',
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                for (final t in BikeTyre.values)
                  DropdownMenuItem(
                    key: Key('wheelSetTyre_${t.id}'),
                    value: t.id,
                    child: Text(t.label, overflow: TextOverflow.ellipsis),
                  ),
              ],
              onChanged: (v) => setState(() => _tyre = v ?? ''),
            ),
            const SizedBox(height: 8),
            TextField(
              key: const Key('wheelSetCircumference'),
              controller: _mm,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(
                labelText: 'Wheel circumference',
                suffixText: 'mm',
                hintText:
                    'the bike\'s: ${(bike.wheelCircumferenceMeters * 1000).round()}',
                helperText: 'For a speed sensor on this wheel',
              ),
            ),
            const SizedBox(height: 8),
            TextField(
              key: const Key('wheelSetExtraWeight'),
              controller: _extra,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
                signed: true,
              ),
              decoration: InputDecoration(
                labelText: 'Extra weight',
                suffixText: unit,
                hintText: '0',
                helperText:
                    'Than the bike\'s own '
                    '${formatWeight(bike.effectiveWeightKg, widget.units)}: '
                    'e.g. +0.8 for spikes, negative for lighter wheels',
                helperMaxLines: 3,
              ),
            ),
            if (widget.putOnNow != null)
              CheckboxListTile(
                key: const Key('wheelSetPutOnNow'),
                contentPadding: EdgeInsets.zero,
                value: _putOn,
                onChanged: (v) => setState(() => _putOn = v ?? false),
                title: const Text('On the bike now'),
              ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  _error!,
                  key: const Key('wheelSetError'),
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const Key('wheelSetSave'),
          onPressed: _save,
          child: const Text('Save'),
        ),
      ],
    );
  }
}
