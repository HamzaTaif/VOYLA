/// Precision monetary representation in Pakistani Rupees (PKR), stored as integer paisa.
/// 1 PKR = 100 paisa.
class Money implements Comparable<Money> {
  final int paisa;

  const Money(this.paisa);

  static const Money zero = Money(0);

  factory Money.fromPkr(num rupees) => Money((rupees * 100).round());

  factory Money.fromPaisa(int paisa) => Money(paisa);

  /// Parses strings like "450", "450.50", "PKR 1,250.00".
  factory Money.parse(String input) {
    final cleaned = input
        .replaceAll(RegExp(r'PKR|Rs\.?|Rs|,|\s', caseSensitive: false), '')
        .trim();
    if (cleaned.isEmpty) return Money.zero;
    final negative = cleaned.startsWith('-');
    final unsigned = negative ? cleaned.substring(1) : cleaned;
    final parts = unsigned.split('.');
    if (parts.length > 2) {
      throw FormatException('Invalid money value: $input');
    }
    final whole = int.parse(parts[0].isEmpty ? '0' : parts[0]);
    var frac = 0;
    if (parts.length == 2 && parts[1].isNotEmpty) {
      final f = parts[1].padRight(2, '0');
      frac = int.parse(f.substring(0, 2));
      if (f.length > 2 && int.parse(f[2]) >= 5) {
        frac += 1;
      }
    }
    final total = whole * 100 + frac;
    return Money(negative ? -total : total);
  }

  double get pkr => paisa / 100.0;

  Money operator +(Money other) => Money(paisa + other.paisa);
  Money operator -(Money other) => Money(paisa - other.paisa);
  Money operator -() => Money(-paisa);
  Money multiplyInt(int qty) => Money(paisa * qty);

  /// Multiplies by a percentage (e.g. tax rate 16.0 => 16%) using half-up integer rounding.
  /// Uses BigInt so multi-lac / crore totals never overflow even on JS 53-bit targets.
  Money percent(num ratePercent) {
    final basisPoints = (ratePercent * 100).round(); // 16.0% -> 1600 bp
    final numerator = BigInt.from(paisa) * BigInt.from(basisPoints);
    final absNum = numerator.abs();
    final rounded = ((absNum + BigInt.from(5000)) ~/ BigInt.from(10000)).toInt();
    return Money(numerator.isNegative ? -rounded : rounded);
  }

  /// Splits this Money evenly across [parts] ways, distributing any remainder paisa
  /// deterministically to the first shares so sum(shares) == this.
  List<Money> splitEvenly(int parts) {
    if (parts <= 0) {
      throw ArgumentError.value(parts, 'parts', 'Must be positive');
    }
    final base = paisa ~/ parts;
    final rem = paisa.remainder(parts);
    final step = rem >= 0 ? 1 : -1;
    final absRem = rem.abs();
    return List.generate(
      parts,
      (i) => Money(base + (i < absRem ? step : 0)),
    );
  }

  /// Formats as Pakistani Rupee string, e.g. "PKR 1,250" or "PKR 1,250.50".
  String format({bool showDecimals = false, bool showSymbol = true}) {
    final neg = paisa < 0;
    final absPaisa = paisa.abs();
    final whole = absPaisa ~/ 100;
    final frac = absPaisa % 100;
    final wholeStr = _formatWithCommas(whole);
    final sign = neg ? '-' : '';
    final prefix = showSymbol ? 'PKR ' : '';
    if (showDecimals || frac != 0) {
      return '$sign$prefix$wholeStr.${frac.toString().padLeft(2, '0')}';
    }
    return '$sign$prefix$wholeStr';
  }

  /// Numeric string with 2 decimals suitable for KPRA & accounting JSON ("1250.00").
  String toDecimalString() {
    final neg = paisa < 0;
    final absPaisa = paisa.abs();
    final whole = absPaisa ~/ 100;
    final frac = absPaisa % 100;
    return '${neg ? '-' : ''}$whole.${frac.toString().padLeft(2, '0')}';
  }

  static String _formatWithCommas(int value) {
    final s = value.toString();
    final buf = StringBuffer();
    for (var i = 0; i < s.length; i++) {
      final posFromEnd = s.length - i;
      buf.write(s[i]);
      if (posFromEnd > 1 && posFromEnd % 3 == 1) {
        buf.write(',');
      }
    }
    return buf.toString();
  }

  @override
  int compareTo(Money other) => paisa.compareTo(other.paisa);

  @override
  bool operator ==(Object other) => other is Money && other.paisa == paisa;

  @override
  int get hashCode => paisa.hashCode;

  @override
  String toString() => format();
}
