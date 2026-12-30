import 'package:flutter/material.dart';
import 'package:viola_shared/viola_shared.dart';
import '../../core/format/labels.dart';
import '../../core/state/app_state.dart';
import '../../core/theme/viola_theme.dart';
import '../../core/widgets/common_widgets.dart';
import 'supplier_common.dart';

/// Opens a purchase voucher over whatever is on screen; closing it returns to the same place.
Future<void> showPurchaseVoucher(
  BuildContext context, {
  required ViolaAppState state,
  required SupplierStore store,
  required int invoiceId,
  String closeLabel = 'Close',
}) {
  return showSupplierDialog<void>(
    context,
    builder: (ctx, fullscreen) => PurchaseVoucherView(
      state: state,
      store: store,
      invoiceId: invoiceId,
      fullscreen: fullscreen,
      closeLabel: closeLabel,
    ),
  );
}

Future<void> showPaymentVoucher(
  BuildContext context, {
  required ViolaAppState state,
  required SupplierStore store,
  required int paymentId,
  String closeLabel = 'Close',
}) {
  return showSupplierDialog<void>(
    context,
    builder: (ctx, fullscreen) => PaymentVoucherView(
      state: state,
      store: store,
      paymentId: paymentId,
      fullscreen: fullscreen,
      closeLabel: closeLabel,
    ),
  );
}

/// Receives the stock of one invoice into inventory. Returns an error text, or null on success.
Future<String?> receiveInvoiceStock(ViolaAppState state, SupplierStore store, int invoiceId) async {
  try {
    await state.api.post('/api/supplier-invoices/$invoiceId/receive');
    await store.load();
    return null;
  } catch (e) {
    return e.toString();
  }
}

class _VoucherLoading extends StatelessWidget {
  const _VoucherLoading();
  @override
  Widget build(BuildContext context) => const SizedBox(
        height: 160,
        child: Center(child: CircularProgressIndicator()),
      );
}

class _VoucherError extends StatelessWidget {
  final String message;
  final VoidCallback onRetry;
  const _VoucherError({required this.message, required this.onRetry});
  @override
  Widget build(BuildContext context) => SizedBox(
        height: 280,
        child: ErrorRetryPanel(message: message, onRetry: onRetry),
      );
}

/// One tappable row inside a voucher (linked payment or linked invoice).
class _LinkRow extends StatelessWidget {
  final String title;
  final String subtitle;
  final String amount;
  final String amountLabel;
  final VoidCallback onTap;

  const _LinkRow({
    required this.title,
    required this.subtitle,
    required this.amount,
    required this.amountLabel,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: ViolaSpace.s8),
      child: Material(
        color: ViolaColors.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(ViolaRadius.md),
          side: const BorderSide(color: ViolaColors.border),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(ViolaRadius.md),
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 56),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: ViolaSpace.s12, vertical: ViolaSpace.s8),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(title, style: ViolaType.body14Semi),
                        Text(subtitle, style: ViolaType.caption12),
                        const Text('View voucher', style: ViolaType.caption12Semi),
                      ],
                    ),
                  ),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(amountLabel, style: ViolaType.caption12),
                      Text(amount, style: ViolaType.amount14()),
                    ],
                  ),
                  const Icon(Icons.chevron_right_outlined, color: ViolaColors.subtle),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class PurchaseVoucherView extends StatefulWidget {
  final ViolaAppState state;
  final SupplierStore store;
  final int invoiceId;
  final bool fullscreen;
  final String closeLabel;

  const PurchaseVoucherView({
    super.key,
    required this.state,
    required this.store,
    required this.invoiceId,
    required this.fullscreen,
    this.closeLabel = 'Close',
  });

  @override
  State<PurchaseVoucherView> createState() => _PurchaseVoucherViewState();
}

