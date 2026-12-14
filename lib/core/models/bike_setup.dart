import 'bike_settings.dart';
import 'bike_tyre.dart';
import 'wheel_log.dart';

/// A bike as it rides at a time: its own settings with the [wheels] that are
/// on it (null = none logged yet). The power estimate and the speed sensor
/// read the tyres, weight and wheel size from here — never straight from
/// [settings], which are the bike's own (what a wheel set without a value
/// falls back to, and what rides before the first switch use). Immutable.
class BikeSetup {
  const BikeSetup(this.settings, {this.wheels});

  final BikeSettings settings;
  final WheelSet? wheels;

  /// The tyres: the wheel set's, else the bike's own; null = the kind's
  /// typical.
  BikeTyre? get tyre => wheels?.tyre ?? settings.tyre;

  /// Rolling resistance: [tyre]'s, else the kind's typical tyres'.
  double get crr => tyre?.crr ?? settings.kind.crr;

  /// Drag area: the kind's (the wheels don't change how the rider sits).
  double get cdaM2 => settings.cdaM2;

  /// The bike's weight with these wheels.
  double get bikeWeightKg =>
      settings.effectiveWeightKg + (wheels?.extraWeightKg ?? 0);

  /// The bike's own weight isn't set (the kind's typical one).
  bool get weightTypical => settings.weightKg == null;

  /// For a speed sensor: the wheel set's, else the bike's own.
  double get wheelCircumferenceMeters =>
      wheels?.circumferenceMeters ?? settings.wheelCircumferenceMeters;

  @override
  bool operator ==(Object other) =>
      other is BikeSetup &&
      other.settings == settings &&
      other.wheels == wheels;

  @override
  int get hashCode => Object.hash(settings, wheels);
}
