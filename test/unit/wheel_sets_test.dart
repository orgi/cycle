import 'package:cycle/core/metrics/wheel_sets.dart';
import 'package:cycle/core/models/bike_kind.dart';
import 'package:cycle/core/models/bike_settings.dart';
import 'package:cycle/core/models/bike_setup.dart';
import 'package:cycle/core/models/bike_tyre.dart';
import 'package:cycle/core/models/wheel_log.dart';
import 'package:flutter_test/flutter_test.dart';

DateTime day(int d, [int h = 12]) => DateTime.utc(2026, 11, d, h);

const summer = WheelSet(
    id: 'summer', bikeId: 'fokus', name: 'Summer', tyre: BikeTyre.gravel);
const winter = WheelSet(
    id: 'winter',
    bikeId: 'fokus',
    name: 'Winter',
    tyre: BikeTyre.studded,
    circumferenceMeters: 2.15,
    extraWeightKg: 0.8);
const cubeWheels = WheelSet(id: 'cube1', bikeId: 'cube', name: 'Race');

WheelEvent on(String id, String setId, DateTime at, {bool removed = false}) =>
    WheelEvent(id: id, setId: setId, at: at, removed: removed);

WheelRide ride(DateTime end, double km, {String? bike = 'fokus'}) =>
    WheelRide(bikeId: bike, endedAt: end, meters: km * 1000);

/// Summer on 1 Nov, winter on 10 Nov, summer again on 20 Nov; the Cube's
/// on 5 Nov.
WheelLog timeline() => WheelLog.empty
    .putSet(summer)
    .putSet(winter)
    .putSet(cubeWheels)
    .putEvent(on('e1', 'summer', day(1)))
    .putEvent(on('e2', 'winter', day(10)))
    .putEvent(on('e3', 'summer', day(20)))
    .putEvent(on('e4', 'cube1', day(5)));

