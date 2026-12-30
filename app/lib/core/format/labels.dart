import 'package:viola_shared/viola_shared.dart';

/// Plain-language labels for codes the backend stores (`partially_paid`, `bank_transfer`, ...)
/// and café-local (PKT) date and time formats. Screens should use these instead of showing raw values.

const Map<String, String> _knownLabels = {
  'partially_paid': 'Partially paid',
  'partially_refunded': 'Partially refunded',
  'posted': 'Posted',
  'paid': 'Paid',
  'reversed': 'Reversed',
  'cogs': 'Cost of goods sold',
  'direct_api': 'Direct to KPRA',
  'windows_spooler': 'Windows printer',
  'windows_utility': 'Windows utility',
  'simulator': 'Simulated',
  'espresso_bar': 'Espresso bar',
  'hot_kitchen': 'Hot kitchen',
  'bakery': 'Bakery',
  'all': 'All stations',
  'owner': 'Owner',
  'manager': 'Manager',
  'earn': 'Earned',
  'redeem': 'Redeemed',
  'clocked_in': 'Clocked in',
  'clocked_out': 'Clocked out',
  'bank_transfer': 'Bank transfer',
  'sadapay': 'SadaPay',
  'jazzcash': 'JazzCash',
  'easypaisa': 'EasyPaisa',
  'card': 'Credit / Debit Card',
  'cash': 'Cash',
  'loyalty_points': 'Loyalty points',
  'supplier_spoilage': 'Supplier wastage',
  'ready_to_cook_prep': 'Ready-to-cook prep waste',
  'kitchen_violation': 'Order violation waste',
  'customer_refund': 'Refund waste',
  'violated_replaced': 'Violated & replaced',
  'fingerprint': 'Fingerprint',
  'biometric_device': 'Biometric scanner',
  'pending_settlement': 'Pending settlement',
  'settled': 'Settled',
  'deposit_from_till': 'Till drop to Safe',
  'owner_deposit': 'Owner deposit',
  'owner_withdrawal': 'Owner withdrawal',
  'bank_deposit': 'Bank deposit',
  'expense_payout': 'Safe payout',
  'dine_in': 'Dine-in',
  'takeaway': 'Takeaway',
  'pickup': 'Pickup',
  'delivery': 'Delivery',
  'counter': 'Counter',
  'phone': 'Phone',
  'waiter_app': 'Waiter phone',
  'online_menu': 'Customer self-order (retired)',
  'pending_review': 'Awaiting review',
  'sold_out': 'Sold out',
  'low_stock': 'Low stock',
  'kpra_submitted': 'KPRA submitted',
  'new': 'New',
  'preparing': 'Preparing',
  'ready': 'Ready',
  'served': 'Served',
  'completed': 'Completed',
  'refunded': 'Refunded',
  'voided': 'Voided',
  'open': 'Open',
  'held': 'On hold',
  'pending': 'Waiting',
  'submitted': 'Submitted',
  'failed': 'Failed',
  'printed': 'Printed',
  'queued': 'Queued',
};

/// `partially_paid` -> `Partially paid`; unknown codes become Sentence case words.
String prettyCode(dynamic code) {
  final raw = (code ?? '').toString().trim();
  if (raw.isEmpty) return '';
  final known = _knownLabels[raw.toLowerCase()];
  if (known != null) return known;
  final words = raw.replaceAll('_', ' ').replaceAll(RegExp(r'\s+'), ' ').trim().toLowerCase();
  if (words.isEmpty) return '';
  return '${words[0].toUpperCase()}${words.substring(1)}';
}

const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
const _weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

DateTime? _parseDay(String ymd) {
  final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2})').firstMatch(ymd);
  if (m == null) return null;
  return DateTime.utc(int.parse(m.group(1)!), int.parse(m.group(2)!), int.parse(m.group(3)!));
}

/// `2026-12-07` -> `7 Dec 2026` (a business date, already café-local, no timezone shift).
String formatDay(dynamic ymd) {
  final d = _parseDay((ymd ?? '').toString());
  if (d == null) return (ymd ?? '').toString();
  return '${d.day} ${_months[d.month - 1]} ${d.year}';
}

