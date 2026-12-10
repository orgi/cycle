import 'dart:io' show zlib;
import 'dart:typed_data';

import 'laea_projection.dart';

/// The header bytes given to [parseCloudGeoTiff] end before everything the
/// header needs: read the file's first [needed] bytes and try again.
class CogNeedsMoreBytes implements Exception {
  const CogNeedsMoreBytes(this.needed);
  final int needed;
  @override
  String toString() => 'CogNeedsMoreBytes($needed)';
}

/// One resolution of a tiled GeoTIFF: the full image, or an overview.
class CogLevel {
  const CogLevel({
    required this.width,
    required this.height,
    required this.tileWidth,
    required this.tileHeight,
    required this.tileOffsets,
    required this.tileByteCounts,
  });

  final int width;
  final int height;
  final int tileWidth;
  final int tileHeight;

  /// File offset and length of each tile, row by row.
  final List<int> tileOffsets;
  final List<int> tileByteCounts;

  int get tilesAcross => (width + tileWidth - 1) ~/ tileWidth;
  int get tilesDown => (height + tileHeight - 1) ~/ tileHeight;
}

/// What Radl needs of a cloud-optimised GeoTIFF (COG): its tiled levels, how
/// pixels map to projected coordinates, and its projection — enough to fetch
/// and decode only the tiles around the rider with HTTP range requests.
///
/// Deliberately narrow: classic (not Big) TIFF, tiled, chunky pixels, 32-bit
/// float samples, no or Deflate compression without a predictor, and the
/// Lambert azimuthal equal-area projection — what the OPERA radar composite
/// is. Anything else is a [FormatException], so a changed file format shows as
/// "no radar" instead of a wrong picture.
class CloudGeoTiff {
  const CloudGeoTiff({
    required this.levels,
    required this.samplesPerPixel,
    required this.littleEndian,
    required this.compression,
    required this.originX,
    required this.originY,
    required this.pixelSizeX,
    required this.pixelSizeY,
    required this.projection,
    required this.noData,
  });

  /// [0] is the full resolution, then the overviews, coarsest last.
  final List<CogLevel> levels;
  final int samplesPerPixel;
  final bool littleEndian;

  /// 1 = none, 8 / 32946 = Deflate.
  final int compression;

  /// Projected coordinates of the top-left corner of the full-resolution
  /// image, and its pixel size in metres.
  final double originX;
  final double originY;
  final double pixelSizeX;
  final double pixelSizeY;

  final LaeaProjection projection;

  /// The "no data" sample value (outside the radar coverage), if declared.
  final double? noData;

  /// Pixel size of [level] in metres. An overview's pixels cover the same
  /// extent with fewer pixels (GDAL: extent / width, not a power of two).
  double pixelSizeXOf(int level) =>
      pixelSizeX * levels[0].width / levels[level].width;
  double pixelSizeYOf(int level) =>
      pixelSizeY * levels[0].height / levels[level].height;
}

// TIFF tags used.
const _imageWidth = 256,
    _imageLength = 257,
    _bitsPerSample = 258,
    _compression = 259,
    _samplesPerPixel = 277,
    _planarConfig = 284,
    _predictor = 317,
    _tileWidth = 322,
    _tileLength = 323,
    _tileOffsets = 324,
    _tileByteCounts = 325,
    _sampleFormat = 339,
    _modelPixelScale = 33550,
    _modelTiepoint = 33922,
    _geoKeyDirectory = 34735,
    _geoDoubleParams = 34736,
    _gdalNoData = 42113;

// GeoKeys used.
const _keyCoordTrans = 3075,
    _keyNatOriginLong = 3080,
    _keyNatOriginLat = 3081,
    _keyFalseEasting = 3082,
    _keyFalseNorthing = 3083,
    _keyCenterLong = 3088,
    _keyCenterLat = 3089,
    _keySemiMajor = 2057,
    _keyInvFlattening = 2059;

/// GeoTIFF's code for the Lambert azimuthal equal-area projection.
const _ctLambertAzimEqualArea = 10;

