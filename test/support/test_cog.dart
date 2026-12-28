import 'dart:io' show zlib;
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// Builds a small cloud-optimised GeoTIFF laid out like OPERA's radar
/// composite: little-endian classic TIFF, tiled, two float32 samples per
/// pixel (the value + quality), Deflate, overviews, Lambert azimuthal
/// equal-area GeoKeys, GDAL no-data.
///
/// [sample] gives the full-resolution value at (col, row) — the surface rain
/// rate in mm/h, as in the RATE product the app reads; overviews
/// take the nearest full-resolution pixel (like OPERA's, GDAL "NEAREST").
/// [gap] puts that many bytes between the image headers and their tables, to
/// make a header longer than the first range request.
Uint8List buildTestCog({
  int width = 64,
  int height = 48,
  int tile = 16,
  int overviews = 2,
  double pixelSize = 1000,
  double originX = 0,
  double originY = 0,
  double centerLat = 55,
  double centerLon = 10,
  double falseEasting = 1950000,
  double falseNorthing = -2100000,
  double noData = -9999000,
  int coordTransform = 10,
  int gap = 0,
  required double Function(int col, int row) sample,
}) {
  final sizes = <(int, int)>[(width, height)];
  for (var i = 1; i <= overviews; i++) {
    sizes.add(((width + (1 << i) - 1) >> i, (height + (1 << i) - 1) >> i));
  }

  // Tile data per level.
  final levelTiles = <List<Uint8List>>[];
  for (final (w, h) in sizes) {
    final across = (w + tile - 1) ~/ tile, down = (h + tile - 1) ~/ tile;
    final tiles = <Uint8List>[];
    for (var ty = 0; ty < down; ty++) {
      for (var tx = 0; tx < across; tx++) {
        final raw = ByteData(tile * tile * 8);
        for (var y = 0; y < tile; y++) {
          for (var x = 0; x < tile; x++) {
            final col = tx * tile + x, row = ty * tile + y;
            double v = noData, q = noData;
            if (col < w && row < h) {
              v = sample(col * width ~/ w, row * height ~/ h);
              q = 0;
            }
            final o = (y * tile + x) * 8;
            raw.setFloat32(o, v, Endian.little);
            raw.setFloat32(o + 4, q, Endian.little);
          }
        }
        tiles.add(Uint8List.fromList(zlib.encode(raw.buffer.asUint8List())));
      }
    }
    levelTiles.add(tiles);
  }

  final doubles = [centerLat, centerLon, falseEasting, falseNorthing,
      298.257223563, 6378137.0];
  final geoKeys = [
    1, 1, 0, 8, //
    1024, 0, 1, 1,
    3075, 0, 1, coordTransform,
    3082, 34736, 1, 2,
    3083, 34736, 1, 3,
    3088, 34736, 1, 1,
    3089, 34736, 1, 0,
    2057, 34736, 1, 5,
    2059, 34736, 1, 4,
  ];
  final noDataText = '${noData.toInt()}\u0000';

  // Entries per level: (tag, type, values). Values: List<int> or List<double>
  // or String. Large values go to the data area.
  final ifds = <List<(int, int, Object)>>[];
  for (var l = 0; l < sizes.length; l++) {
    final (w, h) = sizes[l];
    final n = levelTiles[l].length;
    ifds.add([
      if (l > 0) (254, 4, [1]),
      (256, 3, [w]),
      (257, 3, [h]),
      (258, 3, [32, 32]),
      (259, 3, [8]),
      (262, 3, [1]),
      (277, 3, [2]),
      (284, 3, [1]),
      (317, 3, [1]),
      (322, 3, [tile]),
      (323, 3, [tile]),
      (324, 4, List<int>.filled(n, 0)), // offsets, patched below
      (325, 4, [for (final t in levelTiles[l]) t.length]),
      (338, 3, [0]),
      (339, 3, [3, 3]),
      if (l == 0) ...[
        (33550, 12, [pixelSize, pixelSize, 0.0]),
        (33922, 12, [0.0, 0.0, 0.0, originX, originY, 0.0]),
        (34735, 3, geoKeys),
        (34736, 12, doubles),
        (42113, 2, noDataText),
      ],
    ]);
  }

  int sizeOf(int type) => switch (type) { 2 => 1, 3 => 2, 4 => 4, _ => 8 };
  int countOf(Object v) => v is String ? v.length : (v as List).length;

  // Layout: header, IFDs, gap, data area, tiles.
  var pos = 8;
  final ifdAt = <int>[];
  for (final ifd in ifds) {
    ifdAt.add(pos);
    pos += 2 + ifd.length * 12 + 4;
  }
  pos += gap;
  final dataAt = <(int, int), int>{};
  for (var l = 0; l < ifds.length; l++) {
    for (var e = 0; e < ifds[l].length; e++) {
      final (_, type, v) = ifds[l][e];
      final size = sizeOf(type) * countOf(v);
      if (size > 4) {
        dataAt[(l, e)] = pos;
        pos += size + (size.isOdd ? 1 : 0);
      }
    }
  }
  final tileAt = <List<int>>[];
  for (final tiles in levelTiles) {
    final at = <int>[];
    for (final t in tiles) {
      at.add(pos);
      pos += t.length;
    }
    tileAt.add(at);
  }
  for (var l = 0; l < ifds.length; l++) {
    final i = ifds[l].indexWhere((e) => e.$1 == 324);
    ifds[l][i] = (324, 4, tileAt[l]);
  }

  final out = ByteData(pos);
  out.setUint8(0, 0x49);
  out.setUint8(1, 0x49);
  out.setUint16(2, 42, Endian.little);
  out.setUint32(4, ifdAt.first, Endian.little);

  void put(int at, int type, Object v) {
    if (v is String) {
      for (var i = 0; i < v.length; i++) {
        out.setUint8(at + i, v.codeUnitAt(i));
      }
      return;
    }
    final list = v as List;
    for (var i = 0; i < list.length; i++) {
      switch (type) {
        case 3:
          out.setUint16(at + i * 2, list[i] as int, Endian.little);
        case 4:
          out.setUint32(at + i * 4, list[i] as int, Endian.little);
        default:
          out.setFloat64(at + i * 8, (list[i] as num).toDouble(), Endian.little);
      }
    }
  }

  for (var l = 0; l < ifds.length; l++) {
    var p = ifdAt[l];
    out.setUint16(p, ifds[l].length, Endian.little);
    p += 2;
    for (var e = 0; e < ifds[l].length; e++) {
      final (tag, type, v) = ifds[l][e];
      out.setUint16(p, tag, Endian.little);
      out.setUint16(p + 2, type, Endian.little);
      out.setUint32(p + 4, countOf(v), Endian.little);
      final at = dataAt[(l, e)];
      if (at != null) {
        out.setUint32(p + 8, at, Endian.little);
        put(at, type, v);
      } else {
        put(p + 8, type, v);
      }
      p += 12;
    }
    out.setUint32(p, l + 1 < ifds.length ? ifdAt[l + 1] : 0, Endian.little);
  }
  for (var l = 0; l < levelTiles.length; l++) {
    for (var t = 0; t < levelTiles[l].length; t++) {
      final bytes = levelTiles[l][t];
      out.buffer.asUint8List().setRange(
          tileAt[l][t], tileAt[l][t] + bytes.length, bytes);
    }
  }
  return out.buffer.asUint8List();
}

