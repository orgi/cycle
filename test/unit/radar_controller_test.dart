import 'dart:io';
import 'dart:typed_data';

import 'package:cycle/core/radar/cloud_geotiff.dart';
import 'package:cycle/core/radar/radar_frame.dart';
import 'package:cycle/core/radar/radar_source.dart';
import 'package:cycle/core/services/settings/app_settings.dart';
import 'package:cycle/features/dashboard/application/app_foreground_providers.dart';
import 'package:cycle/features/radar/application/radar_providers.dart';
import 'package:cycle/features/settings/application/settings_providers.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fakes.dart';

/// Serves headers for [published] frame times; records every call.
class FakeRadarSource implements RadarSource {
  FakeRadarSource(this.image);

  final CloudGeoTiff image;
  final Set<DateTime> published = {};
  final List<String> calls = [];
  bool offline = false;

  @override
  Future<CloudGeoTiff?> header(DateTime time) async {
    calls.add('header ${_hm(time)}');
    if (offline) throw const RadarUnreachable('offline');
    return published.contains(time) ? image : null;
  }

  @override
  Future<Uint8List> tile(
      DateTime time, CloudGeoTiff image, RadarTileKey key) async {
    calls.add('tile ${_hm(time)} ${key.level}/${key.index}');
    if (offline) throw const RadarUnreachable('offline');
    return Uint8List(image.levels[key.level].tileWidth *
        image.levels[key.level].tileHeight);
  }

  static String _hm(DateTime t) =>
      '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
}

class _Foreground extends AppForeground {
  @override
  bool build() => true;
}

