const double kVoltEmpty = 6.0; // the battery icon is empty at this voltage...
const double kVoltFull = 13.0; // ...and full at this one
const double kLowBelowV = 7.0; // red below this
const double kMediumBelowV = 12.0; // amber below this, blue at or above

const double kJumpBaseV = 1.0; // a reading may differ from the last good one by this much...
const double kJumpPerMinV = 1.0; // ...plus this much for every minute between them

const int kChargeMinRises = 3; // readings in a row that go up before it counts as charging
const double kChargeMinStepV = 0.004; // a rise smaller than this is just sensor noise
const double kChargeMinTotalV = 0.03; // the rises have to add up to at least this
const double kChargeDropV = 0.02; // a drop bigger than this means it stopped charging
const Duration kChargeStale = Duration(minutes: 4);
const Duration kChargeWindow = Duration(minutes: 15);

const double kPlugStepV = 0.35; // a jump up of at least this...
const Duration kPlugStepWithin = Duration(minutes: 3);
const Duration kPlugStepGap = Duration(minutes: 10); // (two readings in a row may be this far apart)
const double kPlugHold = 0.5; // and the voltage has to keep at least this share of the jump
const double kUnplugDropV = 0.3; // falling this far below the top means the charger came off
const Duration kReboundLookback = Duration(minutes: 10); // a robot coming off load also jumps up
const double kReboundMinDropV = 0.4;
const double kReboundMarginV = 0.3;
const Duration kChargeDataStale = Duration(minutes: 10);
const int kMinVoltReadings = 5;

const int kChargingColorValue = 0xFF16C04F;
const int kLowColorValue = 0xFFD6453A;
const int kMediumColorValue = 0xFFE8900C;
const int kHighColorValue = 0xFF2F7FD1;

class LiveReading {
  final DateTime at;
  final double volts;
  const LiveReading(this.at, this.volts);
}

double _jumpAllowed(Duration dt) =>
    kJumpBaseV + kJumpPerMinV * (dt.isNegative ? 0 : dt.inMilliseconds / 60000.0);


List<LiveReading> cleanBatteryReadings(List<LiveReading> raw) {
  final pts = [...raw]..sort((a, b) => a.at.compareTo(b.at));
  final out = <LiveReading>[];
  for (var i = 0; i < pts.length; i++) {
    final p = pts[i];
    if (out.isEmpty ||
        (p.volts - out.last.volts).abs() <= _jumpAllowed(p.at.difference(out.last.at))) {
      out.add(p);
      continue;
    }
    final next = pts.skip(i + 1).take(2).toList();
    if (next.isNotEmpty &&
        next.every((q) => (q.volts - p.volts).abs() <= _jumpAllowed(q.at.difference(p.at)))) {
      out.add(p);
    }
  }
  return out;
}

class ChargeInfo {
  final bool charging;
  final DateTime? since; // when the jump happened, if charging was spotted that way
  final double? fromVolts;
  final double? toVolts;
  const ChargeInfo(this.charging, {this.since, this.fromVolts, this.toVolts});
}

/// Slow climb: 3+ readings in a row going up (tiny wobbles ignored), the latest rise was recent,
/// and nothing has dropped since.
bool _isClimbing(List<LiveReading> clean, DateTime t) {
  final recent = clean.where((p) => t.difference(p.at) <= kChargeWindow).toList();
  if (recent.length < kChargeMinRises + 1) return false;
  var rises = 0;
  var total = 0.0;
  DateTime? lastRiseAt;
  for (var i = recent.length - 1; i > 0; i--) {
    final d = recent[i].volts - recent[i - 1].volts;
    if (d < -kChargeDropV) break;
    if (d > kChargeMinStepV) {
      rises++;
      total += d;
      lastRiseAt ??= recent[i].at;
    }
  }
  return rises >= kChargeMinRises &&
      total >= kChargeMinTotalV &&
      lastRiseAt != null &&
      t.difference(lastRiseAt) <= kChargeStale;
}