class _PurchaseVoucherViewState extends State<PurchaseVoucherView> {
  Map<String, dynamic>? _v;
  bool _loading = true;
  bool _busy = false;
  String? _error;
  String? _actionError;
  String? _actionNote;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = _v == null;
      _error = null;
    });
    try {
      final res = await widget.state.api.get('/api/supplier-invoices/${widget.invoiceId}/voucher');
      if (!mounted) return;
      setState(() => _v = res['voucher'] as Map<String, dynamic>);
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _receive() async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Receive stock into inventory?'),
        content: const Text('All line items on this invoice will be added to stock.'),
        actions: [
          OutlinedButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          ElevatedButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Receive stock')),
        ],
      ),
    );
    if (confirm != true || !mounted) return;
    setState(() {
      _busy = true;
      _actionError = null;
      _actionNote = null;
    });
    final err = await receiveInvoiceStock(widget.state, widget.store, widget.invoiceId);
    if (!mounted) return;
    setState(() {
      _busy = false;
      if (err != null) {
        _actionError = friendlyError(err);
      } else {
        _actionNote = 'Stock received into inventory.';
      }
    });
    if (err == null) await _load();
  }

  Future<void> _pay() async {
    final v = _v;
    if (v == null) return;
    final paid = await showRecordPaymentDialog(context, state: widget.state, store: widget.store, invoice: v);
    if (paid == true && mounted) {
      setState(() {
        _actionError = null;
        _actionNote = 'Payment saved.';
      });
      await _load();
    }
  }

  Future<void> _editInvoice() async {
    final v = _v;
    if (v == null) return;
    final invNoCtrl = TextEditingController(text: (v['invoice_number'] ?? '').toString());
    final dateCtrl = TextEditingController(text: (v['invoice_date'] ?? '').toString().split('T').first);
    final dueCtrl = TextEditingController(text: (v['due_date'] ?? '').toString().split('T').first);
    final taxCtrl = TextEditingController(text: (toInt(v['tax_paisa']) / 100.0).toStringAsFixed(0));
    final notesCtrl = TextEditingController(text: (v['notes'] ?? '').toString());
    final reasonCtrl = TextEditingController();
    String? err;
    var saving = false;

    final saved = await showDialog<bool>(
      context: context,
      builder: (dCtx) => StatefulBuilder(
        builder: (dCtx, setModal) => AlertDialog(
          title: Text('Edit Invoice ${v['voucher_number']}'),
          content: SizedBox(
            width: 440,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(controller: invNoCtrl, decoration: const InputDecoration(labelText: 'Supplier invoice number')),
                  const SizedBox(height: ViolaSpace.s8),
                  Row(
                    children: [
                      Expanded(child: TextField(controller: dateCtrl, decoration: const InputDecoration(labelText: 'Invoice date (YYYY-MM-DD)'))),
                      const SizedBox(width: ViolaSpace.s8),
                      Expanded(child: TextField(controller: dueCtrl, decoration: const InputDecoration(labelText: 'Due date (YYYY-MM-DD)'))),
                    ],
                  ),
                  const SizedBox(height: ViolaSpace.s8),
                  TextField(
                    controller: taxCtrl,
                    keyboardType: const TextInputType.numberWithOptions(decimal: true),
                    decoration: const InputDecoration(labelText: 'Tax (PKR)', prefixText: 'PKR '),
                  ),
                  const SizedBox(height: ViolaSpace.s8),
                  TextField(controller: notesCtrl, decoration: const InputDecoration(labelText: 'Notes')),
                  const SizedBox(height: ViolaSpace.s8),
                  TextField(
                    controller: reasonCtrl,
                    decoration: const InputDecoration(labelText: 'Edit reason (audit log)', hintText: 'e.g. Fixed bill number / tax typo'),
                  ),
                  if (err != null) ...[
                    const SizedBox(height: ViolaSpace.s8),
                    InlineMessage(err!, isError: true),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: saving ? null : () => Navigator.pop(dCtx, false), child: const Text('Cancel')),
            ElevatedButton(
              onPressed: saving
                  ? null
                  : () async {
                      setModal(() {
                        saving = true;
                        err = null;
                      });
                      try {
                        final taxPaisa = (double.tryParse(taxCtrl.text.trim()) ?? 0) * 100;
                        await widget.state.api.put('/api/supplier-invoices/${widget.invoiceId}', {
                          'invoice_number': invNoCtrl.text.trim(),
                          'invoice_date': dateCtrl.text.trim(),
                          if (dueCtrl.text.trim().isNotEmpty) 'due_date': dueCtrl.text.trim(),
                          'tax_paisa': taxPaisa.round(),
                          'notes': notesCtrl.text.trim(),
                          'reason': reasonCtrl.text.trim().isEmpty ? 'Manual invoice edit' : reasonCtrl.text.trim(),
                        });
                        await widget.store.load();
                        if (dCtx.mounted) Navigator.pop(dCtx, true);
                      } catch (e) {
                        setModal(() {
                          saving = false;
                          err = friendlyError(e);
                        });
                      }
                    },
              child: Text(saving ? 'Saving...' : 'Save changes'),
            ),
          ],
        ),
      ),
    );
    invNoCtrl.dispose();
    dateCtrl.dispose();
    dueCtrl.dispose();
    taxCtrl.dispose();
    notesCtrl.dispose();
    reasonCtrl.dispose();
    if (saved == true && mounted) {
      setState(() {
        _actionError = null;
        _actionNote = 'Invoice updated and accounting ledger synced.';
      });
      await _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    final v = _v;
    final canReceive = widget.state.hasPerm(Permissions.purchasesPost);
    final canPay = widget.state.hasPerm(Permissions.supplierPay);
    final balance = v == null ? 0 : toInt(v['balance_paisa']);
    final received = v != null && v['stock_received'] == true;

    Widget body;
    if (_loading) {
      body = const _VoucherLoading();
    } else if (v == null) {
      body = _VoucherError(message: _error ?? 'Voucher not found.', onRetry: _load);
    } else {
      final lines = (v['lines'] as List? ?? []).cast<Map<String, dynamic>>();
      final pays = (v['linked_payments'] as List? ?? []).cast<Map<String, dynamic>>();
      final days = overdueDays(v);
      final supplier = widget.store.supplierById(toInt(v['supplier_id']));
      body = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (_actionError != null) ...[InlineMessage(_actionError!, isError: true), const SizedBox(height: ViolaSpace.s12)],
          if (_actionNote != null) ...[InlineMessage(_actionNote!), const SizedBox(height: ViolaSpace.s12)],
          Text('${v['supplier_name']} (${v['supplier_code']})', style: ViolaType.body16Bold),
          const SizedBox(height: ViolaSpace.s4),
          Text('Supplier invoice number: ${v['invoice_number']}', style: ViolaType.body14),
          Text('Invoice date: ${formatDay(v['invoice_date'])}', style: ViolaType.body14),
          Text('Due date: ${formatDay(v['due_date'])}', style: ViolaType.body14),
          const SizedBox(height: ViolaSpace.s8),
          Wrap(
            spacing: ViolaSpace.s8,
            runSpacing: ViolaSpace.s8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              invoiceStatusPill(v['status']),
              if (days != null) overduePill(days),
            ],
          ),
          const SizedBox(height: ViolaSpace.s12),
          Text(
            received
                ? 'Stock received into ${v['storage_location_name']}${v['received_at'] != null ? ' on ${formatDateTimePkt(v['received_at'])}' : ''}.'
                : 'Stock not received yet. Receive it so inventory counts match this delivery.',
            style: ViolaType.body14Semi.copyWith(color: received ? ViolaColors.ink : ViolaColors.warning),
          ),
          if ((v['notes'] ?? '').toString().isNotEmpty) ...[
            const SizedBox(height: ViolaSpace.s4),
            Text('Notes: ${v['notes']}', style: ViolaType.body14.copyWith(color: ViolaColors.muted)),
          ],
          const SizedBox(height: ViolaSpace.s16),
          const Divider(),
          const SizedBox(height: ViolaSpace.s12),
          const Text('Items bought', style: ViolaType.body16Bold),
          const SizedBox(height: ViolaSpace.s8),
          for (final l in lines)
            Padding(
              padding: const EdgeInsets.only(bottom: ViolaSpace.s8),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('${l['ingredient_name']} (${l['ingredient_sku']})', style: ViolaType.body14Semi),
                        Text(
                          '${fmtQty(l['quantity_entered'])} ${l['unit_entered']} at ${formatPkr(l['unit_price_paisa'], showDecimals: toInt(l['unit_price_paisa']) % 100 != 0)} per ${l['unit_entered']}',
                          style: ViolaType.caption12,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: ViolaSpace.s12),
                  Text(formatPkr(l['line_total_paisa']), style: ViolaType.amount14()),
                ],
              ),
            ),
          const Divider(),
          const SizedBox(height: ViolaSpace.s8),
          if (toInt(v['tax_paisa']) > 0) KeyValueRow(label: 'Tax', value: formatPkr(v['tax_paisa'])),
          KeyValueRow(label: 'Invoice total', value: formatPkr(v['total_paisa'])),
          KeyValueRow(label: 'Paid so far', value: formatPkr(v['paid_paisa']), color: ViolaColors.success),
          KeyValueRow(
            label: 'Invoice balance',
            hint: 'Unpaid part of this invoice only',
            value: formatPkr(balance),
            strong: true,
            color: balance > 0 ? ViolaColors.warning : ViolaColors.ink,
          ),
          if (supplier != null)
            KeyValueRow(
              label: 'Supplier balance',
              hint: 'Everything owed to ${v['supplier_name']}, all invoices',
              value: formatPkr(supplier['balance_owed_paisa']),
            ),
          if (pays.isNotEmpty) ...[
            const SizedBox(height: ViolaSpace.s16),
            const Divider(),
            const SizedBox(height: ViolaSpace.s12),
            const Text('Payments against this invoice', style: ViolaType.body16Bold),
            const SizedBox(height: ViolaSpace.s8),
            for (final p in pays)
              _LinkRow(
                title: '${p['voucher_number']}',
                subtitle: '${formatDay(p['payment_date'])} · ${paymentMethodLabel(p['payment_method'])}',
                amountLabel: 'Paid',
                amount: formatPkr(p['allocated_paisa']),
                onTap: () => showPaymentVoucher(
                  context,
                  state: widget.state,
                  store: widget.store,
                  paymentId: toInt(p['payment_id']),
                  closeLabel: 'Back to purchase voucher',
                ),
              ),
          ],
        ],
      );
    }

    return SupplierDialogFrame(
      title: v == null ? 'Purchase voucher' : 'Purchase voucher ${v['voucher_number']}',
      closeLabel: widget.closeLabel,
      fullscreen: widget.fullscreen,
      body: body,
      actions: [
        if (v != null && canReceive)
          OutlinedButton.icon(
            onPressed: _busy ? null : _editInvoice,
            icon: const Icon(Icons.edit_outlined, size: 18),
            label: const Text('Edit invoice'),
          ),
        if (v != null && !received && canReceive)
          OutlinedButton.icon(
            onPressed: _busy ? null : _receive,
            icon: _busy
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.inventory_2_outlined, size: 18),
            label: const Text('Receive stock'),
          ),
        if (v != null && balance > 0 && canPay)
          ElevatedButton.icon(
            onPressed: _busy ? null : _pay,
            icon: const Icon(Icons.payments_outlined, size: 18),
            label: const Text('Record payment'),
          ),
        OutlinedButton(onPressed: () => Navigator.of(context).maybePop(), child: Text(widget.closeLabel)),
      ],
    );
  }
}

