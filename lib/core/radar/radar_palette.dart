import 'dart:math' as math;
import 'dart:typed_data';

/// A radar pixel packed into one byte, so a 512 × 512 tile is 256 KB in memory
/// instead of 1 MB of floats.
///
/// * [kRadarNoEcho] — covered by radar, nothing detected (OPERA's "undetect").
/// * [kRadarNoData] — outside the radar coverage.
/// * 1…254 — reflectivity in 0.5 dBZ steps from -10 dBZ.
const int kRadarNoEcho = 0;
const int kRadarNoData = 255;

/// The packed level of a reflectivity sample [dbz]. NaN is OPERA's "undetect"
/// (no echo); [noData] (or anything below -1000) is outside the coverage.
int radarLevelOf(double dbz, {double? noData}) {
  if (dbz.isNaN) return kRadarNoEcho;
  if (dbz < -1000 || (noData != null && (dbz - noData).abs() < 0.5)) {
    return kRadarNoData;
  }
  final level = ((dbz + 10) * 2).round() + 1;
  return level < 1 ? 1 : (level > 254 ? 254 : level);
}

/// Packs a decoded tile's samples (see [radarLevelOf]).
Uint8List radarLevelsOf(Float32List samples, {double? noData}) {
  final out = Uint8List(samples.length);
  for (var i = 0; i < samples.length; i++) {
    out[i] = radarLevelOf(samples[i], noData: noData);
  }
  return out;
}

/// Packs a decoded tile of OPERA's surface rain rate (mm/h): through
/// Marshall-Palmer into the reflectivity levels the colours and the snow's
/// conversion work in. NaN (OPERA's "undetect") and 0 are no echo; [noData]
/// is outside the coverage.
Uint8List radarLevelsOfRate(Float32List rates, {double? noData}) {
  final out = Uint8List(rates.length);
  for (var i = 0; i < rates.length; i++) {
    final v = rates[i];
    out[i] = v.isNaN
        ? kRadarNoEcho
        : v < -1000 || (noData != null && (v - noData).abs() < 0.5)
            ? kRadarNoData
            : v <= 0
                ? kRadarNoEcho
                : radarLevelOf(radarDbzOfRate(v));
  }
  return out;
}

/// The reflectivity a packed level stands for (levels 1…254).
double dbzOfLevel(int level) => (level - 1) / 2 - 10;

/// Rain is drawn in DWD's classes (the colours of its radar map, the
/// `dwd:Niederschlagsradar` style on maps.dwd.de): from 0.1 mm/h, each class
/// one flat colour with a sharp edge to the next — the rider wanted the DWD
/// app's look, not a blurred gradient. Lower bound in mm/h → RGB.
const List<(double, int)> kRadarClasses = [
  (0.1, 0x33FFFF),
  (0.2, 0x1ACC9A),
  (0.4, 0x019934),
  (1.0, 0x4DB31B),
  (2.0, 0x99CC01),
  (3.0, 0xCCE601),
  (5.0, 0xFFFF01),
  (7.5, 0xFFC401),
  (10, 0xFF8901),
  (15, 0xFF4501),
  (30, 0xFE0000),
  (45, 0xE5004C),
  (75, 0xCC0098),
  (100, 0x6600CB),
  (150, 0x0000FE),
];

/// The reflectivity of a rain rate (Marshall-Palmer, Z = 200 R^1.6).
double radarDbzOfRate(double mmPerHour) =>
    10 * math.log(200 * math.pow(mmPerHour, 1.6)) / math.ln10;

/// The rain rate of a reflectivity, mm/h (Marshall-Palmer).
double radarRateOfDbz(double dbz) =>
    math.pow(math.pow(10, dbz / 10) / 200, 1 / 1.6).toDouble();

/// Each class's lower bound in dBZ.
final List<double> kRadarClassDbz = [
  for (final (rate, _) in kRadarClasses) radarDbzOfRate(rate),
];

/// The weakest rain drawn: DWD's lowest class, 0.1 mm/h (7.01 dBZ).
const double kRadarMinRate = 0.1;
const double kRadarMinDbz = 7.01;

/// How opaque rain is drawn (65 %), every class alike: the map's streets
/// show through even a downpour (0.18.0 had up to 90 %, and under heavy
/// rain the streets around the rider were gone).
const int kRadarAlpha = 0xA6;

/// A faint grey over places no radar covers, so "dry" and "unknown" differ.
const int kRadarNoDataColor = 0x2E808080;

/// The ARGB colour of a packed level (transparent below [kRadarMinDbz]).
int radarColorOfLevel(int level) {
  if (level == kRadarNoData) return kRadarNoDataColor;
  if (level == kRadarNoEcho) return 0;
  return radarColorOfDbz(dbzOfLevel(level));
}

/// The ARGB colour of reflectivity [dbz]: its class's, transparent below
/// [kRadarMinDbz].
int radarColorOfDbz(double dbz) {
  if (dbz < kRadarMinDbz) return 0;
  var k = 0;
  while (k + 1 < kRadarClasses.length && dbz >= kRadarClassDbz[k + 1]) {
    k++;
  }
  return (kRadarAlpha << 24) | kRadarClasses[k].$2;
}

/// Every level's colour as **premultiplied** RGBA bytes (4 per level), the
/// layout `decodeImageFromPixels` takes for `PixelFormat.rgba8888`.
Uint8List radarRgbaTable() {
  final table = Uint8List(256 * 4);
  for (var level = 0; level < 256; level++) {
    _putPremultiplied(table, level * 4, radarColorOfLevel(level));
  }
  return table;
}

/// The class of rain rate [mmPerHour] (an index into [kRadarClasses]), or
/// -1 below [kRadarMinRate].
int radarClassOfRate(double mmPerHour) {
  if (!(mmPerHour >= kRadarMinRate)) return -1;
  var k = 0;
  while (k + 1 < kRadarClasses.length && mmPerHour >= kRadarClasses[k + 1].$1) {
    k++;
  }
  return k;
}

/// Each class's colour as premultiplied RGBA bytes (4 per class).
Uint8List radarClassRgba() {
  final table = Uint8List(kRadarClasses.length * 4);
  for (var k = 0; k < kRadarClasses.length; k++) {
    _putPremultiplied(table, k * 4, (kRadarAlpha << 24) | kRadarClasses[k].$2);
  }
  return table;
}

void _putPremultiplied(Uint8List out, int at, int argb) {
  final a = (argb >>> 24) & 0xFF;
  out[at] = (((argb >> 16) & 0xFF) * a / 255).round();
  out[at + 1] = (((argb >> 8) & 0xFF) * a / 255).round();
  out[at + 2] = ((argb & 0xFF) * a / 255).round();
  out[at + 3] = a;
}
