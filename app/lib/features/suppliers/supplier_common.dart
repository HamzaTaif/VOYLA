import 'dart:async';
import 'package:flutter/material.dart';
import 'package:viola_shared/viola_shared.dart';
import '../../core/format/labels.dart';
import '../../core/state/app_state.dart';
import '../../core/theme/viola_theme.dart';
import '../../core/widgets/common_widgets.dart';

/// A request to show one supplier, invoice or voucher (from an Overview alert or another screen).
class SupplierLink {
  final int id;
  final String target; // 'suppliers' | 'invoices'
  final int? supplierId;
  final int? invoiceId;
  final String? voucherNumber;
  final String? filter;

  const SupplierLink({
    required this.id,
    required this.target,
    this.supplierId,
    this.invoiceId,
    this.voucherNumber,
    this.filter,
  });
}

/// Suppliers, invoices and cash/bank accounts shared by the three Purchasing sections.
class SupplierStore extends ChangeNotifier {
  final ViolaAppState state;
  int _lastTick = 0;
  Timer? _tickDebounce;

  SupplierStore(this.state) {
    _lastTick = state.realtimeTick;
    state.addListener(_onAppState);
  }

  List<Map<String, dynamic>> suppliers = [];
  List<Map<String, dynamic>> invoices = [];
  List<Map<String, dynamic>> accounts = [];
  List<Map<String, dynamic>> ingredients = [];

  bool loaded = false;
  bool loading = true;
  bool refreshing = false;
  String? error;
  String? refreshError;
  String? ingredientsError;
  bool ingredientsLoading = false;

  final ValueNotifier<SupplierLink?> link = ValueNotifier<SupplierLink?>(null);
  int _linkSeq = 0;
  bool _disposed = false;

  @override
  void dispose() {
    _disposed = true;
    _tickDebounce?.cancel();
    state.removeListener(_onAppState);
    link.dispose();
    super.dispose();
  }

