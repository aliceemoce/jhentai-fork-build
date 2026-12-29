/// Pure-Dart parser that extracts the "you may use E-Hentai again in X" cooldown
/// from an E-Hentai / EXHentai rate-limit, 429 or IP-ban page body.
///
/// Zero dependencies on purpose (no dio / no Flutter / no GetX) so it can be
/// unit tested standalone and reused from interceptors, download services, etc.
///
/// Design notes:
/// - Matching is case-insensitive and tolerates whitespace between the number
///   and its unit (`15 minutes`, `15minutes`, `15min`, `15min`).
/// - Single-letter units (`s`/`m`/`h`/`d`) are only accepted when directly
///   attached to the digits (`2h`), never with a space, to avoid matching
///   random English/HTML text.
/// - When several durations appear on the same page, the LARGEST one wins
///   (conservative: never unlock a node too early).
library;

/// Fallback cooldown used when the page does not tell us how long the limit
/// lasts.
///
/// Deliberately short (60s) — the previous 5-minute fallback locked nodes far
/// longer than the site actually asked for.
const Duration defaultLimitCooldown = Duration(seconds: 60);

/// Upper bound: never park a node longer than this, no matter what the page says.
const Duration maxLimitCooldown = Duration(hours: 24);

/// Lower bound: never produce a zero/negative cooldown.
const Duration minLimitCooldown = Duration(seconds: 1);

/// Guard against absurd numbers (`999999999999 days`) overflowing Duration.
const num _maxParsableValue = 1000000;

/// English long-form units: `<number>` + optional spaces + `<unit>`.
///
/// `seconds?|secs?`, `minutes?|mins?`, `hours?|hrs?`, `days?`.
/// The trailing lookahead rejects `15MB`, `2hoursXYZ`, ...
final RegExp _longUnitPattern = RegExp(
  r'(\d+(?:\.\d+)?)\s*(seconds?|secs?|minutes?|mins?|hours?|hrs?|days?)(?![a-zA-Z])',
  caseSensitive: false,
);

/// Abbreviated units must be GLUED to the number (`2h`, `15min`, `30s`).
///
/// Requiring no space keeps prose false positives out (`15 m of cable`,
/// `3 d left` in unrelated English text would otherwise parse as durations).
final RegExp _shortUnitPattern = RegExp(
  r'(\d+(?:\.\d+)?)(s|m|h|d)(?![a-zA-Z0-9])',
  caseSensitive: false,
);

/// Chinese units: `<number>` + optional spaces + `<unit>`.
final RegExp _cjkUnitPattern = RegExp(
  r'(\d+(?:\.\d+)?)\s*(秒钟|秒|分钟|分|小时|天|日)',
);

/// Parse how long the visitor must wait before the site accepts requests again.
///
/// Returns `null` when [body] contains no recognizable duration, in which case
/// callers should fall back to [defaultLimitCooldown].
///
/// Examples of text that is understood:
/// - `in 15 minutes` / `after 15 minutes` / `within 15 minutes`
/// - `15 minutes` / `15 mins` / `15min`
/// - `in 2 hours` / `2 hours` / `2 hrs` / `2h`
/// - `in 3 days` / `3 days`
/// - `in 30 seconds` / `30s`
/// - `expires in 5 minutes` / `will be lifted in 2 hours`
/// - `15 分钟` / `2 小时` / `30 秒` / `3 天`
Duration? parseEhLimitCooldown(String? body) {
  if (body == null || body.isEmpty) {
    return null;
  }

  // 按日/时/分/秒四个单位桶分别取最大匹配再累加，既兼容复合格式
  // （如 `1 hours and 59 minutes`、`54 minutes and 24 seconds`），
  // 又防止同一页面重复出现相同文案时翻倍计算。
  final Map<num, int> bucketMs = <num, int>{};
  for (final RegExp pattern in <RegExp>[_longUnitPattern, _shortUnitPattern, _cjkUnitPattern]) {
    for (final Match match in pattern.allMatches(body)) {
      final num? value = num.tryParse(match.group(1)!);
      if (value == null || value.isNaN || value.isInfinite || value < 0) {
        continue;
      }
      final String unit = match.group(2)!.toLowerCase();
      final num? secondsFactor = _secondsFactorOf(unit);
      if (secondsFactor == null) {
        continue;
      }
      if (value > _maxParsableValue) {
        return maxLimitCooldown;
      }

      final int candidateMs = (value * secondsFactor * 1000).round();
      final int prevMs = bucketMs[secondsFactor] ?? 0;
      if (candidateMs > prevMs) {
        bucketMs[secondsFactor] = candidateMs;
      }
    }
  }

  if (bucketMs.isEmpty) {
    return null;
  }
  int totalMs = 0;
  for (final int ms in bucketMs.values) {
    totalMs += ms;
  }
  final Duration best = Duration(milliseconds: totalMs);
  if (best > maxLimitCooldown) {
    return maxLimitCooldown;
  }
  if (best < minLimitCooldown) {
    return minLimitCooldown;
  }
  return best;
}

/// Seconds-per-unit table. Returns `null` for unknown units.
num? _secondsFactorOf(String unit) {
  switch (unit) {
    case 's':
    case 'sec':
    case 'secs':
    case 'second':
    case 'seconds':
    case '秒':
    case '秒钟':
      return 1;
    case 'm':
    case 'min':
    case 'mins':
    case 'minute':
    case 'minutes':
    case '分':
    case '分钟':
      return 60;
    case 'h':
    case 'hr':
    case 'hrs':
    case 'hour':
    case 'hours':
    case '小时':
      return 3600;
    case 'd':
    case 'day':
    case 'days':
    case '天':
    case '日':
      return 86400;
    default:
      return null;
  }
}
