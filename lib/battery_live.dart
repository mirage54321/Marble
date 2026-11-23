// Live battery readings: spike removal, charging detection, fill level and colours.
// Plain Dart (no Flutter imports) so it can be tested on its own.
// Mirrors the same logic in Marble Collector (src/renderer/app.js).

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

// ARGB values. Green is only ever used for "charging".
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

/// Throws out readings that jump and then jump straight back (13 V, 9 V, 13 V). A jump is kept when
/// the readings after it stay at the new level, or when enough time passed that a change is believable.
/// The newest reading is held back if it jumped and nothing has confirmed it yet.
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

/// Charging = 3+ readings in a row going up (tiny wobbles ignored), the latest rise was recent,
/// and nothing has dropped since.
bool batteryIsCharging(List<LiveReading> clean, {DateTime? now}) {
  final t = now ?? DateTime.now();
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