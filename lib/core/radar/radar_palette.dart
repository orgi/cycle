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

/// The reflectivity a packed level stands for (levels 1…254).
double dbzOfLevel(int level) => (level - 1) / 2 - 10;

/// Weaker echoes aren't drawn: below ~0.15 mm/h it's drizzle at most, and
/// it's where ground clutter and noise sit in a column-maximum composite.
const double kRadarMinDbz = 10;

/// Colour stops: reflectivity (dBZ) → ARGB. Light blue for light rain, through
/// green and yellow to red and magenta for downpours and hail — the usual
/// radar order, readable over both the black and the light map styles.
///
/// At most [kRadarMaxAlpha] opaque, so the map's streets show through even a
/// downpour: 0.18.0 had 55-90 %, and under heavy rain the streets around the
/// rider were gone.
const List<(double, int)> kRadarColorStops = [
  (10, 0x669BE7FF), // ~0.15 mm/h, light
  (18, 0x7339A8FF), // ~0.5 mm/h
  (25, 0x802AD15A), // ~1.3 mm/h, moderate
  (32, 0x8CFFE14D), // ~4 mm/h, heavy
  (40, 0x99FF8C1A), // ~12 mm/h
  (47, 0x99FF2D2D), // ~35 mm/h, very heavy
  (55, 0xA6D22CFF), // hail likely
];

/// The most opaque any rain is drawn (65 %).
const int kRadarMaxAlpha = 0xA6;

/// The edge of the rain fades in over this many dBZ above [kRadarMinDbz],
/// so it ends softly instead of along a hard line.
const double kRadarFadeDbz = 2;

/// What a radar pixel with no echo counts as when it's blended with rain
/// next to it: below [kRadarMinDbz], so the rain ends between the two.
const double kRadarNoEchoDbz = 0;

/// How much of the colour at [dbz] shows: none below [kRadarMinDbz], all of
/// it from [kRadarFadeDbz] above.
double radarFadeOf(double dbz) {
  final f = (dbz - kRadarMinDbz) / kRadarFadeDbz;
  return f <= 0 ? 0 : (f >= 1 ? 1 : f);
}

/// A faint grey over places no radar covers, so "dry" and "unknown" differ.
const int kRadarNoDataColor = 0x2E808080;

/// The ARGB colour of a packed level (transparent below [kRadarMinDbz]).
int radarColorOfLevel(int level) {
  if (level == kRadarNoData) return kRadarNoDataColor;
  if (level == kRadarNoEcho) return 0;
  return radarColorOfDbz(dbzOfLevel(level));
}

/// The ARGB colour of reflectivity [dbz] (transparent below [kRadarMinDbz]).
int radarColorOfDbz(double dbz) {
  if (dbz < kRadarMinDbz) return 0;
  for (var i = 1; i < kRadarColorStops.length; i++) {
    final (d1, c1) = kRadarColorStops[i];
    if (dbz < d1) {
      final (d0, c0) = kRadarColorStops[i - 1];
      return _lerpArgb(c0, c1, (dbz - d0) / (d1 - d0));
    }
  }
  return kRadarColorStops.last.$2;
}

int _lerpArgb(int a, int b, double t) {
  int ch(int shift) {
    final x = (a >> shift) & 0xFF, y = (b >> shift) & 0xFF;
    return (x + (y - x) * t).round() & 0xFF;
  }

  return (ch(24) << 24) | (ch(16) << 16) | (ch(8) << 8) | ch(0);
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

/// The step of [radarRgbaRamp], in dBZ.
const double kRadarRampStep = 0.1;

/// Entries in [radarRgbaRamp]: [kRadarMinDbz] up to 70 dBZ (anything above
/// is drawn like 70).
const int kRadarRampLength = 601;

/// The colour of rain blended between radar pixels, every
/// [kRadarRampStep] dBZ from [kRadarMinDbz], premultiplied RGBA with the
/// edge's fade ([radarFadeOf]) already in — so drawing a picture pixel is
/// one lookup ([radarRampIndexOf]).
Uint8List radarRgbaRamp() {
  final ramp = Uint8List(kRadarRampLength * 4);
  for (var i = 0; i < kRadarRampLength; i++) {
    final dbz = kRadarMinDbz + i * kRadarRampStep;
    final argb = radarColorOfDbz(dbz);
    final alpha = ((argb >>> 24) * radarFadeOf(dbz)).round();
    _putPremultiplied(ramp, i * 4, (alpha << 24) | (argb & 0xFFFFFF));
  }
  return ramp;
}

/// The [radarRgbaRamp] entry for [dbz] at or above [kRadarMinDbz].
int radarRampIndexOf(double dbz) {
  final i = ((dbz - kRadarMinDbz) / kRadarRampStep).round();
  return i < 0 ? 0 : (i >= kRadarRampLength ? kRadarRampLength - 1 : i);
}

void _putPremultiplied(Uint8List out, int at, int argb) {
  final a = (argb >>> 24) & 0xFF;
  out[at] = (((argb >> 16) & 0xFF) * a / 255).round();
  out[at + 1] = (((argb >> 8) & 0xFF) * a / 255).round();
  out[at + 2] = ((argb & 0xFF) * a / 255).round();
  out[at + 3] = a;
}
