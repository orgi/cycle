import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'cloud_geotiff.dart';
import 'radar_frame.dart';
import 'radar_grid.dart';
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
  RadarProvider get provider;

  /// The newest frame out at [now]: its observation time (UTC) and grid —
  /// null if there's none, or none newer than [after]. Throws
  /// [RadarUnreachable], or [FormatException] for an answer it can't read.
  Future<({DateTime time, RadarGrid grid})?> newest(
    DateTime now, {
    DateTime? after,
  });

  /// One tile of the frame of [time], packed (`radarLevelsOf`) — for a
  /// forecast ([RadarProvider.forecastRange]), the one made from the
  /// picture of [issued]. Throws [RadarUnreachable] or [FormatException].
  Future<Uint8List> tile(
    DateTime time,
    RadarGrid grid,
    RadarTileKey key, {
    DateTime? issued,
  });
}

/// OPERA, EUMETNET's European radar composite: its surface rain rate
/// ("RATE", mm/h on a 2 km grid), one picture every 15 minutes, published
/// as a cloud-optimised GeoTIFF about 12 minutes after the observation time
/// and kept for 24 hours. Free, no account (CC BY 4.0).
///
/// **Not the maximum reflectivity ("DBZH")**, which Radl drew until 0.29.0:
/// every 5 minutes and out after 4, but the strongest echo anywhere in the
/// air above a place — in winter that's precipitation aloft that never
/// reaches the ground (and the melting layer's bright band). On 14 Dec 2026
/// it showed rain over all of Munich while DWD's radar, and RATE, had it dry
/// 15-20 km away; RATE's extent matched DWD's town by town.
///
/// RATE ("OPERA NIMBUS instantaneous rain rate composite") is the composite's
/// reflectivity read with Marshall-Palmer — its metadata says `zr_a` 200,
/// `zr_b` 1.6, the relation the colour classes and the snow conversion use —
/// so packing it back into reflectivity levels ([radarLevelsOfRate]) gives
/// the reflectivity it was made from, to the levels' 0.5 dBZ.
///
/// The file name follows from the clock, so no listing call is needed. A
/// whole file is ~2 MB; only its header (first 16 KB) and the 512 × 512
/// pixel tiles around the rider are downloaded, with HTTP range requests —
/// a few to ~200 KB per picture, depending on how much rain there is.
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
  /// `2026/12/14/OPERA/COMP/OPERA@20261214T0515@0@RATE.tiff`.
  static String pathOf(DateTime time) {
    final t = time.toUtc();
    String two(int v) => v.toString().padLeft(2, '0');
    final day = '${t.year}/${two(t.month)}/${two(t.day)}';
    final stamp = '${t.year}${two(t.month)}${two(t.day)}T${two(t.hour)}${two(t.minute)}';
    return '$day/OPERA/COMP/OPERA@$stamp@0@RATE.tiff';
  }

  Uri uriOf(DateTime time) => _base.resolve(pathOf(time));

  @override
  RadarProvider get provider => RadarProvider.opera;

  /// The file names follow from the clock: the last hour's 15-minute slots
  /// are tried newest first ([radarCandidateTimes]), down to [after].
  @override
  Future<({DateTime time, RadarGrid grid})?> newest(
    DateTime now, {
    DateTime? after,
  }) async {
    for (final time in radarCandidateTimes(now)) {
      if (after != null && !time.isAfter(after)) break;
      final image = await header(time);
      if (image != null) return (time: time, grid: image);
    }
    return null;
  }

  /// The header of the frame observed at [time] (UTC), or null if there is
  /// none (not published yet, or expired).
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
    DateTime time,
    RadarGrid grid,
    RadarTileKey key, {
    DateTime? issued,
  }) async {
    if (grid is! CloudGeoTiff) throw const FormatException('Not an OPERA grid');
    if (issued != null) throw const FormatException('OPERA has no forecast');
    final image = grid;
    final level = image.levels[key.level];
    final offset = level.tileOffsets[key.index];
    final count = level.tileByteCounts[key.index];
    final bytes = await _range(uriOf(time), offset, count);
    if (bytes == null || bytes.length < count) {
      throw const RadarUnreachable('tile missing');
    }
    final samples = decodeCogTile(image, level, bytes);
    return radarLevelsOfRate(samples, noData: image.noData);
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

/// How often OPERA's surface rain rate comes.
final Duration kRadarInterval = RadarProvider.opera.interval;

/// The observation times of the newest frames that may exist at [now],
/// newest first: OPERA's 15-minute slots ([kRadarInterval]), starting
/// [latency] back (a frame takes ~12 minutes to appear; one asked for a bit
/// early is just not there yet, and the one before is taken).
List<DateTime> radarCandidateTimes(
  DateTime now, {
  int count = 4,
  Duration latency = const Duration(minutes: 10),
}) {
  final step = kRadarInterval.inMinutes;
  final t = now.toUtc().subtract(latency);
  final slot =
      DateTime.utc(t.year, t.month, t.day, t.hour, t.minute - t.minute % step);
  return [
    for (var i = 0; i < count; i++) slot.subtract(kRadarInterval * i),
  ];
}
