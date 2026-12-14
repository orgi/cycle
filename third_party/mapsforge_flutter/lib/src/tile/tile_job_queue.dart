import 'dart:async';
import 'dart:ui' as ui;

import 'package:mapsforge_flutter/mapsforge.dart';
import 'package:mapsforge_flutter/src/cache/tile_cache.dart';
import 'package:mapsforge_flutter/src/tile/tile_dimension.dart';
import 'package:mapsforge_flutter/src/tile/tile_set.dart';
import 'package:mapsforge_flutter/src/util/tile_helper.dart';
import 'package:mapsforge_flutter_core/model.dart';
import 'package:mapsforge_flutter_core/task_queue.dart';
import 'package:mapsforge_flutter_core/utils.dart';
import 'package:mapsforge_flutter_renderer/offline_renderer.dart';
import 'package:mapsforge_flutter_renderer/ui.dart';
import 'package:rxdart/rxdart.dart';

import '../cache/memory_tile_cache.dart';

/// A tile with nothing on it, for one outside the map's data (Radl patch 7).
/// Its own recording each time: clones of one would share a `ui.Picture`,
/// and disposing any of them would dispose it for all. (A recorder only
/// records — and `endRecording` only works — once a canvas is made on it.)
TilePicture _emptyTile() {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder);
  return TilePicture.fromPicture(recorder.endRecording());
}

// todo we need a method to invalidate the tileset
class TileJobQueue {
  final MapModel mapModel;

  MapSize? _size;

  final TileCache _tileCache = MemoryTileCache.create();

  static _CurrentJob? _currentJob;

  StreamSubscription<MapPosition>? _subscription;

  final Subject<TileSet> _tileStream = PublishSubject<TileSet>();

  /// Parallel task queue for tile loading optimization
  late final TaskQueue _tileTaskQueue;

  /// Maximum number of concurrent tile loading operations
  static const int _maxConcurrentTiles = 4;

  /// Stream emission batching timer
  Timer? _batchTimer;
  TileSet? _batchTileset;

  TileJobQueue({required this.mapModel}) {
    _tileTaskQueue = ParallelTaskQueue(_maxConcurrentTiles);

    _subscription = mapModel.positionStream.listen((MapPosition position) {
      if (_currentJob?.tileSet.mapPosition == position) {
        return;
      }
      if (_currentJob?.tileSet.mapPosition.latitude == position.latitude &&
          _currentJob?.tileSet.mapPosition.longitude == position.longitude &&
          _currentJob?.tileSet.mapPosition.zoomlevel == position.zoomlevel &&
          _currentJob?.tileSet.mapPosition.indoorLevel == position.indoorLevel) {
        // Only the scale (pinch) or rotation changed. Re-emit the existing tiles
        // WITHOUT re-rendering — but only while the (scale-aware) tiles needed
        // still fit what we already rendered. PATCH (cycle): otherwise pinching
        // out kept re-emitting the smaller tileset and the margins went blank.
        TileDimension scaledDim = TileHelper.calculateTiles(mapViewPosition: position, screensize: _size!);
        if (_currentJob!.tileDimension.contains(scaledDim)) {
          TileSet tileSet = TileSet(center: _currentJob!.tileSet.center, mapPosition: position);
          tileSet.images.addEntries(_currentJob!.tileSet.images.entries);
          _CurrentJob myJob = _CurrentJob(_currentJob!.tileDimension, tileSet);
          _currentJob = myJob;
          _emitTileSetBatched(_currentJob!.tileSet);
          return;
        }
        // scaled out beyond what we rendered → fall through and render more.
      }
      TileDimension tileDimension = TileHelper.calculateTiles(mapViewPosition: position, screensize: _size!);
      if (_currentJob?.tileDimension.contains(tileDimension) ?? false) {
        if (_currentJob!._done) {
          _emitTileSetBatched(_currentJob!.tileSet);
        } else {
          // PATCH (cycle): a render for these tiles is still running. Instead of
          // dropping this position (which froze a GPS-follow map until the
          // render finished), re-emit the tiles loaded so far — _emitTileSetBatched
          // shifts them to this latest position so the map keeps following.
          if (_currentJob!.tileSet.images.isNotEmpty) {
            _emitTileSetBatched(_currentJob!.tileSet);
          }
          return;
        }
      }
      _currentJob?.abort();
      unawaited(
        _positionEvent(position, tileDimension).catchError((error) {
          print(error);
        }),
      );
    });
  }

