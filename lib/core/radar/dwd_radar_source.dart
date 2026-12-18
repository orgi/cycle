import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'cloud_geotiff.dart';
import 'radar_frame.dart';
import 'radar_grid.dart';
import 'radar_palette.dart';
import 'radar_source.dart';

/// DWD's radar composite (Deutscher Wetterdienst, CC BY 4.0): the
/// precipitation of the last 5 minutes on a 1 km grid over Germany and
/// ~150 km around it, every 5 minutes, 3-8 minutes after its time — the
/// "RV" product DWD's own radar map shows, from its maps.dwd.de map server.
///
/// Chosen over OPERA (0.18-0.31) where it reaches: on 14 Dec 2026 OPERA's
/// rain rate had rain in the Alpine valleys where every rain gauge stayed
/// dry and missed some that fell; against DWD's 90 gauges in southern
/// Bavaria, DWD's composite agreed at 75 of them, OPERA's at 57-63.
///
/// Two kinds of request, neither with the rider's position:
/// * the newest analysis' time, asked at a fixed point in the middle of
///   Germany (a WMS `GetFeatureInfo`, its `REFERENCE_TIME`; the layer's own
///   "current" time is a forecast — the product runs 2 hours ahead);
/// * a tile of [grid] (256 × 256 pixels, ~280 × 250 km at full resolution)
///   as a Deflate GeoTIFF (WCS `GetCoverage`), mm per 5 minutes. The server
///   answers on its own latitude/longitude grid, a few per cent larger than
///   asked, so each answer is read into the tile's pixels by position.
///
/// Values: > 0 mm in 5 minutes (×12 = mm/h), 0 or -0.001 nothing detected,
/// -999 no coverage (Austria east of Linz, Italy, …), and the GeoTIFF's
/// "no data" (4294967296) beyond the composite.
class DwdRadarSource implements RadarSource {
  DwdRadarSource({http.Client? client, Uri? base})
    : _client = client ?? http.Client(),
      _base = base ?? defaultBase;

  static final Uri defaultBase = Uri.parse('https://maps.dwd.de/geoserver/');

  /// Tiles are cut from DWD's composite area (inside the map server's
  /// envelope, 45.68-56.22° N, 1.46-18.73° E) at ~1 km: 0.013° is 0.97 km
  /// east-west at 48° N, 0.009° is 1.0 km north-south. Coarser levels
  /// halve it three times (to ~8 km, the whole area in one tile).
  static final LatLonGrid grid = LatLonGrid(
    west: 1.47,
    north: 56.21,
    lonStep: 0.013,
    latStep: 0.009,
    width: 1326,
    height: 1167,
    tileSize: 256,
    levelCount: 4,
  );

  /// Where the newest time is asked: the middle of Germany.
  static const timeProbeLatitude = 51.0, timeProbeLongitude = 10.5;

  static const _layer = 'dwd:Niederschlagsradar';
  static const _coverage = 'dwd__Niederschlagsradar';
  static const _timeout = Duration(seconds: 20);

  final http.Client _client;
  final Uri _base;

  @override
  RadarProvider get provider => RadarProvider.dwd;

  /// The request for the newest analysis' time.
  Uri timeUri() {
    const d = 0.01, lat = timeProbeLatitude, lon = timeProbeLongitude;
    return _base.resolve(
      'dwd/wms?service=WMS&version=1.1.1&request=GetFeatureInfo'
      '&layers=$_layer&query_layers=$_layer&srs=EPSG:4326'
      '&bbox=${lon - d},${lat - d},${lon + d},${lat + d}'
      '&width=3&height=3&x=1&y=1&info_format=application/json',
    );
  }

