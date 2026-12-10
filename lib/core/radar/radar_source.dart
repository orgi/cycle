import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'cloud_geotiff.dart';
import 'radar_frame.dart';
import 'radar_palette.dart';

/// The radar couldn't be reached (no connection, timeout, server error) — as
/// opposed to a frame that simply isn't published yet.
class RadarUnreachable implements Exception {
  const RadarUnreachable(this.reason);
  final String reason;
  @override
  String toString() => 'RadarUnreachable($reason)';
}

/// Where radar frames come from. Behind an interface so tests and the emulator
/// GUI test use a fake.
abstract class RadarSource {
  /// The header of the frame observed at [time] (UTC), or null if there is
  /// none (not published yet, or expired). Throws [RadarUnreachable].
  Future<CloudGeoTiff?> header(DateTime time);

  /// One tile of that frame, packed (`radarLevelsOf`). Throws
  /// [RadarUnreachable].
  Future<Uint8List> tile(DateTime time, CloudGeoTiff image, RadarTileKey key);
}

/// OPERA, EUMETNET's European radar composite: one picture every 5 minutes
/// (1 km, maximum reflectivity "DBZH"), published as a cloud-optimised GeoTIFF
/// about 4 minutes after the observation time and kept for 24 hours. Free,
/// no account (CC BY 4.0).
///
/// The file name follows from the clock, so no listing call is needed. A
/// whole file is ~4 MB; only its header (first 16 KB) and the 512 × 512 km
/// tiles around the rider are downloaded, with HTTP range requests — a few
/// to ~200 KB per picture, depending on how much rain there is.
class OperaRadarSource implements RadarSource {
  OperaRadarSource({http.Client? client, Uri? base})
      : _client = client ?? http.Client(),
        _base = base ?? defaultBase;

  /// EUMETNET's open radar data cache (24 hours).
  static final Uri defaultBase =
      Uri.parse('https://s3.r1.cloud.eumetsat.int/openradar-24h/');

  static const _headerBytes = 16 * 1024;
  static const _maxHeaderBytes = 256 * 1024;
  static const _timeout = Duration(seconds: 20);

  final http.Client _client;
  final Uri _base;

  /// The file of the frame observed at [time] (UTC), e.g.
  /// `2026/12/09/OPERA/COMP/OPERA@20261209T2035@0@DBZH.tiff`.
  static String pathOf(DateTime time) {
    final t = time.toUtc();
    String two(int v) => v.toString().padLeft(2, '0');
    final day = '${t.year}/${two(t.month)}/${two(t.day)}';
    final stamp = '${t.year}${two(t.month)}${two(t.day)}T${two(t.hour)}${two(t.minute)}';
    return '$day/OPERA/COMP/OPERA@$stamp@0@DBZH.tiff';
  }

  Uri uriOf(DateTime time) => _base.resolve(pathOf(time));

  @override
  Future<CloudGeoTiff?> header(DateTime time) async {
    var length = _headerBytes;
    while (true) {
      final bytes = await _range(uriOf(time), 0, length);
      if (bytes == null) return null;
      try {
        return parseCloudGeoTiff(bytes);
      } on CogNeedsMoreBytes catch (e) {
        // A short answer means the file ended; asking again won't help.
        if (bytes.length < length || e.needed > _maxHeaderBytes) {
          throw const FormatException('Radar file header is too long');
        }
        length = (e.needed + 4095) ~/ 4096 * 4096;
      }
    }
  }

  @override
  Future<Uint8List> tile(
      DateTime time, CloudGeoTiff image, RadarTileKey key) async {
    final level = image.levels[key.level];
    final offset = level.tileOffsets[key.index];
    final count = level.tileByteCounts[key.index];
    final bytes = await _range(uriOf(time), offset, count);
    if (bytes == null || bytes.length < count) {
      throw const RadarUnreachable('tile missing');
    }
    final samples = decodeCogTile(image, level, bytes);
    return radarLevelsOf(samples, noData: image.noData);
  }

  /// [length] bytes of [uri] from [start]; null if the file doesn't exist.
  Future<Uint8List?> _range(Uri uri, int start, int length) async {
    final http.Response response;
    try {
      response = await _client.get(uri, headers: {
        'Range': 'bytes=$start-${start + length - 1}',
      }).timeout(_timeout);
    } on TimeoutException {
      throw const RadarUnreachable('timeout');
    } on SocketException catch (e) {
      throw RadarUnreachable(e.message);
    } on http.ClientException catch (e) {
      throw RadarUnreachable(e.message);
    } on HandshakeException catch (e) {
      throw RadarUnreachable(e.message);
    }
    switch (response.statusCode) {
      case 206:
        return response.bodyBytes;
      case 200:
        // A server ignoring the range sends the whole file.
        final body = response.bodyBytes;
        if (start >= body.length) return Uint8List(0);
        return Uint8List.sublistView(
            body, start, (start + length).clamp(0, body.length));
      // The bucket answers 403 (not 404) for a missing key without listing
      // rights; either way the frame isn't there.
      case 403 || 404:
        return null;
      default:
        throw RadarUnreachable('HTTP ${response.statusCode}');
    }
  }
}

/// The observation times of the newest frames that may exist at [now],
/// newest first: OPERA's 5-minute slots, starting [latency] back (a frame
/// takes ~4 minutes to appear).
List<DateTime> radarCandidateTimes(
  DateTime now, {
  int count = 6,
  Duration latency = const Duration(minutes: 3),
}) {
  final t = now.toUtc().subtract(latency);
  final slot = DateTime.utc(t.year, t.month, t.day, t.hour, t.minute - t.minute % 5);
  return [for (var i = 0; i < count; i++) slot.subtract(Duration(minutes: 5 * i))];
}
