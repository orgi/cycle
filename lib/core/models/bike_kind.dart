/// What kind of bike it is, for the power estimate: how much air it and its
/// rider push (how upright they sit: the handlebar decides most of it) and
/// how its usual tyres roll on tarmac — a bike's own tyres (`BikeTyre`)
/// replace [crr]. Typical values from the literature, not measured ones —
/// the estimate is rough anyway. [id] is stored (keep it stable).
///
/// Until 0.30 gravel and trekking were one kind ("Gravel / trekking", id
/// `gravel`, 0.38 m², 0.006, 12 kg): it reads as gravel now.
enum BikeKind {
  road('road', 'Road bike', 'Drop bar, narrow tyres',
      cdaM2: 0.32, crr: 0.0045, weightKg: 9),
  gravel('gravel', 'Gravel bike', 'Drop bar, sitting a bit up, wider tyres',
      cdaM2: 0.35, crr: 0.0055, weightKg: 10),
  trekking('trekking', 'Trekking / fitness', 'Flat bar, sitting a bit up',
      cdaM2: 0.42, crr: 0.007, weightKg: 14),
  mtb('mtb', 'Mountain bike', 'Upright, knobbly tyres',
      cdaM2: 0.45, crr: 0.009, weightKg: 14),
  city('city', 'City / upright', 'Sitting upright, everyday tyres',
      cdaM2: 0.55, crr: 0.0075, weightKg: 17),
  ebike('ebike', 'E-bike', 'Upright, heavy: you and the motor together',
      cdaM2: 0.55, crr: 0.008, weightKg: 24);

  const BikeKind(this.id, this.label, this.description,
      {required this.cdaM2, required this.crr, required this.weightKg});

  final String id;
  final String label;
  final String description;

  /// Drag area of rider and bike (m²): drag coefficient × frontal area.
  final double cdaM2;

  /// Rolling resistance coefficient of its usual tyres on tarmac.
  final double crr;

  /// A typical weight (kg), used while the bike's own isn't set.
  final double weightKg;

  /// The kind every bike has until the rider picks one: between road and
  /// trekking, so the estimate isn't far off for most bikes. Not written to
  /// the settings (older apps read a missing kind as it too).
  static const fallback = BikeKind.gravel;

  static BikeKind? fromId(Object? id) =>
      values.where((k) => k.id == id).firstOrNull;
}