  void dispose() {
    _currentJob?.abort();
    _batchTimer?.cancel();
    _subscription?.cancel();
    _tileTaskQueue.cancel();
    _tileStream.close();
    _batchTileset = null;
    _tileCache.dispose();
  }

  /// Sets the current size of the mapview so that we know which and how many tiles we need for the whole view
  void setSize(double width, double height) {
    if (_size == null || _size!.width != width || _size!.height != height) {
      _size = MapSize(width: width, height: height);
      if (mapModel.lastPosition != null) {
        TileDimension tileDimension = TileHelper.calculateTiles(mapViewPosition: mapModel.lastPosition!, screensize: _size!);
        _currentJob?.abort();
        unawaited(
          _positionEvent(mapModel.lastPosition!, tileDimension).catchError((error) {
            print(error);
          }),
        );
      }
      return;
    }
    _size = MapSize(width: width, height: height);
  }

  MapSize? getSize() => _size;

  Future<void> _positionEvent(MapPosition position, TileDimension tileDimension) async {
    // stop if we do not yet have a size of the view
    if (_size == null) return;
    final session = PerformanceProfiler().startSession(category: "TileJobQueue");
    TileSet tileSet = TileSet(center: position.getCenter(), mapPosition: position);
    _CurrentJob myJob = _CurrentJob(tileDimension, tileSet);
    _currentJob = myJob;
    List<Tile> tiles = _createTiles(mapPosition: position, tileDimension: tileDimension);

    // retrieve all available tiles from cache
    for (Tile tile in tiles) {
      try {
        TilePicture? picture = _tileCache.get(tile);
        if (picture != null) tileSet.images[tile] = picture;
      } catch (error) {
        // previous tile generation not yet done or another error occured, check in the second pass
      }
    }
    if (myJob._abort) return;
    if (tileSet.images.isNotEmpty) {
      /// send the available tiles to ui with batching
      _emitTileSetBatched(tileSet);
    }

    // Load missing tiles in parallel using task queue
    final missingTiles = tiles.where((tile) => tileSet.images[tile] == null).toList();
    final futures = <Future<void>>[];

    for (Tile tile in missingTiles) {
      if (myJob._abort) break;

      final future = _tileTaskQueue.add(() async {
        if (myJob._abort) return;

        TilePicture? picture = await _tileCache.getOrProduce(tile, (Tile tile) async {
          try {
            JobResult result = await mapModel.renderer.executeJob(JobRequest(tile));
            if (result.picture == null) {
              return null;
              // print("No picture for tile $tile");
              // return ImageHelper().createNoDataBitmap();
            }
            // make sure the picture is converted to an image
            await result.picture!.convertPictureToImage();
            return result.picture!;
          } catch (error, stacktrace) {
            // error in ecache abort() method. The completer should be checked for isComplete() before injecting an exception
            print(error);
            print(stacktrace);
            rethrow;
          }
        });

        if (myJob._abort) return;
        if (picture != null) {
          tileSet.images[tile] = picture;
          _emitTileSetBatched(tileSet);
        } else {
          // Radl patch 7: empty, not ImageHelper's grey frame with a red
          // "No data available" — the view's background shows instead. And
          // emitted like a rendered tile: upstream didn't, so a view wholly
          // outside the map was never emitted and the screen kept showing
          // the last place's tiles, drawn as if the camera were still there.
          tileSet.images[tile] = _emptyTile();
          _emitTileSetBatched(tileSet);
        }
      });

      futures.add(future);
    }

    // Wait for all tile loading to complete
    await Future.wait(futures);

    if (!myJob._abort) {
      myJob._done = true;
      // Start prefetching neighboring tiles
      //_prefetchNeighboringTiles(position, tileDimension);
    }
    session.complete();
  }