  void _onAppState() {
    if (_disposed) return;
    if (state.realtimeTick != _lastTick) {
      _lastTick = state.realtimeTick;
      final ev = state.lastRealtimeEvent;
      if (ev == null || ev == 'suppliers.updated' || ev == 'inventory.updated' || ev == 'accounting.updated') {
        _tickDebounce?.cancel();
        _tickDebounce = Timer(const Duration(seconds: 1), () {
          if (!_disposed && loaded && !loading && !refreshing) {
            load();
          }
        });
      }
    }
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<void> load() async {
    if (!loaded) {
      loading = true;
      error = null;
    } else {
      refreshing = true;
      refreshError = null;
    }
    _notify();
    try {
      final res = await Future.wait([
        state.api.get('/api/suppliers'),
        state.api.get('/api/supplier-invoices'),
      ]);
      suppliers = (res[0]['suppliers'] as List? ?? []).cast<Map<String, dynamic>>();
      invoices = (res[1]['invoices'] as List? ?? []).cast<Map<String, dynamic>>();
      if (state.hasPerm(Permissions.accountingView) || state.hasPerm(Permissions.supplierPay)) {
        try {
          final acc = await state.api.get('/api/accounting/accounts');
          accounts = (acc['accounts'] as List? ?? []).cast<Map<String, dynamic>>();
        } catch (_) {
          accounts = [];
        }
      }
      loaded = true;
      error = null;
    } catch (e) {
      if (!loaded) {
        error = e.toString();
      } else {
        refreshError = e.toString();
      }
    } finally {
      loading = false;
      refreshing = false;
      _notify();
    }
  }

  Future<void> loadIngredients() async {
    if (ingredientsLoading) return;
    ingredientsLoading = true;
    ingredientsError = null;
    _notify();
    try {
      final res = await state.api.get('/api/ingredients');
      ingredients = (res['ingredients'] as List? ?? []).cast<Map<String, dynamic>>();
    } catch (e) {
      ingredientsError = e.toString();
    } finally {
      ingredientsLoading = false;
      _notify();
    }
  }

  void openLink({
    required String target,
    int? supplierId,
    int? invoiceId,
    String? voucherNumber,
    String? filter,
  }) {
    link.value = SupplierLink(
      id: ++_linkSeq,
      target: target,
      supplierId: supplierId,
      invoiceId: invoiceId,
      voucherNumber: voucherNumber,
      filter: filter,
    );
  }

  Map<String, dynamic>? supplierById(int? id) {
    if (id == null) return null;
    for (final s in suppliers) {
      if (toInt(s['id']) == id) return s;
    }
    return null;
  }

  Map<String, dynamic>? invoiceById(int? id) {
    if (id == null) return null;
    for (final i in invoices) {
      if (toInt(i['id']) == id) return i;
    }
    return null;
  }

  Map<String, dynamic>? invoiceByVoucher(String? voucher) {
    if (voucher == null || voucher.isEmpty) return null;
    for (final i in invoices) {
      if ((i['voucher_number'] ?? '').toString().toLowerCase() == voucher.toLowerCase()) return i;
    }
    return null;
  }
}

// ---------------------------------------------------------------------------
// Dates, statuses and number formatting
// ---------------------------------------------------------------------------

DateTime? _ymd(dynamic v) {
  final m = RegExp(r'^(\d{4})-(\d{2})-(\d{2})').firstMatch((v ?? '').toString());
  if (m == null) return null;
  return DateTime.utc(int.parse(m.group(1)!), int.parse(m.group(2)!), int.parse(m.group(3)!));
}

/// `2026-12-07T00:00:00.000Z` or `2026-12-07` -> `2026-12-07`.
String ymdOf(dynamic v) {
  final d = _ymd(v);
  if (d == null) return '';
  return '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
}

/// Number of days an invoice is past its due date, or null when it is not overdue.
int? overdueDays(Map<String, dynamic> inv) {
  if (toInt(inv['balance_paisa']) <= 0) return null;
  final due = _ymd(inv['due_date']);
  final today = _ymd(todayPkt());
  if (due == null || today == null) return null;
  final days = today.difference(due).inDays;
  return days > 0 ? days : null;
}

String overdueText(int days) => days == 1 ? 'Overdue by 1 day' : 'Overdue by $days days';

/// Payment status in plain words: `posted` means nothing has been paid yet.
String invoiceStatusLabel(dynamic status) {
  switch ((status ?? '').toString()) {
    case 'posted':
      return 'Unpaid';
    case 'partially_paid':
      return 'Partially paid';
    case 'paid':
      return 'Paid';
    default:
      return prettyCode(status);
  }
}

Widget invoiceStatusPill(dynamic status) {
  final s = (status ?? '').toString();
  final label = invoiceStatusLabel(s);
  if (s == 'paid') {
    return StatusPill(
      label: label,
      fg: ViolaColors.success,
      bg: ViolaColors.successBg,
      borderColor: ViolaColors.successBorder,
    );
  }
  if (s == 'partially_paid') {
    return StatusPill(
      label: label,
      fg: ViolaColors.warning,
      bg: ViolaColors.warningBg,
      borderColor: ViolaColors.warningBorder,
    );
  }
  return StatusPill(
    label: label,
    fg: ViolaColors.ink,
    bg: ViolaColors.surfaceSubtle,
    borderColor: ViolaColors.border,
  );
}

Widget overduePill(int days) => StatusPill(
      label: overdueText(days),
      fg: ViolaColors.danger,
      bg: ViolaColors.dangerBg,
      borderColor: ViolaColors.dangerBorder,
    );

/// `30.000` -> `30`, `2.500` -> `2.5`.
String fmtQty(dynamic v) {
  final d = toDouble(v);
  if (d == d.roundToDouble()) return d.round().toString();
  var s = d.toStringAsFixed(3);
  while (s.endsWith('0')) {
    s = s.substring(0, s.length - 1);
  }
  return s;
}

/// Exact PKR text for an input prefill: `4680` or `4680.50` (never rounds paisa away).
String pkrInputText(int paisa) =>
    paisa % 100 == 0 ? (paisa ~/ 100).toString() : (paisa / 100).toStringAsFixed(2);

String paymentMethodLabel(dynamic code) {
  switch ((code ?? '').toString()) {
    case 'bank_transfer':
      return 'Bank transfer';
    case 'cash':
      return 'Cash';
    case 'cheque':
      return 'Cheque';
    case 'jazzcash':
      return 'JazzCash';
    default:
      return prettyCode(code);
  }
}

String ymdFromDate(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

/// Date picker that works on yyyy-MM-dd strings. Returns null when cancelled.
Future<String?> pickDay(BuildContext context, {String? current, String? helpText}) async {
  final today = _ymd(todayPkt()) ?? DateTime.now();
  final initial = _ymd(current) ?? today;
  final picked = await showDatePicker(
    context: context,
    initialDate: initial,
    firstDate: DateTime(2020),
    lastDate: DateTime(today.year + 2),
    helpText: helpText,
  );
  if (picked == null) return null;
  return ymdFromDate(picked);
}

// ---------------------------------------------------------------------------
// Small shared widgets
// ---------------------------------------------------------------------------

/// Label on the left, value (tabular figures, right aligned) on the right.
class KeyValueRow extends StatelessWidget {
  final String label;
  final String value;
  final String? hint;
  final bool strong;
  final Color color;

  const KeyValueRow({
    super.key,
    required this.label,
    required this.value,
    this.hint,
    this.strong = false,
    this.color = ViolaColors.ink,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: ViolaSpace.s4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label, style: strong ? ViolaType.body14Bold : ViolaType.body14.copyWith(color: ViolaColors.muted)),
                if (hint != null) Text(hint!, style: ViolaType.caption12),
              ],
            ),
          ),
          const SizedBox(width: ViolaSpace.s12),
          Text(value, textAlign: TextAlign.right, style: strong ? ViolaType.amount16(color: color) : ViolaType.amount14(color: color)),
        ],
      ),
    );
  }
}

