/// Pakistan Standard Time (Asia/Karachi, UTC+05:00) helpers.
/// Pakistan does not observe DST, so PKT is fixed at UTC+5.
class PktTime {
  static const Duration pktOffset = Duration(hours: 5);

  /// Converts any [DateTime] to a UTC-based representation shifted by +5 hours
  /// whose `.year/.month/.day/.hour/.minute/.second` fields equal Pakistan local time.
  static DateTime toPktWall(DateTime dt) => dt.toUtc().add(pktOffset);

  static DateTime nowPktWall() => toPktWall(DateTime.now());

  /// Formats as `YYYY-MM-DD` in PKT.
  static String formatDate(DateTime dt) {
    final w = toPktWall(dt);
    return '${w.year.toString().padLeft(4, '0')}-'
        '${w.month.toString().padLeft(2, '0')}-'
        '${w.day.toString().padLeft(2, '0')}';
  }

  /// Formats as `YYYY-MM-DD HH:MM:SS` in PKT (required by KPRA RIMS API).
  static String formatKpraDateTime(DateTime dt) {
    final w = toPktWall(dt);
    return '${formatDate(dt)} '
        '${w.hour.toString().padLeft(2, '0')}:'
        '${w.minute.toString().padLeft(2, '0')}:'
        '${w.second.toString().padLeft(2, '0')}';
  }

  /// Formats as readable café receipt time e.g. `07 Dec 2026, 05:15 PM PKT`.
  static String formatReceipt(DateTime dt) {
    const months = [
      'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun',
      'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
    ];
    final w = toPktWall(dt);
    final hour12 = w.hour % 12 == 0 ? 12 : w.hour % 12;
    final ampm = w.hour >= 12 ? 'PM' : 'AM';
    return '${w.day.toString().padLeft(2, '0')} ${months[w.month - 1]} ${w.year}, '
        '${hour12.toString().padLeft(2, '0')}:${w.minute.toString().padLeft(2, '0')} $ampm PKT';
  }

  /// Formats an hour bucket `0..23` as `09:00 - 10:00`.
  static String formatHourRange(int hour) {
    final next = (hour + 1) % 24;
    return '${hour.toString().padLeft(2, '0')}:00 - ${next.toString().padLeft(2, '0')}:00';
  }
}
