import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Whether Radl is in the foreground (resumed, or briefly inactive — a
/// system dialog or the notification shade over it). What only makes sense
/// while the rider can see the screen (the rain radar, the TEMP tile's
/// weather) only downloads then. Overridable in tests.
final appForegroundProvider = NotifierProvider<AppForeground, bool>(
  AppForeground.new,
);

class AppForeground extends Notifier<bool> {
  @override
  bool build() {
    final listener = AppLifecycleListener(
      onStateChange: (s) {
        state =
            s == AppLifecycleState.resumed || s == AppLifecycleState.inactive;
      },
    );
    ref.onDispose(listener.dispose);
    final now = WidgetsBinding.instance.lifecycleState;
    return now == null ||
        now == AppLifecycleState.resumed ||
        now == AppLifecycleState.inactive;
  }

  void set(bool foreground) => state = foreground;
}