// testWidgets for its fake clock: the radar waits minutes between checks.
void main() {
  final opera = parseCloudGeoTiff(
      File('test/fixtures/opera/opera_dbzh_20261209T2035_head.tiff')
          .readAsBytesSync());
  // Near Munich at riding zoom: full resolution, tile 44.
  const munich = RadarArea(
      south: 48.13, west: 11.57, north: 48.15, east: 11.59, metersPerPixel: 2.4);

  late ProviderContainer container;
  late FakeRadarSource source;
  late DateTime now;

  /// Starts at 20:43 UTC with [published] frames on the server; the
  /// controller checks once by itself right away.
  Future<void> start(WidgetTester tester,
      {bool enabled = true, List<DateTime> published = const []}) async {
    source = FakeRadarSource(opera)..published.addAll(published);
    now = DateTime.utc(2026, 12, 9, 20, 43);
    container = ProviderContainer(overrides: [
      settingsStoreProvider
          .overrideWithValue(FakeSettingsStore(AppSettings(radarOverlay: enabled))),
      radarSourceProvider.overrideWithValue(source),
      radarClockProvider.overrideWithValue(() => now),
      appForegroundProvider.overrideWith(_Foreground.new),
    ]);
    addTearDown(container.dispose);
    container.listen(radarControllerProvider, (_, _) {});
    container.read(settingsProvider);
    await settle(tester);
  }

  RadarState state() => container.read(radarControllerProvider);
  RadarController controller() => container.read(radarControllerProvider.notifier);

  Future<void> wait(WidgetTester tester, Duration d) async {
    now = now.add(d);
    await tester.pump(d);
    await settle(tester);
  }

  DateTime at(int h, int m) => DateTime.utc(2026, 12, 9, h, m);

  testWidgets('off: nothing is downloaded', (tester) async {
    await start(tester, enabled: false, published: [at(20, 40)]);
    await wait(tester, const Duration(minutes: 10));
    expect(state().status, RadarStatus.off);
    expect(source.calls, isEmpty);
  });

  testWidgets('finds the newest published frame, then its tiles',
      (tester) async {
    // 20:43: 20:40 isn't out yet, 20:35 is.
    await start(tester, published: [at(20, 35)]);
    expect(source.calls, ['header 20:40', 'header 20:35']);
    expect(state().status, RadarStatus.ready);
    expect(state().frame!.time, at(20, 35));
    expect(state().frame!.tiles, isEmpty);

    source.calls.clear();
    controller().request(munich);
    await settle(tester);
    expect(source.calls, ['tile 20:35 0/44']);
    expect(state().frame!.tiles.keys, [const RadarTileKey(0, 44)]);

    // The same area again: nothing more to load.
    source.calls.clear();
    controller().request(munich);
    await settle(tester);
    expect(source.calls, isEmpty);
  });

  testWidgets('the next frame is fetched when it should be out, with the tiles '
      'of the area shown', (tester) async {
    await start(tester, published: [at(20, 35)]);
    controller().request(munich);
    await settle(tester);
    source.calls.clear();

    // 20:40's frame is due at 20:40 + 5 min interval + 5 min delay.
    source.published.add(at(20, 40));
    await wait(tester, const Duration(minutes: 1)); // 20:44: not yet
    expect(source.calls, isEmpty);
    await wait(tester, const Duration(minutes: 1)); // 20:45
    expect(source.calls, ['header 20:40', 'tile 20:40 0/44']);
    expect(state().frame!.time, at(20, 40));
    expect(state().frame!.tiles.keys, [const RadarTileKey(0, 44)]);
  });

  testWidgets('offline: the picture stays until it is too old', (tester) async {
    await start(tester, published: [at(20, 35)]);
    source.offline = true;

    await wait(tester, const Duration(minutes: 2));
    expect(state().status, RadarStatus.offline);
    expect(state().frame, isNotNull);

    // Retried every 2 minutes; once 45 minutes old it's dropped.
    await wait(tester, const Duration(minutes: 44));
    expect(state().status, RadarStatus.offline);
    expect(state().frame, isNull);

    // Back online: the newest frame again.
    source.offline = false;
    source.published.add(at(21, 25));
    await wait(tester, const Duration(minutes: 2));
    expect(state().status, RadarStatus.ready);
    expect(state().frame!.time, at(21, 25));
  });

  testWidgets('nothing published: "no radar data", tried again later',
      (tester) async {
    await start(tester);
    expect(state().status, RadarStatus.unavailable);
    expect(source.calls, hasLength(6)); // the last half hour of slots
    source.calls.clear();
    await wait(tester, const Duration(minutes: 2));
    expect(source.calls, isNotEmpty);
  });

  testWidgets('a failed tile is not asked for on every map move',
      (tester) async {
    await start(tester, published: [at(20, 35)]);
    source.offline = true;
    source.calls.clear();
    for (var i = 0; i < 10; i++) {
      controller().request(munich);
      await settle(tester);
    }
    expect(source.calls, ['tile 20:35 0/44']);
    // After the retry delay it's tried again.
    source.offline = false;
    now = now.add(RadarController.tileRetryAfter);
    controller().request(munich);
    await settle(tester);
    expect(source.calls.last, 'tile 20:35 0/44');
    expect(state().frame!.tiles, isNotEmpty);
  });

  testWidgets('switching off drops the picture and stops checking',
      (tester) async {
    await start(tester, published: [at(20, 35)]);
    await container.read(settingsProvider.notifier).setRadarOverlay(false);
    await settle(tester);
    expect(state().status, RadarStatus.off);
    expect(state().frame, isNull);
    source.calls.clear();
    await wait(tester, const Duration(minutes: 30));
    expect(source.calls, isEmpty);

    // On again (21:13): the newest picture.
    source.published.add(at(21, 5));
    await container.read(settingsProvider.notifier).setRadarOverlay(true);
    await settle(tester);
    expect(state().status, RadarStatus.ready);
    expect(source.calls, ['header 21:10', 'header 21:05']);
    expect(state().frame!.time, at(21, 5));
  });

  testWidgets('in the background nothing is fetched; back in front it checks',
      (tester) async {
    await start(tester, published: [at(20, 35)]);
    container.read(appForegroundProvider.notifier).set(false);
    await settle(tester);
    source.calls.clear();
    source.published.add(at(20, 40));
    await wait(tester, const Duration(minutes: 20));
    expect(source.calls, isEmpty);
    expect(state().frame!.time, at(20, 35)); // kept for coming back

    container.read(appForegroundProvider.notifier).set(true);
    await settle(tester);
    // 21:03: looks back to the shown 20:35 and finds 20:40.
    expect(source.calls.first, 'header 21:00');
    expect(state().frame!.time, at(20, 40));
  });
}

/// Lets futures, microtasks and Riverpod's zero-length rebuild timers run.
Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 5; i++) {
    await tester.pump(Duration.zero);
  }
}