/// An HTTP client serving [files] (by URL path) with range requests, the way
/// the radar's S3 bucket does: 206 with the asked range, 403 for a missing
/// file. Every request is recorded in [log] as "path bytes=a-b".
MockClient rangeServingClient(
  Map<String, Uint8List> files, {
  List<String>? log,
  bool ignoreRange = false,
}) {
  return MockClient((request) async {
    final path = request.url.path;
    final range = request.headers['Range'];
    log?.add('$path $range');
    final body = files.entries
        .where((e) => path.endsWith(e.key))
        .map((e) => e.value)
        .firstOrNull;
    if (body == null) return http.Response('AccessDenied', 403);
    if (ignoreRange || range == null) return http.Response.bytes(body, 200);
    final m = RegExp(r'bytes=(\d+)-(\d+)').firstMatch(range)!;
    final start = int.parse(m.group(1)!);
    final end = int.parse(m.group(2)!).clamp(0, body.length - 1);
    return http.Response.bytes(body.sublist(start, end + 1), 206);
  });
}

/// Builds a small GeoTIFF on a WGS 84 latitude/longitude grid, laid out like
/// DWD's map server answers a WCS request: big-endian classic TIFF, one
/// float32 sample per pixel, tiled ([tile]) or in strips of [rowsPerStrip],
/// Deflate or none, a model transformation (or a tie point and pixel scale
/// with [transform] off), GDAL no-data. [sample] gives the value at
/// (col, row).
Uint8List buildTestGeographicTiff({
  int width = 20,
  int height = 10,
  double west = 11.0,
  double north = 48.5,
  double lonStep = 0.013,
  double latStep = 0.009,
  int? tile = 16,
  int rowsPerStrip = 4,
  bool deflate = true,
  bool transform = true,
  bool littleEndian = false,
  int modelType = 2,
  int geographicType = 4326,
  String noData = '4.294967296E9',
  required double Function(int col, int row) sample,
}) {
  final e = littleEndian ? Endian.little : Endian.big;
  // The image's chunks: tiles (padded to full size) or strips.
  final chunks = <Uint8List>[];
  void addChunk(int x0, int y0, int w, int h) {
    final raw = ByteData(w * h * 4);
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w; x++) {
        final col = x0 + x, row = y0 + y;
        final v = col < width && row < height ? sample(col, row) : 0.0;
        raw.setFloat32((y * w + x) * 4, v, e);
      }
    }
    final bytes = raw.buffer.asUint8List();
    chunks.add(deflate ? Uint8List.fromList(zlib.encode(bytes)) : bytes);
  }

  if (tile != null) {
    for (var ty = 0; ty * tile < height; ty++) {
      for (var tx = 0; tx * tile < width; tx++) {
        addChunk(tx * tile, ty * tile, tile, tile);
      }
    }
  } else {
    for (var y = 0; y < height; y += rowsPerStrip) {
      addChunk(0, y, width, rowsPerStrip.clamp(0, height - y));
    }
  }
  final entries = <(int, int, Object)>[
    (256, 3, [width]),
    (257, 3, [height]),
    (258, 3, [32]),
    (259, 3, [deflate ? 8 : 1]),
    (262, 3, [1]),
    (277, 3, [1]),
    (284, 3, [1]),
    if (tile != null) ...[
      (322, 3, [tile]),
      (323, 3, [tile]),
      (324, 4, List<int>.filled(chunks.length, 0)),
      (325, 4, [for (final c in chunks) c.length]),
    ] else ...[
      (273, 4, List<int>.filled(chunks.length, 0)),
      (278, 3, [rowsPerStrip]),
      (279, 4, [for (final c in chunks) c.length]),
    ],
    (339, 3, [3]),
    if (!transform) ...[
      (33550, 12, [lonStep, latStep, 0.0]),
      (33922, 12, [0.0, 0.0, 0.0, west, north, 0.0]),
    ],
    if (transform)
      (34264, 12, [
        lonStep, 0.0, 0.0, west, //
        0.0, -latStep, 0.0, north,
        0.0, 0.0, 0.0, 0.0,
        0.0, 0.0, 0.0, 1.0,
      ]),
    (34735, 3, [1, 1, 0, 3, 1024, 0, 1, modelType, 1025, 0, 1, 1, 2048, 0, 1,
        geographicType]),
    (42113, 2, '$noData\u0000'),
  ];
  int sizeOf(int type) => switch (type) { 2 => 1, 3 => 2, 4 => 4, _ => 8 };
  int countOf(Object v) => v is String ? v.length : (v as List).length;

  var pos = 8 + 2 + entries.length * 12 + 4;
  final dataAt = <int, int>{};
  for (var i = 0; i < entries.length; i++) {
    final (_, type, v) = entries[i];
    final size = sizeOf(type) * countOf(v);
    if (size > 4) {
      dataAt[i] = pos;
      pos += size + (size.isOdd ? 1 : 0);
    }
  }
  final chunkAt = <int>[];
  for (final c in chunks) {
    chunkAt.add(pos);
    pos += c.length;
  }
  final offsetsTag = tile != null ? 324 : 273;
  final oi = entries.indexWhere((x) => x.$1 == offsetsTag);
  entries[oi] = (offsetsTag, 4, chunkAt);

  final out = ByteData(pos);
  out.setUint8(0, littleEndian ? 0x49 : 0x4D);
  out.setUint8(1, littleEndian ? 0x49 : 0x4D);
  out.setUint16(2, 42, e);
  out.setUint32(4, 8, e);
  void put(int at, int type, Object v) {
    if (v is String) {
      for (var i = 0; i < v.length; i++) {
        out.setUint8(at + i, v.codeUnitAt(i));
      }
      return;
    }
    final list = v as List;
    for (var i = 0; i < list.length; i++) {
      switch (type) {
        case 3:
          out.setUint16(at + i * 2, list[i] as int, e);
        case 4:
          out.setUint32(at + i * 4, list[i] as int, e);
        default:
          out.setFloat64(at + i * 8, (list[i] as num).toDouble(), e);
      }
    }
  }

  var p = 8;
  out.setUint16(p, entries.length, e);
  p += 2;
  for (var i = 0; i < entries.length; i++) {
    final (tag, type, v) = entries[i];
    out.setUint16(p, tag, e);
    out.setUint16(p + 2, type, e);
    out.setUint32(p + 4, countOf(v), e);
    final at = dataAt[i];
    if (at != null) {
      out.setUint32(p + 8, at, e);
      put(at, type, v);
    } else {
      put(p + 8, type, v);
    }
    p += 12;
  }
  out.setUint32(p, 0, e);
  for (var i = 0; i < chunks.length; i++) {
    out.buffer.asUint8List().setRange(
      chunkAt[i],
      chunkAt[i] + chunks[i].length,
      chunks[i],
    );
  }
  return out.buffer.asUint8List();
}