/// `2026-12-07` -> `Mon 7 Dec`.
String formatDayShort(dynamic ymd) {
  final d = _parseDay((ymd ?? '').toString());
  if (d == null) return (ymd ?? '').toString();
  return '${_weekdays[d.weekday - 1]} ${d.day} ${_months[d.month - 1]}';
}

/// `2026-12-07` -> `7 Dec`.
String formatDayTiny(dynamic ymd) {
  final d = _parseDay((ymd ?? '').toString());
  if (d == null) return (ymd ?? '').toString();
  return '${d.day} ${_months[d.month - 1]}';
}

DateTime? _parseInstant(dynamic v) {
  if (v == null) return null;
  if (v is DateTime) return v;
  return DateTime.tryParse(v.toString());
}

/// UTC timestamp from the API -> café-local `7 Dec, 8:15 PM`.
String formatDateTimePkt(dynamic iso) {
  final t = _parseInstant(iso);
  if (t == null) return '';
  final w = PktTime.toPktWall(t);
  final h12 = w.hour % 12 == 0 ? 12 : w.hour % 12;
  final ampm = w.hour >= 12 ? 'PM' : 'AM';
  return '${w.day} ${_months[w.month - 1]}, $h12:${w.minute.toString().padLeft(2, '0')} $ampm';
}

/// UTC timestamp from the API -> café-local `8:15 PM`.
String formatTimePkt(dynamic iso) {
  final t = _parseInstant(iso);
  if (t == null) return '';
  final w = PktTime.toPktWall(t);
  final h12 = w.hour % 12 == 0 ? 12 : w.hour % 12;
  return '$h12:${w.minute.toString().padLeft(2, '0')} ${w.hour >= 12 ? 'PM' : 'AM'}';
}

/// Hour 14 -> `2 PM`.
String formatHourShort(int hour) {
  final h12 = hour % 12 == 0 ? 12 : hour % 12;
  return '$h12 ${hour >= 12 ? 'PM' : 'AM'}';
}

/// `14` -> `2-3 PM` style window for headings.
String formatHourWindow(int hour) {
  final next = (hour + 1) % 24;
  final a = hour % 12 == 0 ? 12 : hour % 12;
  final b = next % 12 == 0 ? 12 : next % 12;
  final sameHalf = (hour >= 12) == (next >= 12) && next != 0;
  final aMer = hour >= 12 ? 'PM' : 'AM';
  final bMer = next >= 12 ? 'PM' : 'AM';
  return sameHalf ? '$a-$b $bMer' : '$a $aMer-$b $bMer';
}

/// Short wait text: under a minute -> `<1 min`, then `12 min`, then `1 h 05 min`.
String formatWait(Duration d) {
  final mins = d.inMinutes;
  if (mins < 1) return '<1 min';
  if (mins < 60) return '$mins min';
  return '${mins ~/ 60} h ${(mins % 60).toString().padLeft(2, '0')} min';
}

/// Compact PKR for chart axes and heat-map cells, e.g. `PKR 12.3k`, `PKR 1.2M`, `PKR 480`.
String formatCompactPkr(num paisa, {bool prefix = true}) {
  final rupees = paisa / 100;
  String body;
  if (rupees.abs() >= 1000000) {
    body = '${(rupees / 1000000).toStringAsFixed(1)}M';
  } else if (rupees.abs() >= 1000) {
    final k = rupees / 1000;
    body = '${k.toStringAsFixed(k.abs() >= 100 ? 0 : 1)}k';
  } else {
    body = rupees.round().toString();
  }
  body = body.replaceFirst(RegExp(r'\.0(?=[kM]|$)'), '');
  return prefix ? 'PKR $body' : body;
}

/// ISO range helpers (business dates are PKT).
String todayPkt() => PktTime.formatDate(DateTime.now());

String shiftDay(String ymd, int days) {
  final d = _parseDay(ymd) ?? DateTime.now().toUtc();
  final n = d.add(Duration(days: days));
  return '${n.year.toString().padLeft(4, '0')}-${n.month.toString().padLeft(2, '0')}-${n.day.toString().padLeft(2, '0')}';
}

/// "1 bill" / "2 bills".
String billCount(num n) => '${n.toInt()} ${n.toInt() == 1 ? 'bill' : 'bills'}';
