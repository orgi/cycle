import 'dart:convert';

import 'package:cycle/core/models/bike_tyre.dart';
import 'package:cycle/core/models/wheel_log.dart';
import 'package:flutter_test/flutter_test.dart';

WheelSet set(String id,
        {String bike = 'fokus',
        String name = 'Winter',
        BikeTyre? tyre,
        double? circ,
        double extra = 0,
        String? clock = 'c1',
        bool removed = false}) =>
    WheelSet(
        id: id,
        bikeId: bike,
        name: name,
        tyre: tyre,
        circumferenceMeters: circ,
        extraWeightKg: extra,
        clock: clock,
        removed: removed);

WheelEvent ev(String id, String setId, int day,
        {String? clock = 'c1', bool removed = false}) =>
    WheelEvent(
        id: id,
        setId: setId,
        at: DateTime.utc(2026, 11, day),
        clock: clock,
        removed: removed);

void main() {
  group('JSON', () {
    test('a set round-trips; empty values are left out', () {
      final full = set('w1',
          tyre: BikeTyre.studded, circ: 2.15, extra: 0.8, removed: true);
      expect(WheelSet.fromJson(full.toJson()), full);
      final bare = set('w2', clock: null);
      expect(bare.toJson().keys, ['id', 'bike', 'name']);
      expect(WheelSet.fromJson(bare.toJson()), bare);
    });

    test('lighter wheels: a negative extra weight', () {
      final light = set('w1', extra: -1.2);
      expect(WheelSet.fromJson(light.toJson())!.extraWeightKg, -1.2);
    });

    test('unusable values fall back to the bike\'s own', () {
      final s = WheelSet.fromJson({
        'id': 'w1',
        'bike': 'fokus',
        'name': 'X',
        'tyre': 'hover', // a newer app's
        'circumference_m': 12.0,
        'extra_kg': 500,
      })!;
      expect(s.tyre, isNull);
      expect(s.circumferenceMeters, isNull);
      expect(s.extraWeightKg, 0);
    });

    test('entries without an id, bike or name are skipped', () {
      final log = WheelLog.fromJson({
        'sets': [
          {'id': 'w1', 'bike': 'fokus'},
          set('w2').toJson(),
          'garbage',
        ],
        'events': [
          {'id': 'e1', 'set': 'w2'},
          ev('e2', 'w2', 3).toJson(),
        ],
      });
      expect(log.sets.keys, ['w2']);
      expect(log.events.keys, ['e2']);
      expect(WheelLog.fromJson('nonsense'), WheelLog.empty);
      expect(WheelLog.fromJson(null), WheelLog.empty);
    });

    test('a whole log round-trips through JSON text', () {
      final log = WheelLog.empty
          .putSet(set('w1', tyre: BikeTyre.studded, extra: 0.8))
          .putSet(set('w2', name: 'Summer'))
          .putEvent(ev('e1', 'w1', 1))
          .putEvent(ev('e2', 'w2', 5, removed: true));
      final back = WheelLog.fromJson(jsonDecode(jsonEncode(log.toJson())));
      expect(back, log);
      expect(back.signature, log.signature);
    });
  });

  group('merge', () {
    test('the newest version of each set and entry wins', () {
      final a = WheelLog.empty
          .putSet(set('w1', name: 'Old', clock: '1'))
          .putEvent(ev('e1', 'w1', 1, clock: '2'));
      final b = WheelLog.empty
          .putSet(set('w1', name: 'New', clock: '3'))
          .putEvent(ev('e1', 'w1', 4, clock: '1'));
      final m = WheelLog.merge(a, b);
      expect(m.sets['w1']!.name, 'New');
      expect(m.events['e1']!.at, DateTime.utc(2026, 11, 1));
    });

    test('a deletion beats a live copy with the same clock', () {
      final live = WheelLog.empty.putSet(set('w1', clock: '5'));
      final gone = WheelLog.empty.putSet(set('w1', clock: '5', removed: true));
      expect(WheelLog.merge(live, gone).sets['w1']!.removed, isTrue);
      expect(WheelLog.merge(gone, live).sets['w1']!.removed, isTrue);
    });

    test('commutative, associative and idempotent', () {
      final a = WheelLog.empty
          .putSet(set('w1', clock: '1', tyre: BikeTyre.studded))
          .putEvent(ev('e1', 'w1', 1, clock: '1'));
      final b = WheelLog.empty
          .putSet(set('w1', clock: '1', tyre: BikeTyre.gravel))
          .putSet(set('w2', clock: '2'))
          .putEvent(ev('e2', 'w2', 3, clock: '2'));
      final c = WheelLog.empty
          .putSet(set('w2', clock: '3', removed: true))
          .putEvent(ev('e1', 'w1', 2, clock: '4'));
      expect(WheelLog.merge(a, b), WheelLog.merge(b, a));
      expect(WheelLog.merge(WheelLog.merge(a, b), c),
          WheelLog.merge(a, WheelLog.merge(b, c)));
      expect(WheelLog.merge(a, a), a);
      // Same clock, different content: one of them, the same on every phone.
      expect(WheelLog.merge(a, b).sets['w1'], WheelLog.merge(b, a).sets['w1']);
    });

    test('an edit without a clock (pre-sync) loses to any real one', () {
      final old = WheelLog.empty.putSet(set('w1', name: 'A', clock: null));
      final edited = WheelLog.empty.putSet(set('w1', name: 'B', clock: '0'));
      expect(WheelLog.merge(old, edited).sets['w1']!.name, 'B');
      expect(WheelLog.merge(edited, old).sets['w1']!.name, 'B');
    });
  });

  test('setsOf: a bike\'s sets, deleted ones and other bikes\' left out, '
      'merged bikes included', () {
    final log = WheelLog.empty
        .putSet(set('w1'))
        .putSet(set('w2', bike: 'old-fokus-id'))
        .putSet(set('w3', removed: true))
        .putSet(set('w4', bike: 'cube'));
    expect(log.setsOf('fokus').map((s) => s.id), ['w1']);
    expect(
        log
            .setsOf('fokus',
                resolveBike: (id) => id == 'old-fokus-id' ? 'fokus' : id)
            .map((s) => s.id),
        ['w1', 'w2']);
  });

  test('liveEvents: not deleted, oldest first', () {
    final log = WheelLog.empty
        .putEvent(ev('e1', 'w1', 9))
        .putEvent(ev('e2', 'w1', 2))
        .putEvent(ev('e3', 'w1', 5, removed: true));
    expect(log.liveEvents.map((e) => e.id), ['e2', 'e1']);
  });

  test('copyWith can go back to the bike\'s own tyres and wheel size', () {
    final s = set('w1', tyre: BikeTyre.studded, circ: 2.1);
    expect(s.copyWith(name: 'X').tyre, BikeTyre.studded);
    expect(s.copyWith(clearTyre: true).tyre, isNull);
    expect(s.copyWith(clearCircumference: true).circumferenceMeters, isNull);
    expect(s.copyWith(clearTyre: true).circumferenceMeters, 2.1);
  });
}
