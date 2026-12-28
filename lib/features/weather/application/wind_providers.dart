import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/metrics/travel_heading.dart';
import '../../../core/models/geo_sample.dart';
import '../../map/application/map_providers.dart';

/// Which way the rider is going (degrees from north), for the WIND tile;
/// null while not moving. Alive only while something watches it.
final travelHeadingProvider =
    NotifierProvider.autoDispose<TravelHeadingController, double?>(
      TravelHeadingController.new,
    );

class TravelHeadingController extends Notifier<double?> {
  /// Kept across rebuilds (Riverpod reuses this notifier).
  final TravelHeading _tracker = TravelHeading();

  @override
  double? build() {
    ref.listen<AsyncValue<GeoSample>>(currentPositionProvider, (_, next) {
      final fix = next.value;
      if (fix != null) state = _tracker.add(fix);
    });
    return _tracker.heading;
  }
}