/// Plain text block that says something went wrong (or worked) next to the action.
class InlineMessage extends StatelessWidget {
  final String message;
  final bool isError;
  final IconData? icon;

  const InlineMessage(this.message, {super.key, this.isError = false, this.icon});

  @override
  Widget build(BuildContext context) {
    final fg = isError ? ViolaColors.danger : ViolaColors.success;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(ViolaSpace.s12),
      decoration: BoxDecoration(
        color: isError ? ViolaColors.dangerBg : ViolaColors.successBg,
        borderRadius: BorderRadius.circular(ViolaRadius.md),
        border: Border.all(color: isError ? ViolaColors.dangerBorder : ViolaColors.successBorder),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon ?? (isError ? Icons.error_outline : Icons.check_circle_outline), size: 20, color: fg),
          const SizedBox(width: ViolaSpace.s8),
          Expanded(child: Text(message, style: ViolaType.body14Semi.copyWith(color: ViolaColors.ink))),
        ],
      ),
    );
  }
}

/// Calm notice (neutral or amber) used for explanations such as "why is this disabled".
class NoticeBox extends StatelessWidget {
  final String message;
  final bool warn;
  const NoticeBox(this.message, {super.key, this.warn = false});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(ViolaSpace.s12),
      decoration: BoxDecoration(
        color: warn ? ViolaColors.warningBg : ViolaColors.surfaceSubtle,
        borderRadius: BorderRadius.circular(ViolaRadius.md),
        border: Border.all(color: warn ? ViolaColors.warningBorder : ViolaColors.border),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.info_outline, size: 20, color: warn ? ViolaColors.warning : ViolaColors.muted),
          const SizedBox(width: ViolaSpace.s8),
          Expanded(child: Text(message, style: ViolaType.body14)),
        ],
      ),
    );
  }
}

/// Banner shown when a background refresh failed but earlier data is still on screen.
class RefreshErrorBanner extends StatelessWidget {
  final SupplierStore store;
  const RefreshErrorBanner({super.key, required this.store});

  @override
  Widget build(BuildContext context) {
    if (store.refreshError == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: ViolaSpace.s12),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: ViolaSpace.s12, vertical: ViolaSpace.s4),
        decoration: BoxDecoration(
          color: ViolaColors.warningBg,
          borderRadius: BorderRadius.circular(ViolaRadius.md),
          border: Border.all(color: ViolaColors.warningBorder),
        ),
        child: Row(
          children: [
            Expanded(
              child: Text(
                'Could not refresh. You are seeing the last loaded data. ${store.refreshError}',
                style: ViolaType.body14,
              ),
            ),
            TextButton(onPressed: store.load, child: const Text('Retry')),
          ],
        ),
      ),
    );
  }
}

/// A date shown as a 48 px button with a label (used instead of typing YYYY-MM-DD).
class DateField extends StatelessWidget {
  final String label;
  final String? value; // yyyy-MM-dd
  final VoidCallback onPick;
  final VoidCallback? onClear;
  final String emptyText;

