import 'dart:math' as math;

/// The GPS heights' error over a stretch (m), for how well a stretch pins
/// down the zero: they wander by metres over minutes, so a kilometre tells
/// the zero to ~0.8 % and ten to ~0.08 %.
const double kFitHeightSigmaMeters = 8;

/// Shorter runs say too little to count (m).
const double kFitMinRunMeters = 200;

/// The mount's zero error, measured against the GPS heights: along a ride the
/// height the motion sensors add up ([add]'s `r` = their height minus the
/// GPS's) grows by the zero error per metre ridden, plus the GPS's noise. A
/// least-squares slope over the distance, one line per [newRun] (a run ends
/// when the phone leaves its mount or the readings stop, so its own height
/// starts again) sharing the slope.
class OffsetFit {
  final List<_Run> _runs = [];

  /// Starts a new stretch (its own starting height).
  void newRun() {
    if (_runs.isEmpty || _runs.last.n > 0) _runs.add(_Run());
  }

  /// A point [s] metres along the run (only ever growing) where the motion
  /// sensors' height is [r] metres above the GPS's.
  void add(double s, double r) {
    if (_runs.isEmpty) _runs.add(_Run());
    _runs.last.add(s, r);
  }

  void reset() => _runs.clear();

  /// The zero error (as a sine, ≈ gradient / 100) and how well it's known,
  /// or null with too little distance.
  ({double offset, double sigma})? get result {
    var sxx = 0.0, sxy = 0.0, lengths = 0.0;
    for (final run in _runs) {
      final length = run.length;
      if (run.n < 5 || length < kFitMinRunMeters) continue;
      final mx = run.sx / run.n, my = run.sy / run.n;
      sxx += run.sxx - run.n * mx * mx;
      sxy += run.sxy - run.n * mx * my;
      lengths += length * length;
    }
    if (sxx <= 0 || lengths <= 0) return null;
    return (
      offset: sxy / sxx,
      sigma: kFitHeightSigmaMeters / math.sqrt(lengths),
    );
  }
}

class _Run {
  int n = 0;
  double? s0;
  double last = 0;
  double sx = 0, sy = 0, sxx = 0, sxy = 0;

  double get length => n == 0 ? 0 : last;

  void add(double s, double r) {
    s0 ??= s;
    final x = s - s0!; // relative: small numbers
    last = x;
    n++;
    sx += x;
    sy += r;
    sxx += x * x;
    sxy += x * r;
  }
}
