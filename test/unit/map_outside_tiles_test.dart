// Vendored mapsforge patch 7 (third_party/mapsforge_flutter/PATCH.md): a tile
// with no map data is empty — no grey frame with a red "No data available" —
// and a view with no map in it at all is still shown, not the tiles of the
// place before.
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:mapsforge_flutter/mapsforge.dart';
import 'package:mapsforge_flutter/src/tile/tile_job_queue.dart';
import 'package:mapsforge_flutter/src/tile/tile_set.dart';
import 'package:mapsforge_flutter_renderer/offline_renderer.dart';
import 'package:mapsforge_flutter_renderer/ui.dart';

/// "Map data" only west of 9° E (like the Monaco demo map): a red tile there,
/// none elsewhere.
class _WestOnly extends Renderer {
  @override
  Future<JobResult> executeJob(JobRequest job) async {
    if (job.tile.getBoundingBox().minLongitude > 9) {
      return JobResult.unsupported();
    }
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder).drawColor(const ui.Color(0xFFFF0000), ui.BlendMode.src);
    return JobResult.normal(TilePicture.fromPicture(recorder.endRecording()));
  }

  @override
  Future<JobResult> retrieveLabels(JobRequest job) async =>
      JobResult.unsupported();

  @override
  String getRenderKey() => 'west';

  @override
  bool supportLabels() => false;
}

/// The tile's pixels, RGBA.
Future<List<int>> pixelsOf(TilePicture tile) async {
  final image = await tile.getPicture()!.toImage(256, 256);
  final bytes = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
  image.dispose();
  return bytes!.buffer.asUint8List();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late MapModel model;
  late TileJobQueue queue;
  final sets = <TileSet>[];

  setUp(() {
    sets.clear();
    model = MapModel(renderer: _WestOnly());
    queue = TileJobQueue(mapModel: model);
    queue.tileStream.listen(sets.add);
    queue.setSize(400, 800);
  });

  tearDown(() => queue.dispose());

  /// Lets the tiles render and the batched emit (16 ms) go out.
  Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 300));

  test('a view wholly outside the map shows its own, empty tiles', () async {
    // The camera starts over the map (the demo map's centre) …
    final monaco = MapPosition(43.7375, 7.4289, 9);
    model.setPosition(monaco);
    await settle();
    expect(sets, isNotEmpty);
    expect(sets.last.center, monaco.getCenter());
    expect(await pixelsOf(sets.last.images.values.first),
        everyElement(anyOf(0, 255)));

    // … then the GPS puts it at Murnau, ~400 km from any map data.
    final murnau = MapPosition(47.68, 11.20, 9);
    model.setPosition(murnau);
    await settle();
    // The view gets Murnau's tiles. Upstream never sent a set without a tile
    // of the map, so the screen kept Monaco's, drawn around the dot.
    final last = sets.last;
    expect(last.center, murnau.getCenter());
    expect(last.mapPosition, murnau);
    expect(last.images, isNotEmpty);
    for (final tile in last.images.keys) {
      expect(tile.getBoundingBox().minLongitude, greaterThan(9));
    }
    // Each is empty: the map's background shows, no frame, no text.
    for (final picture in last.images.values) {
      expect(await pixelsOf(picture), everyElement(0));
    }
  });

  test("a view half on the map: the map's tiles, and empty ones beside",
      () async {
    // 9° E runs through the view: tiles to its west have data.
    final edge = MapPosition(45.0, 9.0, 9);
    model.setPosition(edge);
    await settle();
    final last = sets.last;
    expect(last.center, edge.getCenter());
    var drawn = 0, empty = 0;
    for (final MapEntry(key: tile, value: picture) in last.images.entries) {
      final pixels = await pixelsOf(picture);
      if (tile.getBoundingBox().minLongitude > 9) {
        expect(pixels, everyElement(0), reason: '$tile');
        empty++;
      } else {
        expect(pixels.take(4), [255, 0, 0, 255], reason: '$tile');
        drawn++;
      }
    }
    expect(drawn, greaterThan(0));
    expect(empty, greaterThan(0));
  });
}