class PaymentVoucherView extends StatefulWidget {
  final ViolaAppState state;
  final SupplierStore store;
  final int paymentId;
  final bool fullscreen;
  final String closeLabel;

  const PaymentVoucherView({
    super.key,
    required this.state,
    required this.store,
    required this.paymentId,
    required this.fullscreen,
    this.closeLabel = 'Close',
  });

  @override
  State<PaymentVoucherView> createState() => _PaymentVoucherViewState();
}

class _PaymentVoucherViewState extends State<PaymentVoucherView> {
  Map<String, dynamic>? _v;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final res = await widget.state.api.get('/api/supplier-payments/${widget.paymentId}/voucher');
      if (!mounted) return;
      setState(() => _v = res['voucher'] as Map<String, dynamic>);
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final v = _v;
    Widget body;
    if (_loading) {
      body = const _VoucherLoading();
    } else if (v == null) {
      body = _VoucherError(message: _error ?? 'Voucher not found.', onRetry: _load);
    } else {
      final linked = (v['linked_invoices'] as List? ?? []).cast<Map<String, dynamic>>();
      final ref = (v['reference_no'] ?? '').toString();
      body = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('${v['supplier_name']} (${v['supplier_code']})', style: ViolaType.body16Bold),
          const SizedBox(height: ViolaSpace.s4),
          Text('Payment date: ${formatDay(v['payment_date'])}', style: ViolaType.body14),
          Text('Method: ${paymentMethodLabel(v['payment_method'])}', style: ViolaType.body14),
          Text('Paid from: ${v['payment_account_name']} (${v['payment_account_code']})', style: ViolaType.body14),
          if (ref.isNotEmpty) Text('Reference: $ref', style: ViolaType.body14),
          if ((v['created_by_name'] ?? '').toString().isNotEmpty)
            Text(
              'Entered by ${v['created_by_name']}${v['created_at'] != null ? ' on ${formatDateTimePkt(v['created_at'])}' : ''}',
              style: ViolaType.body14.copyWith(color: ViolaColors.muted),
            ),
          const SizedBox(height: ViolaSpace.s16),
          const Divider(),
          const SizedBox(height: ViolaSpace.s8),
          KeyValueRow(label: 'Total paid', value: formatPkr(v['total_paisa']), strong: true, color: ViolaColors.success),
          const SizedBox(height: ViolaSpace.s16),
          const Divider(),
          const SizedBox(height: ViolaSpace.s12),
          const Text('Invoices this payment covers', style: ViolaType.body16Bold),
          const SizedBox(height: ViolaSpace.s8),
          if (linked.isEmpty) const Text('No invoices are linked to this payment.', style: ViolaType.body14),
          for (final inv in linked)
            _LinkRow(
              title: 'Invoice ${inv['invoice_number']} · ${inv['invoice_voucher_number']}',
              subtitle: 'Invoice balance now: ${formatPkr(inv['remaining_balance_paisa'])}',
              amountLabel: 'Paid here',
              amount: formatPkr(inv['allocated_paisa']),
              onTap: () => showPurchaseVoucher(
                context,
                state: widget.state,
                store: widget.store,
                invoiceId: toInt(inv['supplier_invoice_id']),
                closeLabel: 'Back to payment voucher',
              ),
            ),
        ],
      );
    }
    return SupplierDialogFrame(
      title: v == null ? 'Payment voucher' : 'Payment voucher ${v['voucher_number']}',
      closeLabel: widget.closeLabel,
      fullscreen: widget.fullscreen,
      body: body,
      actions: [
        OutlinedButton(onPressed: () => Navigator.of(context).maybePop(), child: Text(widget.closeLabel)),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Record payment
// ---------------------------------------------------------------------------

/// Shows the payment form for one invoice. Resolves to true when a payment was saved.
Future<bool?> showRecordPaymentDialog(
  BuildContext context, {
  required ViolaAppState state,
  required SupplierStore store,
  required Map<String, dynamic> invoice,
}) {
  return showSupplierDialog<bool>(
    context,
    maxWidth: 520,
    dismissible: false,
    builder: (ctx, fullscreen) => _RecordPaymentView(
      state: state,
      store: store,
      invoice: invoice,
      fullscreen: fullscreen,
    ),
  );
}

class _RecordPaymentView extends StatefulWidget {
  final ViolaAppState state;
  final SupplierStore store;
  final Map<String, dynamic> invoice;
  final bool fullscreen;

  const _RecordPaymentView({
    required this.state,
    required this.store,
    required this.invoice,
    required this.fullscreen,
  });

  @override
  State<_RecordPaymentView> createState() => _RecordPaymentViewState();
}

class _RecordPaymentViewState extends State<_RecordPaymentView> {
  late final List<Map<String, dynamic>> _accounts;
  late final int _balance;
  late final TextEditingController _amount;
  final _ref = TextEditingController();
  final String _idempotencyKey = 'spay-${DateTime.now().microsecondsSinceEpoch}';
  int? _accountId;
  String _method = 'bank_transfer';
  String? _error;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _accounts = widget.store.accounts.where((a) => a['sub_type'] == 'cash' || a['sub_type'] == 'bank').toList();
    _balance = toInt(widget.invoice['balance_paisa']);
    // Exact decimal prefill: whole rupees stay whole, otherwise two decimals.
    _amount = TextEditingController(text: pkrInputText(_balance));
    _accountId = _accountFor(_method) ?? (_accounts.isNotEmpty ? toInt(_accounts.first['id']) : 1);
  }

  @override
  void dispose() {
    _amount.dispose();
    _ref.dispose();
    super.dispose();
  }

  int? _accountFor(String method) {
    final want = method == 'cash' ? 'cash' : 'bank';
    for (final a in _accounts) {
      if (a['sub_type'] == want) return toInt(a['id']);
    }
    return null;
  }

  Future<void> _submit() async {
    if (_saving) return;
    int paisa;
    try {
      paisa = Money.parse(_amount.text.trim().isEmpty ? '0' : _amount.text).paisa;
    } catch (_) {
      setState(() => _error = 'Enter the amount as a number, for example 4500 or 4500.50.');
      return;
    }
    if (paisa <= 0 || paisa > _balance) {
      final minLabel = _balance < 100 ? 'PKR 0.01' : 'PKR 1';
      setState(() => _error = 'Enter an amount between $minLabel and ${formatPkr(_balance, showDecimals: _balance % 100 != 0)} (the invoice balance).');
      return;
    }
    if (_accounts.isNotEmpty && _accountId == null) {
      setState(() => _error = 'Choose the account you paid from.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.state.api.post('/api/supplier-payments', {
        'branch_id': widget.state.activeBranchId,
        'supplier_id': widget.invoice['supplier_id'],
        if (_accountId != null) 'payment_account_id': _accountId,
        'payment_method': _method,
        'reference_no': _ref.text.trim(),
        'idempotency_key': _idempotencyKey,
        'allocations': [
          {'supplier_invoice_id': widget.invoice['id'], 'allocated_paisa': paisa},
        ],
      });
      await widget.store.load();
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = friendlyError(e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final inv = widget.invoice;
    return SupplierDialogFrame(
      title: 'Record payment',
      subtitle: 'Invoice ${inv['invoice_number']} · ${inv['supplier_name'] ?? ''}',
      closeLabel: 'Cancel',
      fullscreen: widget.fullscreen,
      message: _error == null ? null : InlineMessage(_error!, isError: true),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          KeyValueRow(
            label: 'Invoice balance',
            hint: 'Unpaid part of this invoice only',
            value: formatPkr(_balance, showDecimals: _balance % 100 != 0),
            strong: true,
            color: ViolaColors.warning,
          ),
          const SizedBox(height: ViolaSpace.s12),
          TextField(
            controller: _amount,
            autofocus: true,
            enabled: !_saving,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            textInputAction: TextInputAction.next,
            decoration: const InputDecoration(
              labelText: 'Amount to pay (PKR)',
              helperText: 'The full balance is filled in. Change it to pay part of the invoice.',
            ),
          ),
          const SizedBox(height: ViolaSpace.s12),
          DropdownButtonFormField<String>(
            initialValue: _method,
            decoration: const InputDecoration(labelText: 'Payment method'),
            items: [
              for (final m in const ['bank_transfer', 'cash', 'cheque', 'jazzcash'])
                DropdownMenuItem(value: m, child: Text(paymentMethodLabel(m))),
            ],
            onChanged: _saving
                ? null
                : (v) => setState(() {
                      _method = v ?? 'bank_transfer';
                      final acc = _accountFor(_method);
                      if (acc != null) _accountId = acc;
                    }),
          ),
          if (_accounts.isNotEmpty) ...[
            const SizedBox(height: ViolaSpace.s12),
            DropdownButtonFormField<int>(
              key: ValueKey('acc-$_accountId'),
              initialValue: _accountId,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Paid from account'),
              items: [
                for (final a in _accounts)
                  DropdownMenuItem(
                    value: toInt(a['id']),
                    child: Text('${a['name']}', overflow: TextOverflow.ellipsis),
                  ),
              ],
              onChanged: _saving ? null : (v) => setState(() => _accountId = v),
            ),
          ],
          const SizedBox(height: ViolaSpace.s12),
          TextField(
            controller: _ref,
            enabled: !_saving,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => _submit(),
            decoration: const InputDecoration(labelText: 'Reference or cheque number (optional)'),
          ),
        ],
      ),
      actions: [
        OutlinedButton(
          onPressed: _saving ? null : () => Navigator.of(context).pop(false),
          child: const Text('Cancel'),
        ),
        ElevatedButton.icon(
          onPressed: _saving ? null : _submit,
          icon: _saving
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2, color: ViolaColors.muted),
                )
              : const Icon(Icons.check_outlined, size: 18),
          label: Text(_saving ? 'Saving payment' : 'Save payment'),
        ),
      ],
    );
  }
}
