import 'package:flutter/material.dart';
import 'package:viola_shared/viola_shared.dart';
import '../../core/format/labels.dart';
import '../../core/state/app_state.dart';
import '../../core/theme/viola_theme.dart';
import '../../core/widgets/common_widgets.dart';
import '../../core/widgets/receipt_dialog.dart';
import 'pos_dialogs.dart';
import 'pos_models.dart';

/// Status as plain text next to a quiet tinted label (never colour alone).
Widget _statusLabel(String status) => StatusPill.fromStatus(status);

/// "Orders" section: today's and recent bills with the actions that apply to each.
class PosOrdersView extends StatefulWidget {
  final ViolaAppState state;
  final List<Map<String, dynamic>> orders;
  final bool loading;
  final String? error;
  final Future<void> Function() onRefresh;
  final void Function(Map<String, dynamic> order) onPay;
  final void Function(Map<String, dynamic> order) onResume;
  final void Function(Map<String, dynamic> order) onSplit;
  final void Function(Map<String, dynamic> order) onReceipt;
  final void Function(Map<String, dynamic> order) onRefund;

  const PosOrdersView({
    super.key,
    required this.state,
    required this.orders,
    required this.loading,
    required this.error,
    required this.onRefresh,
    required this.onPay,
    required this.onResume,
    required this.onSplit,
    required this.onReceipt,
    required this.onRefund,
  });

  @override
  State<PosOrdersView> createState() => _PosOrdersViewState();
}

class _PosOrdersViewState extends State<PosOrdersView> {
  String _filter = 'all';
  final _search = TextEditingController();

  static const _filters = {
    'all': 'All',
    'active': 'Open or on hold',
    'completed': 'Paid',
    'closed': 'Refunded or voided',
  };

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  bool _matches(Map<String, dynamic> o) {
    final st = (o['status'] ?? '').toString();
    switch (_filter) {
      case 'active':
        if (!['open', 'held', 'pending_review'].contains(st)) return false;
      case 'completed':
        if (st != 'completed') return false;
      case 'closed':
        if (!['refunded', 'partially_refunded', 'voided'].contains(st)) return false;
    }
    final q = _search.text.trim().toLowerCase();
    if (q.isEmpty) return true;
    return [o['order_number'], o['invoice_number'], o['customer_name'], o['table_number']]
        .any((v) => (v ?? '').toString().toLowerCase().contains(q));
  }