void main() {
  group('wheelSetAt', () {
    test('the set put on last at or before the time; none before the first',
        () {
      final log = timeline();
      expect(wheelSetAt(log, 'fokus', day(1, 6)), isNull);
      expect(wheelSetAt(log, 'fokus', day(1)), summer); // at the switch
      expect(wheelSetAt(log, 'fokus', day(9)), summer);
      expect(wheelSetAt(log, 'fokus', day(10)), winter);
      expect(wheelSetAt(log, 'fokus', day(19)), winter);
      expect(wheelSetAt(log, 'fokus', day(25)), summer);
      expect(wheelSetAt(log, 'fokus', null), summer); // now
    });

    test('another bike\'s switches don\'t count; no bike, no wheels', () {
      final log = timeline();
      expect(wheelSetAt(log, 'fokus', day(6)), summer);
      expect(wheelSetAt(log, 'cube', day(6)), cubeWheels);
      expect(wheelSetAt(log, 'cube', day(4)), isNull);
      expect(wheelSetAt(log, 'sirrus', day(6)), isNull);
      expect(wheelSetAt(log, null, day(6)), isNull);
    });

    test('a deleted switch is as if it never happened', () {
      final log = timeline().putEvent(on('e2', 'winter', day(10), removed: true));
      expect(wheelSetAt(log, 'fokus', day(15)), summer);
    });

    test('a deleted set keeps the time it was on (its rides keep its tyres)',
        () {
      final log = timeline().putSet(winter.copyWith(removed: true));
      expect(wheelSetAt(log, 'fokus', day(15))!.id, 'winter');
      expect(wheelSetAt(log, 'fokus', day(15))!.tyre, BikeTyre.studded);
      expect(wheelSetAt(log, 'fokus', day(25)), summer);
    });

    test('bikes merged by sync: read through the aliases', () {
      final log = WheelLog.empty
          .putSet(winter.copyWith(bikeId: 'fokus-phone2'))
          .putEvent(on('e1', 'winter', day(1)));
      String? resolve(String? id) => id == 'fokus-phone2' ? 'fokus' : id;
      expect(wheelSetAt(log, 'fokus', day(2)), isNull);
      expect(wheelSetAt(log, 'fokus', day(2), resolveBike: resolve)!.id,
          'winter');
      expect(
          wheelSetAt(log, 'fokus-phone2', day(2), resolveBike: resolve)!.id,
          'winter');
    });
  });

  test('wheelSetOnBike: the set on now, none if it was deleted', () {
    expect(wheelSetOnBike(timeline(), 'fokus'), summer);
    final gone = timeline().putSet(summer.copyWith(removed: true));
    expect(wheelSetOnBike(gone, 'fokus'), isNull);
    expect(wheelSetOnBike(timeline(), 'sirrus'), isNull);
  });

  group('computeWheelStats', () {
    test('each ride counts for the set on its bike when it ended', () {
      final stats = computeWheelStats(timeline(), [
        ride(day(2), 30), // summer
        ride(day(9, 23), 20), // summer
        ride(day(12), 40), // winter
        ride(day(21), 10), // summer again
        ride(day(6), 50, bike: 'cube'),
        ride(day(6), 99, bike: null), // no bike: no wheels
        ride(day(6), 99, bike: 'sirrus'), // a bike without sets
        ride(DateTime.utc(2026, 10, 30), 99), // before any switch
      ]);
      expect(stats['summer']!.meters, 60000);
      expect(stats['winter']!.meters, 40000);
      expect(stats['cube1']!.meters, 50000);
    });

    test('a switch during a ride: the ride counts for the new set', () {
      // The winter wheels logged at noon, a ride ending at 13:00 that started
      // before (the rider logged the switch on the way).
      final stats = computeWheelStats(timeline(), [ride(day(10, 13), 25)]);
      expect(stats['winter']!.meters, 25000);
      expect(stats['summer']!.meters, 0);
    });

    test('which set is on each bike, since when; deleted sets left out', () {
      final stats = computeWheelStats(timeline(), const []);
      expect(stats['summer']!.onBikeSince, day(20));
      expect(stats['winter']!.onBike, isFalse);
      expect(stats['cube1']!.onBikeSince, day(5));

      final gone = computeWheelStats(
          timeline().putSet(winter.copyWith(removed: true)),
          [ride(day(12), 40), ride(day(25), 5)]);
      expect(gone.containsKey('winter'), isFalse);
      // Its rides don't move to the summer set.
      expect(gone['summer']!.meters, 5000);
    });

    test('merged bikes count together', () {
      final log = WheelLog.empty
          .putSet(winter.copyWith(bikeId: 'fokus-phone2'))
          .putEvent(on('e1', 'winter', day(1)));
      final stats = computeWheelStats(log, [ride(day(2), 12)],
          resolveBike: (id) => id == 'fokus-phone2' ? 'fokus' : id);
      expect(stats['winter']!.meters, 12000);
    });
  });

  group('BikeSetup', () {
    const bike = BikeSettings(
        kind: BikeKind.gravel,
        weightKg: 11,
        tyre: BikeTyre.gravel,
        wheelCircumferenceMeters: 2.2);

    test('no wheel set: the bike\'s own', () {
      const s = BikeSetup(bike);
      expect(s.tyre, BikeTyre.gravel);
      expect(s.crr, BikeTyre.gravel.crr);
      expect(s.cdaM2, BikeKind.gravel.cdaM2);
      expect(s.bikeWeightKg, 11);
      expect(s.wheelCircumferenceMeters, 2.2);
      expect(s.weightTypical, isFalse);
    });

    test('a wheel set\'s values replace the bike\'s', () {
      const s = BikeSetup(bike, wheels: winter);
      expect(s.tyre, BikeTyre.studded);
      expect(s.crr, BikeTyre.studded.crr);
      expect(s.bikeWeightKg, closeTo(11.8, 1e-9));
      expect(s.wheelCircumferenceMeters, 2.15);
      expect(s.cdaM2, BikeKind.gravel.cdaM2); // the rider sits the same
    });

    test('a set without a value: the bike\'s own, then the kind\'s typical',
        () {
      const bare = WheelSet(id: 'w', bikeId: 'fokus', name: 'Spare');
      expect(const BikeSetup(bike, wheels: bare).tyre, BikeTyre.gravel);
      expect(const BikeSetup(bike, wheels: bare).wheelCircumferenceMeters, 2.2);
      const typical = BikeSetup(BikeSettings(kind: BikeKind.road), wheels: bare);
      expect(typical.tyre, isNull);
      expect(typical.crr, BikeKind.road.crr);
      expect(typical.bikeWeightKg, BikeKind.road.weightKg);
      expect(typical.weightTypical, isTrue);
    });
  });
}