  Stream<TileSet> get tileStream => _tileStream.stream;

  /// Emit tile set with batching to reduce stream emissions
  void _emitTileSetBatched(TileSet tileSet) {
    // PATCH (cycle): present the already-loaded tiles shifted to the LATEST
    // requested position so a continuously-moving map (GPS follow) pans smoothly
    // within the loaded margin — even while a render started for an older
    // position is still completing. Upstream emitted the tileset with the
    // render's (older) center, so the view stayed frozen until the center
    // crossed a tile boundary (~one tile ≈ hundreds of metres), then jumped.
    // TransformWidget shifts tiles by (tileSet.center - position.getCenter()),
    // and the loaded tiles already cover the margin, so this is just a cheap
    // re-projection of the same images. Only shift within the same zoom level
    // (a zoom change needs freshly rendered tiles anyway).
    final MapPosition? latest = mapModel.lastPosition;
    if (latest != null &&
        latest != tileSet.mapPosition &&
        latest.zoomlevel == tileSet.mapPosition.zoomlevel) {
      final TileSet shifted = TileSet(center: tileSet.center, mapPosition: latest);
      shifted.images.addEntries(tileSet.images.entries);
      tileSet = shifted;
    }
    _batchTileset = tileSet;
    // Set new timer for batching
    _batchTimer ??= Timer(const Duration(milliseconds: 16), () {
      // ~60fps
      _batchTimer = null;
      if (_batchTileset != null && !_tileStream.isClosed) {
        _tileStream.add(_batchTileset!);
      }
    });
  }

  ///
  /// Get all tiles needed for a given view. The tiles are in the order where it makes most sense for
  /// the user (tile in the middle should be created first
  ///
  List<Tile> _createTiles({required MapPosition mapPosition, required TileDimension tileDimension}) {
    int zoomLevel = mapPosition.zoomlevel;
    int indoorLevel = mapPosition.indoorLevel;
    Mappoint center = mapPosition.getCenter();
    // shift the center to the left-upper corner of a tile since we will calculate the distance to the left-upper corners of each tile
    MappointRelative relative = center.offset(Mappoint(MapsforgeSettingsMgr().tileSize / 2, MapsforgeSettingsMgr().tileSize / 2));
    Map<Tile, double> tileMap = <Tile, double>{};
    for (int tileY = tileDimension.top; tileY <= tileDimension.bottom; ++tileY) {
      for (int tileX = tileDimension.left; tileX <= tileDimension.right; ++tileX) {
        Tile tile = Tile(tileX, tileY, zoomLevel, indoorLevel);
        Mappoint leftUpper = tile.getLeftUpper();
        // Replace pow() with multiplication for better performance
        double dx = leftUpper.x - relative.dx;
        double dy = leftUpper.y - relative.dy;
        tileMap[tile] = dx * dx + dy * dy;
      }
    }
    //_log.info("$tileTop, $tileBottom, sort ${tileMap.length} items");

    List<Tile> sortedKeys = tileMap.keys.toList(growable: false)..sort((k1, k2) => tileMap[k1]!.compareTo(tileMap[k2]!));

    return sortedKeys;
  }
}

//////////////////////////////////////////////////////////////////////////////

class _CurrentJob {
  final TileDimension tileDimension;

  final TileSet tileSet;

  bool _done = false;

  bool _abort = false;

  _CurrentJob(this.tileDimension, this.tileSet);

  void abort() => _abort = true;
}