  @override
  Widget build(BuildContext context) {
    final gutter = pageGutter(context);
    if (widget.loading && widget.orders.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }
    if (widget.error != null && widget.orders.isEmpty) {
      return ErrorRetryPanel(message: widget.error!, onRetry: widget.onRefresh);
    }
    final shown = widget.orders.where(_matches).toList();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(gutter, ViolaSpace.s8, gutter, ViolaSpace.s8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                controller: _search,
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  hintText: 'Find a bill by number, name or table',
                  prefixIcon: const Icon(Icons.search_outlined),
                  suffixIcon: _search.text.isEmpty
                      ? null
                      : IconButton(
                          tooltip: 'Clear search',
                          icon: const Icon(Icons.close_outlined),
                          onPressed: () => setState(_search.clear),
                        ),
                ),
              ),
              const SizedBox(height: ViolaSpace.s8),
              Wrap(
                spacing: ViolaSpace.s8,
                runSpacing: ViolaSpace.s8,
                children: [
                  for (final e in _filters.entries)
                    OptionChip(label: e.value, selected: _filter == e.key, onTap: () => setState(() => _filter = e.key)),
                ],
              ),
              if (widget.error != null) ...[
                const SizedBox(height: ViolaSpace.s8),
                InlineError('Could not refresh the list. ${widget.error}'),
              ],
            ],
          ),
        ),
        Expanded(
          child: shown.isEmpty
              ? EmptyStatePanel(
                  icon: Icons.receipt_long_outlined,
                  title: widget.orders.isEmpty ? 'No bills yet' : 'No bills match',
                  message: widget.orders.isEmpty
                      ? 'Bills you take at the counter or over the phone will appear here.'
                      : 'Try another filter or clear the search.',
                  actionLabel: widget.orders.isEmpty ? 'Refresh' : 'Show all bills',
                  onAction: widget.orders.isEmpty
                      ? widget.onRefresh
                      : () => setState(() {
                            _filter = 'all';
                            _search.clear();
                          }),
                )
              : RefreshIndicator(
                  onRefresh: widget.onRefresh,
                  child: ListView.separated(
                    padding: EdgeInsets.fromLTRB(gutter, ViolaSpace.s8, gutter, ViolaSpace.s24),
                    itemCount: shown.length,
                    separatorBuilder: (_, __) => const SizedBox(height: ViolaSpace.s8),
                    itemBuilder: (_, i) => _orderCard(shown[i]),
                  ),
                ),
        ),
      ],
    );
  }

  Widget _orderCard(Map<String, dynamic> o) {
    final st = (o['status'] ?? '').toString();
    final canVoid = widget.state.hasPerm(Permissions.posVoidOrder);
    final canRefund = widget.state.hasPerm(Permissions.posRefund);
    final isPaid = st == 'completed' || st == 'partially_refunded';
    final isOpen = st == 'open' || st == 'held';
    final created = formatDateTimePkt(o['created_at']);
    final meta = <String>[
      kOrderTypeLabels[o['order_type']] ?? prettyCode(o['order_type']),
      prettyCode(o['order_source']),
      if (o['table_number'] != null) 'Table ${o['table_number']}',
      if ((o['customer_name'] ?? '').toString().isNotEmpty) o['customer_name'].toString(),
      if (created.isNotEmpty) created,
    ];
    return Container(
      padding: const EdgeInsets.all(ViolaSpace.s12),
      decoration: BoxDecoration(
        color: ViolaColors.surface,
        borderRadius: BorderRadius.circular(ViolaRadius.md),
        border: Border.all(color: ViolaColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Wrap(
                  spacing: ViolaSpace.s8,
                  runSpacing: ViolaSpace.s4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(o['order_number'].toString(), style: ViolaType.body16Bold),
                    _statusLabel(st),
                    if (o['kpra_status'] != null) Text('KPRA: ${prettyCode(o['kpra_status'])}', style: ViolaType.caption12Semi),
                    if (o['is_demo'] == true) const Text('Demo data', style: ViolaType.caption12Semi),
                  ],
                ),
              ),
              const SizedBox(width: ViolaSpace.s8),
              Text(formatPkr(o['total_paisa']), style: ViolaType.amount16()),
            ],
          ),
          const SizedBox(height: ViolaSpace.s4),
          Text(meta.join('  -  '), style: ViolaType.caption12),
          const SizedBox(height: ViolaSpace.s8),
          Wrap(
            spacing: ViolaSpace.s8,
            runSpacing: ViolaSpace.s8,
            children: [
              if (isOpen)
                ElevatedButton.icon(
                  onPressed: () => widget.onPay(o),
                  icon: const Icon(Icons.payments_outlined, size: 18),
                  label: const Text('Take payment'),
                ),
              if (st == 'held')
                OutlinedButton.icon(
                  onPressed: () => widget.onResume(o),
                  icon: const Icon(Icons.play_arrow_outlined, size: 18),
                  label: const Text('Resume'),
                ),
              if (isOpen)
                OutlinedButton.icon(
                  onPressed: () => widget.onSplit(o),
                  icon: const Icon(Icons.call_split_outlined, size: 18),
                  label: const Text('Split bill'),
                ),
              if (isPaid || st == 'refunded' || st == 'voided')
                OutlinedButton.icon(
                  onPressed: () => widget.onReceipt(o),
                  icon: const Icon(Icons.receipt_long_outlined, size: 18),
                  label: const Text('Receipt'),
                ),
              if ((isOpen || st == 'pending_review') && canVoid)
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(foregroundColor: ViolaColors.danger),
                  onPressed: () => widget.onRefund(o),
                  icon: const Icon(Icons.cancel_outlined, size: 18),
                  label: const Text('Void'),
                ),
              if (isPaid && canRefund)
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(foregroundColor: ViolaColors.danger),
                  onPressed: () => widget.onRefund(o),
                  icon: const Icon(Icons.undo_outlined, size: 18),
                  label: const Text('Refund or void'),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

/// "Shift" section: cash drawer shifts, plus a printer test.
class PosShiftView extends StatefulWidget {
  final ViolaAppState state;
  final List<Map<String, dynamic>> shifts;
  final bool loading;
  final String? error;
  final Future<void> Function() onRefresh;

  const PosShiftView({
    super.key,
    required this.state,
    required this.shifts,
    required this.loading,
    required this.error,
    required this.onRefresh,
  });

  @override
  State<PosShiftView> createState() => _PosShiftViewState();
}

class _PosShiftViewState extends State<PosShiftView> {
  bool _testing = false;
  String? _printerMessage;
  bool _printerFailed = false;

  Future<void> _testPrinter() async {
    setState(() {
      _testing = true;
      _printerMessage = null;
    });
    try {
      final res = await widget.state.api.get('/api/printers?branch_id=${widget.state.activeBranchId}');
      final printers = (res['printers'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();
      final receipt = printers.where((p) => p['role'] == 'receipt' && p['is_active'] != false).toList();
      final printer = receipt.where((p) => p['is_default'] == true).firstOrNull ?? receipt.firstOrNull ?? printers.firstOrNull;
      if (printer == null) {
        setState(() {
          _printerFailed = true;
          _printerMessage = 'No printer is set up yet. Add one in Settings.';
        });
        return;
      }
      final r = await widget.state.api.post('/api/printers/${printer['id']}/test');
      final job = r['print_job'] as Map<String, dynamic>?;
      if (!mounted) return;
      setState(() => _printerMessage = null);
      await showDialog<void>(
        context: context,
        builder: (_) => ReceiptStatusDialog(
          state: widget.state,
          title: 'Printer test: ${printer['name']}',
          receiptText: job?['payload_text']?.toString() ?? '',
          printJob: job,
        ),
      );
    } catch (e) {
      if (mounted) {
        setState(() {
          _printerFailed = true;
          _printerMessage = e.toString();
        });
      }
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  Future<void> _act(Future<bool> Function() action, String done) async {
    final ok = await action();
    if (ok) {
      if (mounted) showToast(context, done);
      await widget.onRefresh();
    }
  }

  @override
  Widget build(BuildContext context) {
    final gutter = pageGutter(context);
    if (widget.loading && widget.shifts.isEmpty) return const Center(child: CircularProgressIndicator());
    if (widget.error != null && widget.shifts.isEmpty) {
      return ErrorRetryPanel(message: widget.error!, onRetry: widget.onRefresh);
    }
    final open = widget.shifts.where((s) => s['status'] == 'open').firstOrNull;
    final canShift = widget.state.hasPerm(Permissions.posShiftManage);
    final canPrinter = widget.state.hasPerm(Permissions.posPrinterManage);
    return ListView(
      padding: EdgeInsets.fromLTRB(gutter, ViolaSpace.s8, gutter, ViolaSpace.s24),
      children: [
        ViolaPanel(
          title: open != null ? 'Shift ${open['id']} is open' : 'No cash shift is open',
          trailing: open != null ? _statusLabel('open') : null,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                open != null
                    ? '${open['register_name']}. Starting cash ${formatPkr(open['opening_cash_paisa'])}, opened by ${open['opened_by_name']}'
                        '${open['opened_at'] != null ? ' at ${formatTimePkt(open['opened_at'])}' : ''}.'
                    : 'Open a shift at the start of the day so the cash drawer can be reconciled when you close.',
                style: ViolaType.body14,
              ),
              if (canShift) ...[
                const SizedBox(height: ViolaSpace.s12),
                Wrap(
                  spacing: ViolaSpace.s8,
                  runSpacing: ViolaSpace.s8,
                  children: [
                    if (open == null)
                      ElevatedButton.icon(
                        onPressed: () => _act(() => showOpenShiftDialog(context, widget.state), 'Cash shift opened.'),
                        icon: const Icon(Icons.play_arrow_outlined, size: 18),
                        label: const Text('Open shift'),
                      )
                    else ...[
                      OutlinedButton.icon(
                        onPressed: () => _act(
                          () => showCashMovementDialog(context, widget.state, toInt(open['id'])),
                          'Cash movement saved.',
                        ),
                        icon: const Icon(Icons.swap_horiz_outlined, size: 18),
                        label: const Text('Cash in or out'),
                      ),
                      ElevatedButton.icon(
                        onPressed: () => _act(
                          () => showCloseShiftDialog(context, widget.state, toInt(open['id'])),
                          'Shift closed and reconciled.',
                        ),
                        icon: const Icon(Icons.lock_outline, size: 18),
                        label: const Text('Close shift'),
                      ),
                    ],
                  ],
                ),
              ],
            ],
          ),
        ),
        if (canPrinter) ...[
          const SizedBox(height: ViolaSpace.s16),
          ViolaPanel(
            title: 'Receipt printer',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Print a short test page to check the receipt printer is reachable.', style: ViolaType.body14),
                const SizedBox(height: ViolaSpace.s12),
                OutlinedButton.icon(
                  onPressed: _testing ? null : _testPrinter,
                  icon: _testing
                      ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.print_outlined, size: 18),
                  label: Text(_testing ? 'Sending test' : 'Print test page'),
                ),
                if (_printerMessage != null) ...[
                  const SizedBox(height: ViolaSpace.s12),
                  if (_printerFailed) InlineError(_printerMessage!) else Text(_printerMessage!, style: ViolaType.body14),
                ],
              ],
            ),
          ),
        ],
        const SizedBox(height: ViolaSpace.s24),
        const Text('Recent shifts', style: ViolaType.body16Bold),
        const SizedBox(height: ViolaSpace.s8),
        if (widget.error != null) ...[InlineError('Could not refresh shifts. ${widget.error}'), const SizedBox(height: ViolaSpace.s8)],
        if (widget.shifts.isEmpty)
          const EmptyStatePanel(
            icon: Icons.lock_clock_outlined,
            title: 'No shifts yet',
            message: 'Shifts you open and close will be listed here.',
          )
        else
          for (final s in widget.shifts)
            Padding(
              padding: const EdgeInsets.only(bottom: ViolaSpace.s8),
              child: Container(
                padding: const EdgeInsets.all(ViolaSpace.s12),
                decoration: BoxDecoration(
                  color: ViolaColors.surface,
                  borderRadius: BorderRadius.circular(ViolaRadius.md),
                  border: Border.all(color: ViolaColors.border),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(child: Text('Shift ${s['id']} - ${s['register_name']}', style: ViolaType.body14Bold)),
                        _statusLabel((s['status'] ?? '').toString()),
                      ],
                    ),
                    const SizedBox(height: ViolaSpace.s4),
                    Text(
                      'Starting ${formatPkr(s['opening_cash_paisa'])}  -  Expected ${formatPkr(s['expected_cash_paisa'])}'
                      '${s['counted_cash_paisa'] != null ? '  -  Counted ${formatPkr(s['counted_cash_paisa'])}  -  Difference ${formatPkr(s['cash_difference_paisa'])}' : ''}',
                      style: ViolaType.caption12,
                    ),
                  ],
                ),
              ),
            ),
      ],
    );
  }
}
