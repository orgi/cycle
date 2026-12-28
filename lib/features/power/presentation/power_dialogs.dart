import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/models/bike_kind.dart';
import '../../../core/models/bike_settings.dart';
import '../../../core/models/bike_setup.dart';
import '../../../core/models/bike_tyre.dart';
import '../../../core/services/settings/app_settings.dart';
import '../../settings/application/settings_providers.dart';

const double _kgPerLb = 0.45359237;

/// [kg] in the rider's units, whole: "75 kg", "165 lb".
String formatWeight(double kg, UnitSystem units) => units == UnitSystem.metric
    ? '${kg.round()} kg'
    : '${(kg / _kgPerLb).round()} lb';

String _unit(UnitSystem units) => units == UnitSystem.metric ? 'kg' : 'lb';

/// Asks for a weight in the rider's units; returns it in kg (null:
/// cancelled, or not a number within [minKg]…[maxKg]).
Future<double?> _askWeight(
  BuildContext context, {
  required String title,
  required String help,
  required double? currentKg,
  required UnitSystem units,
  required double minKg,
  required double maxKg,
  required String fieldKey,
  String? resetLabel,
}) async {
  final toUnits = units == UnitSystem.metric ? 1.0 : 1 / _kgPerLb;
  final text = TextEditingController(
      text: currentKg == null ? '' : (currentKg * toUnits).round().toString());
  final result = await showDialog<double>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: Text(title),
      content: TextField(
        key: Key(fieldKey),
        controller: text,
        keyboardType: const TextInputType.numberWithOptions(decimal: true),
        autofocus: true,
        decoration: InputDecoration(
          suffixText: _unit(units),
          helperText: help,
          helperMaxLines: 3,
        ),
      ),
      actions: [
        if (resetLabel != null)
          TextButton(
            key: Key('${fieldKey}Reset'),
            onPressed: () => Navigator.pop(ctx, -1.0),
            child: Text(resetLabel),
          ),
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: Key('${fieldKey}Save'),
          onPressed: () => Navigator.pop(
              ctx, double.tryParse(text.text.trim().replaceAll(',', '.'))),
          child: const Text('Save'),
        ),
      ],
    ),
  );
  if (result == null) return null;
  if (result < 0) return -1; // reset
  final kg = result / toUnits;
  return kg >= minKg && kg <= maxKg ? kg : null;
}

/// The rider's weight, for the power estimate.
Future<void> editRiderWeight(BuildContext context, WidgetRef ref) async {
  final s = ref.read(settingsProvider);
  final kg = await _askWeight(
    context,
    title: 'Your weight',
    help: 'With clothes and what you carry. Only for the power estimate; '
        'it stays on this phone.',
    currentKg: s.riderWeightKg,
    units: s.units,
    minKg: kMinRiderWeightKg,
    maxKg: kMaxRiderWeightKg,
    fieldKey: 'riderWeightField',
  );
  if (kg != null && kg > 0) {
    await ref.read(settingsProvider.notifier).setRiderWeight(kg);
  }
}

/// A bike's weight; "Typical" goes back to its kind's.
Future<void> editBikeWeight(
  BuildContext context,
  UnitSystem units,
  BikeSettings settings,
  Future<void> Function(BikeSettings) save,
) async {
  final kg = await _askWeight(
    context,
    title: 'Weight of the bike',
    help: 'With bags, bottles and lock. Typical for a '
        '${settings.kind.label.toLowerCase()}: '
        '${formatWeight(settings.kind.weightKg, units)}.',
    currentKg: settings.weightKg,
    units: units,
    minKg: kMinBikeWeightKg,
    maxKg: kMaxBikeWeightKg,
    fieldKey: 'bikeWeightField',
    resetLabel: 'Typical',
  );
  if (kg == null) return;
  await save(kg < 0
      ? settings.copyWith(clearWeight: true)
      : settings.copyWith(weightKg: kg));
}

/// What kind of bike it is (riding position and usual tyres).
Future<void> pickBikeKind(
  BuildContext context,
  BikeSettings settings,
  Future<void> Function(BikeSettings) save,
) async {
  final kind = await showDialog<BikeKind>(
    context: context,
    builder: (ctx) => SimpleDialog(
      title: const Text('Kind of bike'),
      children: [
        RadioGroup<BikeKind>(
          groupValue: settings.kind,
          onChanged: (k) => Navigator.pop(ctx, k),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final k in BikeKind.values)
                RadioListTile<BikeKind>(
                  key: Key('bikeKind_${k.id}'),
                  value: k,
                  title: Text(k.label),
                  subtitle: Text(k.description),
                ),
            ],
          ),
        ),
      ],
    ),
  );
  if (kind != null && kind != settings.kind) {
    await save(settings.copyWith(kind: kind));
  }
}

/// The bike's tyres; "Typical" goes back to its kind's.
Future<void> pickBikeTyre(
  BuildContext context,
  BikeSettings settings,
  Future<void> Function(BikeSettings) save,
) async {
  // The dialog answers with the tyre's id, '' for "typical" (null =
  // dismissed).
  final id = await showDialog<String>(
    context: context,
    builder: (ctx) => SimpleDialog(
      title: const Text('Tyres'),
      children: [
        RadioGroup<String>(
          groupValue: settings.tyre?.id ?? '',
          onChanged: (id) => Navigator.pop(ctx, id),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              RadioListTile<String>(
                key: const Key('bikeTyre_typical'),
                value: '',
                title: const Text('Typical'),
                subtitle: Text(
                    'What a ${settings.kind.label.toLowerCase()} usually has'),
              ),
              for (final t in BikeTyre.values)
                RadioListTile<String>(
                  key: Key('bikeTyre_${t.id}'),
                  value: t.id,
                  title: Text(t.label),
                  subtitle: Text(t.description),
                ),
            ],
          ),
        ),
      ],
    ),
  );
  if (id == null || id == (settings.tyre?.id ?? '')) return;
  final tyre = BikeTyre.fromId(id);
  await save(tyre == null
      ? settings.copyWith(clearTyre: true)
      : settings.copyWith(tyre: tyre));
}

/// The tyres a bike rides on, for running text: "spiked tyres", "typical
/// tyres", or with a wheel set on it "Winter wheels (spiked tyres)".
String bikeTyresText(BikeSetup bike) {
  final tyres = bike.tyre?.phrase ?? 'typical tyres';
  final wheels = bike.wheels;
  return wheels == null ? tyres : '${wheels.name} ($tyres)';
}
