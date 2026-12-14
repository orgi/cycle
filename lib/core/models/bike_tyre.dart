/// What tyres a bike has, for the power estimate's rolling resistance: it
/// depends far more on the tyre than on the bike (race tyres roll with about
/// a third of a studded winter tyre's resistance). Set per bike; null = the
/// kind's typical tyres (`BikeKind.crr`). [id] is stored (keep it stable).
///
/// [crr] on tarmac: Bicycle Rolling Resistance's drum measurements of the
/// named tyres (one tyre, 42.5 kg, 29 km/h, the 28-40 mm sizes at their
/// "high" pressure: GP 5000 S TR 0.0029, GP 5000 All Season TR 0.0037,
/// G-One RS 0.0047, Marathon 0.0064 / Marathon Plus 0.0076, a non-studded
/// winter tyre 0.0084) × 1.2 for real tarmac, which is rougher than the
/// drum. Studded tyres weren't measured there; theirs is a guess above the
/// non-studded winter tyre's.
enum BikeTyre {
  race('race', 'Race', 'Light and supple, e.g. Continental GP 5000 S TR',
      'race tyres', crr: 0.0035),
  allSeason('all_season', 'All-season / endurance',
      'e.g. Continental GP 5000 All Season TR, Grand Prix 4 Season',
      'all-season tyres', crr: 0.0045),
  gravel('gravel', 'Gravel', 'Low, fine tread, e.g. Schwalbe G-One',
      'gravel tyres', crr: 0.0055),
  touring('touring', 'Touring / puncture-proof',
      'Thick tread and breaker, e.g. Schwalbe Marathon', 'touring tyres',
      crr: 0.008),
  knobbly('knobbly', 'Knobbly', 'Mountain-bike tread', 'knobbly tyres',
      crr: 0.009),
  studded('studded', 'Spikes', 'Studded winter tyres', 'spiked tyres',
      crr: 0.013);

  const BikeTyre(this.id, this.label, this.description, this.phrase,
      {required this.crr});

  final String id;
  final String label;
  final String description;

  /// For running text: "spiked tyres".
  final String phrase;

  /// Rolling resistance coefficient on tarmac.
  final double crr;

  static BikeTyre? fromId(Object? id) =>
      values.where((t) => t.id == id).firstOrNull;
}