  const DateField({
    super.key,
    required this.label,
    required this.value,
    required this.onPick,
    this.onClear,
    this.emptyText = 'Any date',
  });

  @override
  Widget build(BuildContext context) {
    final has = value != null && value!.isNotEmpty;
    return Semantics(
      button: true,
      label: '$label: ${has ? formatDay(value) : emptyText}',
      child: InkWell(
        borderRadius: BorderRadius.circular(ViolaRadius.md),
        onTap: onPick,
        child: InputDecorator(
          decoration: InputDecoration(
            labelText: label,
            suffixIcon: has && onClear != null
                ? IconButton(
                    tooltip: 'Clear $label',
                    icon: const Icon(Icons.close_outlined, size: 18),
                    onPressed: onClear,
                  )
                : const Icon(Icons.calendar_today_outlined, size: 18),
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: ViolaSpace.s24),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(
                has ? formatDay(value) : emptyText,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: has ? ViolaType.body14 : ViolaType.body14.copyWith(color: ViolaColors.subtle),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Dialog frame: centered dialog on desktop, full screen on phones
// ---------------------------------------------------------------------------

Future<T?> showSupplierDialog<T>(
  BuildContext context, {
  required Widget Function(BuildContext context, bool fullscreen) builder,
  double maxWidth = 640,
  bool dismissible = true,
}) {
  final phone = isPhoneWidth(context);
  return showDialog<T>(
    context: context,
    barrierDismissible: dismissible,
    builder: (ctx) {
      if (phone) {
        return Dialog.fullscreen(child: SafeArea(child: builder(ctx, true)));
      }
      final h = MediaQuery.sizeOf(ctx).height;
      return Dialog(
        insetPadding: const EdgeInsets.all(ViolaSpace.s24),
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: maxWidth, maxHeight: h * 0.9),
          child: builder(ctx, false),
        ),
      );
    },
  );
}

class SupplierDialogFrame extends StatelessWidget {
  final String title;
  final String? subtitle;
  final Widget? titleTrailing;
  final bool fullscreen;
  final Widget body;
  final Widget? message;
  final List<Widget> actions;
  final String closeLabel;

  const SupplierDialogFrame({
    super.key,
    required this.title,
    required this.fullscreen,
    required this.body,
    this.subtitle,
    this.titleTrailing,
    this.message,
    this.actions = const [],
    this.closeLabel = 'Close',
  });

  @override
  Widget build(BuildContext context) {
    final scroll = SingleChildScrollView(
      padding: const EdgeInsets.all(ViolaSpace.s16),
      child: body,
    );
    return Column(
      mainAxisSize: fullscreen ? MainAxisSize.max : MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(ViolaSpace.s16, ViolaSpace.s8, ViolaSpace.s8, ViolaSpace.s8),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Semantics(header: true, child: Text(title, style: ViolaType.title20)),
                    if (subtitle != null && subtitle!.isNotEmpty)
                      Text(subtitle!, style: ViolaType.body14.copyWith(color: ViolaColors.muted)),
                  ],
                ),
              ),
              if (titleTrailing != null) ...[
                const SizedBox(width: ViolaSpace.s8),
                titleTrailing!,
              ],
              IconButton(
                tooltip: closeLabel,
                icon: const Icon(Icons.close_outlined),
                onPressed: () => Navigator.of(context).maybePop(),
              ),
            ],
          ),
        ),
        const Divider(),
        if (fullscreen) Expanded(child: scroll) else Flexible(child: scroll),
        if (message != null) ...[
          const Divider(),
          Padding(padding: const EdgeInsets.fromLTRB(ViolaSpace.s16, ViolaSpace.s12, ViolaSpace.s16, 0), child: message),
        ],
        if (actions.isNotEmpty) ...[
          if (message == null) const Divider(),
          Padding(
            padding: const EdgeInsets.all(ViolaSpace.s16),
            child: fullscreen
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (var i = actions.length - 1; i >= 0; i--) ...[
                        if (i < actions.length - 1) const SizedBox(height: ViolaSpace.s8),
                        actions[i],
                      ],
                    ],
                  )
                : Wrap(
                    alignment: WrapAlignment.end,
                    spacing: ViolaSpace.s8,
                    runSpacing: ViolaSpace.s8,
                    children: actions,
                  ),
          ),
        ],
      ],
    );
  }
}
