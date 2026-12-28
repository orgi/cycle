import 'dart:io';

import 'package:cycle/core/radar/radar_frame.dart';
import 'package:cycle/core/radar/radar_palette.dart';
import 'package:cycle/core/radar/radar_source.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import '../support/test_cog.dart';

void main() {
  final time = DateTime.utc(2026, 12, 9, 20, 30);
  const name = '2026/12/09/OPERA/COMP/OPERA@20261209T2030@0@RATE.tiff';
  // The surface rain rate, mm/h: dry (NaN) above row 8, no coverage left
  // of column 4, else rain getting heavier eastwards — 0 at column 4.
  double sample(int col, int row) => row < 8
      ? double.nan
      : (col < 4 ? -9999000 : (col - 4) / 4);

  test('file names follow from the clock (UTC)', () {
    expect(OperaRadarSource.pathOf(time), name);
    expect(OperaRadarSource.pathOf(DateTime.utc(2027, 1, 2, 3, 15)),
        '2027/01/02/OPERA/COMP/OPERA@20270102T0315@0@RATE.tiff');
    expect(OperaRadarSource().uriOf(time).toString(),
        'https://s3.r1.cloud.eumetsat.int/openradar-24h/$name');
  });

  test('newest candidate frames: 15-minute slots, 10 minutes back', () {
    // 20:43:30 − 10 min = 20:33:30: the 20:30 frame may be out (~20:42).
    expect(radarCandidateTimes(DateTime.utc(2026, 12, 9, 20, 43, 30), count: 3), [
      DateTime.utc(2026, 12, 9, 20, 30),
      DateTime.utc(2026, 12, 9, 20, 15),
      DateTime.utc(2026, 12, 9, 20, 0),
    ]);
    // At 20:39 it can't be: the newest to try is 20:15.
    expect(radarCandidateTimes(DateTime.utc(2026, 12, 9, 20, 39)).first,
        DateTime.utc(2026, 12, 9, 20, 15));
    // Across midnight, from a local time.
    expect(radarCandidateTimes(DateTime.utc(2026, 12, 10, 0, 2).toLocal(),
            count: 2),
        [DateTime.utc(2026, 12, 9, 23, 45), DateTime.utc(2026, 12, 9, 23, 30)]);
    // An hour back by default: the oldest one still shown is 45 min old.
    expect(radarCandidateTimes(DateTime.utc(2026, 12, 9, 20, 43)), hasLength(4));
  });

  test('header: one range request for the first 16 KB', () async {
    final log = <String>[];
    final source = OperaRadarSource(
        client: rangeServingClient({name: buildTestCog(sample: sample)}, log: log));
    final image = await source.header(time);
    expect(image, isNotNull);
    expect(image!.levels.first.width, 64);
    expect(log, ['/openradar-24h/$name bytes=0-16383']);
  });

  test('a longer header is read again, longer', () async {
    final log = <String>[];
    final source = OperaRadarSource(
        client: rangeServingClient(
            {name: buildTestCog(sample: sample, gap: 20000)},
            log: log));
    expect(await source.header(time), isNotNull);
    expect(log, hasLength(2));
    expect(log.last, matches(RegExp(r'bytes=0-(\d+)$')));
  });

  test('a frame not published yet is null, not an error', () async {
    final source = OperaRadarSource(client: rangeServingClient({}));
    expect(await source.header(time), isNull);
    final notFound = OperaRadarSource(
        client: MockClient((_) async => http.Response('', 404)));
    expect(await notFound.header(time), isNull);
  });

  test('server and network errors are "unreachable"', () async {
    final failing = OperaRadarSource(
        client: MockClient((_) async => http.Response('', 503)));
    expect(failing.header(time), throwsA(isA<RadarUnreachable>()));
    final offline = OperaRadarSource(
        client: MockClient((_) async => throw const SocketException('offline')));
    expect(offline.header(time), throwsA(isA<RadarUnreachable>()));
  });

  test('OPERA has no forecast: asking for one is refused, not a wrong picture',
      () async {
    final bytes = buildTestCog(sample: sample);
    final source = OperaRadarSource(client: rangeServingClient({name: bytes}));
    final image = (await source.header(time))!;
    expect(
      () => source.tile(time, image, const RadarTileKey(0, 1),
          issued: time.subtract(const Duration(minutes: 15))),
      throwsFormatException,
    );
  });

  test('a tile: only its bytes, decoded and packed', () async {
    final bytes = buildTestCog(sample: sample);
    final log = <String>[];
    final source =
        OperaRadarSource(client: rangeServingClient({name: bytes}, log: log));
    final image = (await source.header(time))!;
    log.clear();
    final level = image.levels[0];
    final packed = await source.tile(time, image, const RadarTileKey(0, 1));
    expect(log, [
      '/openradar-24h/$name bytes=${level.tileOffsets[1]}-'
          '${level.tileOffsets[1] + level.tileByteCounts[1] - 1}'
    ]);
    // Tile 1 holds columns 16-31, rows 0-15.
    expect(packed[0], kRadarNoEcho); // row 0: NaN
    // Col 16, row 8: 3 mm/h, as the reflectivity it has (Marshall-Palmer).
    expect(packed[8 * 16 + 0], radarLevelOf(radarDbzOfRate(3)));
    final tile0 = await source.tile(time, image, const RadarTileKey(0, 0));
    expect(tile0[8 * 16 + 0], kRadarNoData); // col 0, row 8
    expect(tile0[8 * 16 + 4], kRadarNoEcho); // col 4: 0 mm/h
    expect(tile0[8 * 16 + 5], radarLevelOf(radarDbzOfRate(0.25)));
  });

  test('a server ignoring the range still works', () async {
    final bytes = buildTestCog(sample: sample);
    final source = OperaRadarSource(
        client: rangeServingClient({name: bytes}, ignoreRange: true));
    final image = (await source.header(time))!;
    final packed = await source.tile(time, image, const RadarTileKey(0, 1));
    expect(packed, hasLength(16 * 16));
    expect(packed[8 * 16], radarLevelOf(radarDbzOfRate(3)));
  });

  test('a file that disappeared mid-way is unreachable', () async {
    final bytes = buildTestCog(sample: sample);
    final files = {name: bytes};
    final source = OperaRadarSource(client: rangeServingClient(files));
    final image = (await source.header(time))!;
    files.clear(); // expired from the 24 h cache
    expect(source.tile(time, image, const RadarTileKey(0, 0)),
        throwsA(isA<RadarUnreachable>()));
  });
}
