import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/metrics/power_estimate.dart';
import '../../../core/models/ride_metrics.dart';
import '../../../core/weather/wind.dart';
import '../../dashboard/application/ride_providers.dart';
import '../../routing/application/follow_route_providers.dart';
import '../../settings/application/settings_providers.dart';
import '../../weather/application/weather_providers.dart';
import '../../weather/application/wind_providers.dart';
import '../../wheels/application/wheel_providers.dart';

/// The clock the live estimate stamps its samples with (tests replace it).
final powerClockProvider = Provider<DateTime Function()>((_) => DateTime.now);

/// The live power estimate (null until there's a speed), fed on every change
/// of the ride's metrics — a fix, a speed sensor's reading — with what goes
/// with it: the gradient shown (a followed route's, else the GPS's while
/// recording, else flat), the wind along the way at the rider's height (the
/// WIND tile's weather and direction of travel), the air's density, the
/// rider's weight and the active bike's kind, weight and tyres with the
/// wheel set on it (`activeBikeSetupProvider`). Alive while the POWER
/// tile or its sheet watches it; keeps the weather, the heading and the
/// route's gradient alive meanwhile (the same weather request as TEMP/WIND).
final livePowerProvider =
    NotifierProvider.autoDispose<LivePowerController, PowerEstimate?>(
  LivePowerController.new,
);

class LivePowerController extends Notifier<PowerEstimate?> {
  final _estimator = LivePowerEstimator();

  @override
  PowerEstimate? build() {
    ref.listen(currentWeatherProvider, (_, _) {});
    ref.listen(travelHeadingProvider, (_, _) {});
    ref.listen(routeGradeProvider, (_, _) {});
    ref.listen(rideMetricsProvider, (_, m) => _add(m));
    return _estimator.current;
  }

  void _add(RideMetrics m) {
    final weather = ref.read(currentWeatherProvider).current;
    final heading = ref.read(travelHeadingProvider);
    final bike = ref.read(activeBikeSetupProvider);
    final rider = ref.read(settingsProvider).riderWeightKg;
    final grade = ref.read(routeGradeProvider) ?? m.gradePercent;
    final kmh = weather?.windKmh, from = weather?.windFromDegrees;
    _estimator.add(
      ref.read(powerClockProvider)(),
      PowerInputs(
        speedMps: m.currentSpeedMps,
        massKg: rider + bike.bikeWeightKg,
        cdaM2: bike.cdaM2,
        crr: bike.crr,
        gradePercent: grade?.toDouble(),
        headwindMps: kmh == null || from == null || heading == null
            ? null
            : headwindPart(kmh, from, heading) / 3.6 * kWindAtRider,
        densityKgM3: airDensity(
          temperatureC: weather?.temperatureC,
          altitudeMeters: m.elevationMeters,
        ),
      ),
    );
    state = _estimator.current;
  }
}