/// The newest jump up that is still holding, or null. Not a charger if the voltage has since fallen back,
/// or if it is just a robot coming off load (it dropped a lot a moment before and only got back to that level).
ChargeInfo? _plugInStep(List<LiveReading> pts) {
  for (var i = pts.length - 1; i > 0; i--) {
    var lo = -1;
    for (var j = i - 1; j >= 0; j--) {
      final dt = pts[i].at.difference(pts[j].at);
      if (dt > kPlugStepWithin && !(j == i - 1 && dt <= kPlugStepGap)) break;
      if (lo < 0 || pts[j].volts <= pts[lo].volts) lo = j;
    }
    if (lo < 0 || pts[i].volts - pts[lo].volts < kPlugStepV) continue;

    final base = pts[lo].volts;
    final last = pts.last;
    var peak = base;
    for (var k = lo; k < pts.length; k++) {
      if (pts[k].volts > peak) peak = pts[k].volts;
    }
    if (last.volts < peak - kUnplugDropV) return null;
    if (last.volts < base + kPlugHold * (pts[i].volts - base)) return null;

    var before = base;
    for (var k = lo - 1; k >= 0 && pts[lo].at.difference(pts[k].at) <= kReboundLookback; k--) {
      if (pts[k].volts > before) before = pts[k].volts;
    }
    if (before - base >= kReboundMinDropV && peak <= before + kReboundMarginV) return null;

    return ChargeInfo(true, since: pts[lo + 1].at, fromVolts: base, toVolts: last.volts);
  }
  return null;
}

/// Is it on a charger? Same rules as Marble Collector (src/renderer/app.js).
ChargeInfo batteryChargeInfo(List<LiveReading> clean, {DateTime? now}) {
  final t = now ?? DateTime.now();
  if (clean.length < 2 || t.difference(clean.last.at) > kChargeDataStale) {
    return const ChargeInfo(false);
  }
  final step = _plugInStep(clean);
  if (step != null) return step;
  if (_isClimbing(clean, t)) return const ChargeInfo(true);
  return const ChargeInfo(false);
}

bool batteryIsCharging(List<LiveReading> clean, {DateTime? now}) =>
    batteryChargeInfo(clean, now: now).charging;

double batteryFillFraction(double v) =>
    ((v - kVoltEmpty) / (kVoltFull - kVoltEmpty)).clamp(0.0, 1.0).toDouble();

int batteryLevelColorValue(double v) =>
    v < kLowBelowV ? kLowColorValue : (v < kMediumBelowV ? kMediumColorValue : kHighColorValue);

class BatteryLive {
  final double? volts; // latest cleaned reading
  final DateTime? at;
  final bool charging;
  const BatteryLive(this.volts, this.at, this.charging);
}

/// Latest cleaned reading and charging state per battery, keyed by lower-case label.
final Map<String, BatteryLive> batteryLive = {};

/// [series] is the "series" object from GET /battery/readings: label -> [[ms, volts], ...].
void updateBatteryLive(Map<String, dynamic> series, {DateTime? now}) {
  final next = <String, BatteryLive>{};
  for (final entry in series.entries) {
    final pts = <LiveReading>[];
    final raw = entry.value;
    if (raw is List) {
      for (final p in raw) {
        if (p is List && p.length >= 2 && p[0] is num && p[1] is num) {
          pts.add(LiveReading(
              DateTime.fromMillisecondsSinceEpoch((p[0] as num).toInt()), (p[1] as num).toDouble()));
        }
      }
    }
    final clean = cleanBatteryReadings(pts);
    next[entry.key.toLowerCase()] = clean.isEmpty
        ? const BatteryLive(null, null, false)
        : BatteryLive(clean.last.volts, clean.last.at, batteryIsCharging(clean, now: now));
  }
  batteryLive
    ..clear()
    ..addAll(next);
}