  /// The request for one tile: its box, the frame's time, the analysis it's
  /// from ([issued], for a forecast; the time itself for an observed
  /// picture), and — below full resolution — its size in pixels (the server
  /// then thins it out).
  ///
  /// The analysis must be named: the coverage holds every forecast run (one
  /// every 5 minutes, each 2 hours ahead), and a time asked without one came
  /// from the *oldest* run reaching it (on 15 Dec 2026, +30 min from the
  /// newest analysis came out as the forecast made 90 minutes earlier). For
  /// an observed picture it makes no difference (checked: the same answer
  /// at the newest time and 30 and 60 minutes back).
  Uri tileUri(DateTime time, RadarTileKey key, {DateTime? issued}) {
    final b = grid.tileBox(key.level, key.index);
    final stamp = time.toUtc().toIso8601String();
    final from = (issued ?? time).toUtc().toIso8601String();
    return _base.resolve(
      'wcs?service=WCS&version=2.0.1&request=GetCoverage'
      '&coverageId=$_coverage&format=image%2Ftiff'
      '&subset=Lat(${b.south},${b.north})'
      '&subset=Long(${b.west},${b.east})'
      '&subset=time(%22$stamp%22)'
      '&subset=REFERENCE_TIME(%22$from%22)'
      '${key.level > 0 ? '&scaleSize=i(${b.width}),j(${b.height})' : ''}'
      '&geotiff:compression=Deflate',
    );
  }

  @override
  Future<({DateTime time, RadarGrid grid})?> newest(
    DateTime now, {
    DateTime? after,
  }) async {
    final response = await _get(timeUri());
    if (response.statusCode != 200) {
      throw response.statusCode >= 500
          ? RadarUnreachable('HTTP ${response.statusCode}')
          : FormatException('Radar time: HTTP ${response.statusCode}');
    }
    final DateTime time;
    try {
      final json = jsonDecode(utf8.decode(response.bodyBytes)) as Map;
      final features = json['features'] as List;
      final properties = (features.first as Map)['properties'] as Map;
      time = DateTime.parse(properties['REFERENCE_TIME'] as String).toUtc();
    } catch (_) {
      throw const FormatException('No radar time in the answer');
    }
    if (after != null && !time.isAfter(after)) return null;
    return (time: time, grid: grid);
  }

  @override
  Future<Uint8List> tile(
    DateTime time,
    RadarGrid image,
    RadarTileKey key, {
    DateTime? issued,
  }) async {
    final response = await _get(tileUri(time, key, issued: issued));
    if (response.statusCode >= 500) {
      throw RadarUnreachable('HTTP ${response.statusCode}');
    }
    if (response.statusCode != 200) {
      throw FormatException('Radar tile: HTTP ${response.statusCode}');
    }
    // An error comes as XML with status 200 too.
    return packTile(readGeographicTiff(response.bodyBytes), key);
  }

  /// [answer] read into the pixels of tile [key] of [grid] (the pixel
  /// whose centre each one's centre falls in), packed like OPERA's; beyond
  /// the grid's edge, no coverage.
  static Uint8List packTile(GeoTiffRaster answer, RadarTileKey key) {
    final l = grid.levels[key.level];
    final b = grid.tileBox(key.level, key.index);
    final dx = grid.pixelSizeXOf(key.level), dy = grid.pixelSizeYOf(key.level);
    final rates = Float32List(l.tileWidth * l.tileHeight)
      ..fillRange(0, l.tileWidth * l.tileHeight, _noCoverage);
    final noData = answer.noData;
    for (var j = 0; j < b.height; j++) {
      final lat = b.north - (j + 0.5) * dy;
      for (var i = 0; i < b.width; i++) {
        final v = answer.at(lat, b.west + (i + 0.5) * dx);
        if (v == null ||
            v.isNaN ||
            v < -1 ||
            v > 1e6 ||
            (noData != null && (v - noData).abs() < 0.5)) {
          continue; // no coverage
        }
        rates[j * l.tileWidth + i] = v <= 0 ? 0 : v * 12; // mm/5 min → mm/h
      }
    }
    return radarLevelsOfRate(rates, noData: _noCoverage);
  }

  static const double _noCoverage = -9999000;

  Future<http.Response> _get(Uri uri) async {
    try {
      return await _client.get(uri).timeout(_timeout);
    } on TimeoutException {
      throw const RadarUnreachable('timeout');
    } on SocketException catch (e) {
      throw RadarUnreachable(e.message);
    } on http.ClientException catch (e) {
      throw RadarUnreachable(e.message);
    } on HandshakeException catch (e) {
      throw RadarUnreachable(e.message);
    }
  }
}
