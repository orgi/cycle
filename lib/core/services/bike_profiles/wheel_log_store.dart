import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../../models/wheel_log.dart';

/// Persists the [WheelLog]. Behind an interface so tests inject a fake.
abstract class WheelLogStore {
  Future<WheelLog> load();
  Future<void> save(WheelLog log);
}

/// Next to the bike profiles in the preferences (not the ride DB): like them
/// it's small, and it syncs with them.
class SharedPrefsWheelLogStore implements WheelLogStore {
  static const _key = 'bike.wheels';

  /// Never throws: an unreadable log is an empty one.
  @override
  Future<WheelLog> load() async {
    try {
      final raw = (await SharedPreferences.getInstance()).getString(_key);
      return raw == null ? WheelLog.empty : WheelLog.fromJson(jsonDecode(raw));
    } catch (_) {
      return WheelLog.empty;
    }
  }

  @override
  Future<void> save(WheelLog log) async =>
      (await SharedPreferences.getInstance()).setString(
        _key,
        jsonEncode(log.toJson()),
      );
}

class MemoryWheelLogStore implements WheelLogStore {
  MemoryWheelLogStore([this.log = WheelLog.empty]);

  WheelLog log;

  @override
  Future<WheelLog> load() async => log;

  @override
  Future<void> save(WheelLog log) async => this.log = log;
}
