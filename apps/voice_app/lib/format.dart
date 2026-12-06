/// Korean number, ordinal, unit, and time formatting helpers.
///
/// Single location for how numbers and units appear on screen and in cards.
/// Every card, bubble, and status text should read through this class so the
/// style is consistent and easy to change in one place.
///
/// Quick reference:
///   KFormat.number(1234567)        → "1,234,567"
///   KFormat.compact(25500)         → "2.6만"
///   KFormat.ordinal(3)             → "세 번째"
///   KFormat.rank(2)                → "둘째"
///   KFormat.withUnit(3000, '원')   → "3,000원"
///   KFormat.fileSize(1536000)      → "1.5 MB"
///   KFormat.duration(90)           → "1분 30초"
///   KFormat.currency(12500000)     → "1,250만 원"
library;

class KFormat {
  KFormat._();

  // ── numbers ───────────────────────────────────────────────────────────────

  /// 1234567 → "1,234,567"  ·  -12.5 → "-12.5"
  ///
  /// Non-integer values are shown with one decimal place by default.
  /// Pass [decimals] to override (e.g. decimals: 2 → "1.23").
  static String number(num value, {int? decimals}) {
    final forceDecimal = decimals != null && decimals > 0;
    final showDecimal = forceDecimal || value != value.roundToDouble();
    final dp = decimals ?? 1;
    final raw = showDecimal
        ? value.abs().toStringAsFixed(dp)
        : value.round().abs().toString();
    final parts = raw.split('.');
    final digits = parts[0].replaceAllMapped(
      RegExp(r'\B(?=(\d{3})+(?!\d))'),
      (_) => ',',
    );
    final sign = value < 0 ? '-' : '';
    final frac = parts.length > 1 ? '.${parts[1]}' : '';
    return '$sign$digits$frac';
  }

  /// Korean compact form for large numbers.
  ///
  ///   10000       → "1만"
  ///   25500       → "2.6만"
  ///   100000000   → "1억"
  ///   150000000   → "1.5억"
  ///
  /// Falls back to [number] for values under 10,000.
  static String compact(num value) {
    final abs = value.abs();
    if (abs >= 100000000) {
      return '${number(value / 100000000)}억';
    }
    if (abs >= 10000) {
      return '${number(value / 10000)}만';
    }
    return number(value);
  }

  // ── ordinals ──────────────────────────────────────────────────────────────

  /// Sequential ordinal for items in a list.
  ///
  ///   1 → "첫 번째"   2 → "두 번째"   3 → "세 번째"   11 → "11번째"
  static String ordinal(int n) => switch (n) {
        1 => '첫 번째',
        2 => '두 번째',
        3 => '세 번째',
        4 => '네 번째',
        5 => '다섯 번째',
        6 => '여섯 번째',
        7 => '일곱 번째',
        8 => '여덟 번째',
        9 => '아홉 번째',
        10 => '열 번째',
        _ => '$n번째',
      };

  /// Position/rank label (e.g. for a ranked list).
  ///
  ///   1 → "첫째"   2 → "둘째"   3 → "셋째"   11 → "11번째"
  static String rank(int n) => switch (n) {
        1 => '첫째',
        2 => '둘째',
        3 => '셋째',
        4 => '넷째',
        5 => '다섯째',
        6 => '여섯째',
        7 => '일곱째',
        8 => '여덟째',
        9 => '아홉째',
        10 => '열째',
        _ => '$n번째',
      };

  // ── units ─────────────────────────────────────────────────────────────────

  /// Attach a unit label intelligently.
  ///
  /// No space: %, 원, 개, 건, 명, 권, 장, 대, 호, 번, 회, 초, 분, 시간
  /// With space: KB, MB, GB, kg, km, etc.
  ///
  /// Pass [useCompact] to format large numbers in 만/억 form.
  static String withUnit(num value, String unit, {bool useCompact = false}) {
    final numStr = useCompact ? compact(value) : number(value);
    if (unit.isEmpty) return numStr;
    if (unit == '%') return '$numStr%';
    const noSpaceUnits = [
      '원',
      '개',
      '건',
      '명',
      '권',
      '장',
      '대',
      '호',
      '번',
      '회',
      '초',
      '분',
      '시간',
    ];
    if (noSpaceUnits.any((s) => unit.startsWith(s))) return '$numStr$unit';
    return '$numStr $unit';
  }

  /// Binary file-size formatting.
  ///
  ///   512         → "512 B"
  ///   12345       → "12.1 KB"
  ///   1234567     → "1.2 MB"
  ///   1073741824  → "1.0 GB"
  static String fileSize(num bytes) {
    final abs = bytes.abs();
    if (abs >= 1073741824) return '${number(bytes / 1073741824)} GB';
    if (abs >= 1048576) return '${number(bytes / 1048576)} MB';
    if (abs >= 1024) return '${number(bytes / 1024)} KB';
    return '${bytes.round()} B';
  }

  /// Human-readable duration from seconds.
  ///
  ///   45    → "45초"
  ///   90    → "1분 30초"
  ///   3600  → "1시간"
  ///   3661  → "1시간 1분"
  static String duration(num seconds) {
    final total = seconds.round();
    if (total >= 3600) {
      final h = total ~/ 3600;
      final m = (total % 3600) ~/ 60;
      return m > 0 ? '$h시간 $m분' : '$h시간';
    }
    if (total >= 60) {
      final m = total ~/ 60;
      final s = total % 60;
      return s > 0 ? '$m분 $s초' : '$m분';
    }
    return '$total초';
  }

  /// Korean currency formatting.
  ///
  ///   3000        → "3,000원"
  ///   25000       → "2.5만 원"
  ///   100000000   → "1억 원"
  ///   150000000   → "1.5억 원"
  static String currency(num value) {
    if (value.abs() >= 100000000) {
      return '${number(value / 100000000)}억 원';
    }
    if (value.abs() >= 10000) {
      return '${number(value / 10000)}만 원';
    }
    return '${number(value)}원';
  }
}