/// Parses the header of a COG from its first bytes. Throws
/// [CogNeedsMoreBytes] when [bytes] ends too early, [FormatException] for a
/// file this reader doesn't handle.
CloudGeoTiff parseCloudGeoTiff(Uint8List bytes) {
  final r = _Reader(bytes);
  if (bytes.length < 8) throw const CogNeedsMoreBytes(8);
  final order = String.fromCharCodes(bytes.sublist(0, 2));
  if (order != 'II' && order != 'MM') {
    throw const FormatException('Not a TIFF file');
  }
  r.little = order == 'II';
  final magic = r.u16(2);
  if (magic == 43) throw const FormatException('BigTIFF is not supported');
  if (magic != 42) throw const FormatException('Not a TIFF file');

  final ifds = <Map<int, _Entry>>[];
  var offset = r.u32(4);
  while (offset != 0) {
    if (ifds.length > 32) throw const FormatException('Too many images');
    final count = r.u16(offset);
    final entries = <int, _Entry>{};
    for (var i = 0; i < count; i++) {
      final at = offset + 2 + i * 12;
      entries[r.u16(at)] = _Entry(r.u16(at + 2), r.u32(at + 4), at + 8);
    }
    ifds.add(entries);
    offset = r.u32(offset + 2 + count * 12);
  }
  if (ifds.isEmpty) throw const FormatException('No image');

  final main = ifds.first;
  int one(Map<int, _Entry> ifd, int tag, {int? orElse}) {
    final e = ifd[tag];
    if (e == null) {
      if (orElse != null) return orElse;
      throw FormatException('Missing TIFF tag $tag');
    }
    return r.ints(e).first;
  }

  final compression = one(main, _compression, orElse: 1);
  if (compression != 1 && compression != 8 && compression != 32946) {
    throw FormatException('Unsupported compression $compression');
  }
  if (one(main, _predictor, orElse: 1) != 1) {
    throw const FormatException('Predictors are not supported');
  }
  if (one(main, _planarConfig, orElse: 1) != 1) {
    throw const FormatException('Planar images are not supported');
  }
  final samples = one(main, _samplesPerPixel, orElse: 1);
  final bits = main[_bitsPerSample] == null
      ? const [1]
      : r.ints(main[_bitsPerSample]!);
  final formats = main[_sampleFormat] == null
      ? const [1]
      : r.ints(main[_sampleFormat]!);
  if (bits.any((b) => b != 32) || formats.any((f) => f != 3)) {
    throw const FormatException('Only 32-bit float samples are supported');
  }

  final levels = <CogLevel>[];
  for (final ifd in ifds) {
    if (ifd[_tileOffsets] == null) {
      throw const FormatException('Only tiled images are supported');
    }
    levels.add(CogLevel(
      width: one(ifd, _imageWidth),
      height: one(ifd, _imageLength),
      tileWidth: one(ifd, _tileWidth),
      tileHeight: one(ifd, _tileLength),
      tileOffsets: r.ints(ifd[_tileOffsets]!),
      tileByteCounts: r.ints(ifd[_tileByteCounts]!),
    ));
  }
  for (final l in levels) {
    if (l.tileOffsets.length != l.tilesAcross * l.tilesDown ||
        l.tileByteCounts.length != l.tileOffsets.length) {
      throw const FormatException('Tile table does not match the image');
    }
  }

  final scale = main[_modelPixelScale] == null
      ? throw const FormatException('Missing pixel scale')
      : r.doubles(main[_modelPixelScale]!);
  final tie = main[_modelTiepoint] == null
      ? throw const FormatException('Missing tie point')
      : r.doubles(main[_modelTiepoint]!);
  final originX = tie[3] - tie[0] * scale[0];
  final originY = tie[4] + tie[1] * scale[1];

  final projection = _projection(r, main);

  double? noData;
  final nd = main[_gdalNoData];
  if (nd != null) noData = double.tryParse(r.ascii(nd).trim());

  return CloudGeoTiff(
    levels: levels,
    samplesPerPixel: samples,
    littleEndian: r.little,
    compression: compression,
    originX: originX,
    originY: originY,
    pixelSizeX: scale[0],
    pixelSizeY: scale[1],
    projection: projection,
    noData: noData,
  );
}

