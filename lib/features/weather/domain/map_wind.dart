import 'package:flutter/foundation.dart';

/// The wind as the home map draws it beside the location dot (the layers
/// menu's "Wind arrow"): where it blows, its colour and its speed.
@immutable
class MapWind {
  const MapWind({
    required this.towardDegrees,
    required this.colorArgb,
    required this.label,
    this.headingDegrees,
  });

  /// Where the wind blows, clockwise from north (the map is north up).
  final double towardDegrees;

  /// By how much of it is into the face or from behind (`windColor`).
  final int colorArgb;

  /// Its speed, e.g. "18 km/h".
  final String label;

  /// The rider's direction of travel, null standing: the arrow goes beside
  /// it, off the track and the route.
  final double? headingDegrees;

  @override
  bool operator ==(Object other) =>
      other is MapWind &&
      other.towardDegrees == towardDegrees &&
      other.colorArgb == colorArgb &&
      other.label == label &&
      other.headingDegrees == headingDegrees;

  @override
  int get hashCode =>
      Object.hash(towardDegrees, colorArgb, label, headingDegrees);

  @override
  String toString() => 'MapWind($towardDegrees°, $label)';
}