LaeaProjection _projection(_Reader r, Map<int, _Entry> main) {
  final dir = main[_geoKeyDirectory];
  if (dir == null) throw const FormatException('Missing GeoKeys');
  final keys = r.ints(dir);
  final doubles = main[_geoDoubleParams] == null
      ? const <double>[]
      : r.doubles(main[_geoDoubleParams]!);
  final values = <int, double>{};
  final count = keys[3];
  for (var i = 0; i < count; i++) {
    final at = 4 + i * 4;
    if (at + 3 >= keys.length) break;
    final id = keys[at], location = keys[at + 1], offset = keys[at + 3];
    if (location == 0) {
      values[id] = offset.toDouble();
    } else if (location == _geoDoubleParams && offset < doubles.length) {
      values[id] = doubles[offset];
    }
  }
  if (values[_keyCoordTrans] != _ctLambertAzimEqualArea) {
    throw const FormatException(
        'Only the Lambert azimuthal equal-area projection is supported');
  }
  final lat = values[_keyCenterLat] ?? values[_keyNatOriginLat];
  final lon = values[_keyCenterLong] ?? values[_keyNatOriginLong];
  if (lat == null || lon == null) {
    throw const FormatException('Missing projection centre');
  }
  return LaeaProjection(
    centerLatitude: lat,
    centerLongitude: lon,
    falseEasting: values[_keyFalseEasting] ?? 0,
    falseNorthing: values[_keyFalseNorthing] ?? 0,
    semiMajorAxis: values[_keySemiMajor] ?? 6378137.0,
    inverseFlattening: values[_keyInvFlattening] ?? 298.257223563,
  );
}

/// Decodes one tile (its bytes as stored in the file) of [level] into the
/// first sample of every pixel, row by row, `tileWidth × tileHeight` values
/// (edge tiles are padded to full size in the file, too).
Float32List decodeCogTile(CloudGeoTiff tiff, CogLevel level, Uint8List data) {
  final raw = tiff.compression == 1
      ? data
      : Uint8List.fromList(zlib.decode(data));
  final pixels = level.tileWidth * level.tileHeight;
  final stride = 4 * tiff.samplesPerPixel;
  if (raw.length < pixels * stride) {
    throw const FormatException('Tile is shorter than expected');
  }
  final view = ByteData.sublistView(raw);
  final endian = tiff.littleEndian ? Endian.little : Endian.big;
  final out = Float32List(pixels);
  for (var i = 0; i < pixels; i++) {
    out[i] = view.getFloat32(i * stride, endian);
  }
  return out;
}

class _Entry {
  const _Entry(this.type, this.count, this.valueAt);
  final int type;
  final int count;

  /// Where the value (≤ 4 bytes) or the offset to it is.
  final int valueAt;
}

class _Reader {
  _Reader(this.bytes) : data = ByteData.sublistView(bytes);
  final Uint8List bytes;
  final ByteData data;
  bool little = true;

  Endian get _e => little ? Endian.little : Endian.big;

  void _need(int end) {
    if (end > bytes.length) throw CogNeedsMoreBytes(end);
  }

  int u16(int at) {
    _need(at + 2);
    return data.getUint16(at, _e);
  }

  int u32(int at) {
    _need(at + 4);
    return data.getUint32(at, _e);
  }

  static int _size(int type) => switch (type) {
        1 || 2 || 6 || 7 => 1,
        3 || 8 => 2,
        4 || 9 || 11 => 4,
        5 || 10 || 12 => 8,
        _ => throw FormatException('Unknown TIFF type $type'),
      };

  int _start(_Entry e) {
    final size = _size(e.type) * e.count;
    final start = size <= 4 ? e.valueAt : u32(e.valueAt);
    _need(start + size);
    return start;
  }

  List<int> ints(_Entry e) {
    final start = _start(e);
    return List<int>.generate(e.count, (i) => switch (e.type) {
          1 || 7 => data.getUint8(start + i),
          3 => data.getUint16(start + i * 2, _e),
          4 => data.getUint32(start + i * 4, _e),
          _ => throw FormatException('TIFF type ${e.type} is not an integer'),
        });
  }

  List<double> doubles(_Entry e) {
    if (e.type != 12) throw const FormatException('Expected doubles');
    final start = _start(e);
    return List<double>.generate(
        e.count, (i) => data.getFloat64(start + i * 8, _e));
  }

  String ascii(_Entry e) {
    final start = _start(e);
    return String.fromCharCodes(
        bytes.sublist(start, start + e.count).takeWhile((c) => c != 0));
  }
}
