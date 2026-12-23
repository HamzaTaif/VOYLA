import 'package:flutter/material.dart';
import 'package:viola_shared/viola_shared.dart';
import '../../core/format/labels.dart';
import '../../core/state/app_state.dart';
import '../../core/theme/viola_theme.dart';
import '../../core/widgets/common_widgets.dart';
import 'supplier_common.dart';
import 'supplier_forms.dart';
import 'supplier_vouchers.dart';

/// Section "Supplier invoices": every bill from every supplier, filtered by payment state and supplier.
class InvoicesView extends StatefulWidget {
  final ViolaAppState state;
  final SupplierStore store;
  final ValueChanged<String> onSection;

  const InvoicesView(
      {super.key,
      required this.state,
      required this.store,
      required this.onSection});

  @override
  State<InvoicesView> createState() => _InvoicesViewState();
}

class _InvoicesViewState extends State<InvoicesView> {
  static const double _tableBreakpoint = 1000;

  final _scroll = ScrollController();
  final _search = TextEditingController();
  String _filter = 'all'; // all | unpaid | partial | overdue | paid
  int? _supplierId;
  int _lastLinkId = 0;
  bool _retriedLink = false;
  int? _busyReceiveId;
  String? _rowMessage;
  bool _rowMessageIsError = false;

  SupplierStore get store => widget.store;
  ViolaAppState get state => widget.state;

  @override
  void initState() {
    super.initState();
    store.addListener(_onStore);
    store.link.addListener(_applyLink);
    WidgetsBinding.instance.addPostFrameCallback((_) => _applyLink());
  }

  @override
  void dispose() {
    store.removeListener(_onStore);
    store.link.removeListener(_applyLink);
    _scroll.dispose();
    _search.dispose();
    super.dispose();
  }

  void _onStore() {
    if (!mounted) return;
    setState(() {});
    _applyLink();
  }

  Future<void> _applyLink() async {
    final link = store.link.value;
    if (!mounted ||
        link == null ||
        link.target != 'invoices' ||
        link.id == _lastLinkId) {
      return;
    }
    if (!store.loaded || store.refreshing) return;

    final inv = link.invoiceId != null
        ? store.invoiceById(link.invoiceId)
        : store.invoiceByVoucher(link.voucherNumber);
    final wantsInvoice =
        link.invoiceId != null || (link.voucherNumber ?? '').isNotEmpty;
    if (wantsInvoice && inv == null && !_retriedLink) {
      // The invoice may have been created after the list was loaded: refresh once and try again.
      _retriedLink = true;
      await store.load();
      return;
    }
    _retriedLink = false;
    _lastLinkId = link.id;

    setState(() {
      _supplierId =
          link.supplierId ?? (inv != null ? toInt(inv['supplier_id']) : null);
      if (_supplierId != null && store.supplierById(_supplierId) == null) {
        _supplierId = null;
      }
      _filter = link.filter == 'overdue' ? 'overdue' : 'all';
      _search.clear();
    });
    if (wantsInvoice) {
      if (inv == null) {
        showToast(context,
            'That invoice could not be found. It may have been removed.',
            isError: true);
      } else {
        await _openVoucher(toInt(inv['id']));
      }
    }
  }

  Future<void> _openVoucher(int id) async {
    await showPurchaseVoucher(context,
        state: state,
        store: store,
        invoiceId: id,
        closeLabel: 'Back to invoices');
  }

  Future<void> _pay(Map<String, dynamic> inv) async {
    final ok = await showRecordPaymentDialog(context,
        state: state, store: store, invoice: inv);
    if (ok == true && mounted) {
      setState(() {
        _rowMessage = 'Payment saved against invoice ${inv['invoice_number']}.';
        _rowMessageIsError = false;
      });
    }
  }

  Future<void> _receive(Map<String, dynamic> inv) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Receive stock for invoice ${inv['invoice_number']}?'),
        content: const Text('This adds all items from this invoice into your inventory.'),
        actions: [
          OutlinedButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          ElevatedButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Receive stock')),
        ],
      ),
    );
    if (confirm != true || !mounted) return;
    final id = toInt(inv['id']);
    setState(() {
      _busyReceiveId = id;
      _rowMessage = null;
    });
    final err = await receiveInvoiceStock(state, store, id);
    if (!mounted) return;
    setState(() {
      _busyReceiveId = null;
      _rowMessage = err == null
          ? 'Stock for invoice ${inv['invoice_number']} was received into inventory.'
          : friendlyError(err);
      _rowMessageIsError = err != null;
    });
  }

  Future<void> _recordInvoice() async {
    final ok = await showRecordInvoiceDialog(context,
        state: state, store: store, supplierId: _supplierId);
    if (ok == true && mounted) {
      setState(() {
        _rowMessage = 'Invoice saved.';
        _rowMessageIsError = false;
        _filter = 'all';
      });
    }
  }

  bool _matches(Map<String, dynamic> i, String f) {
    final bal = toInt(i['balance_paisa']);
    switch (f) {
      case 'unpaid':
        return bal > 0 && toInt(i['paid_paisa']) == 0;
      case 'partial':
        return i['status'] == 'partially_paid';
      case 'overdue':
        return overdueDays(i) != null;
      case 'paid':
        return i['status'] == 'paid' || bal <= 0;
      default:
        return true;
    }
  }

  List<Map<String, dynamic>> get _visible {
    final q = _search.text.trim().toLowerCase();
    return store.invoices.where((i) {
      if (_supplierId != null && toInt(i['supplier_id']) != _supplierId) {
        return false;
      }
      if (!_matches(i, _filter)) return false;
      if (q.isNotEmpty) {
        final hay =
            '${i['invoice_number']} ${i['voucher_number']} ${i['supplier_name']}'
                .toLowerCase();
        if (!hay.contains(q)) return false;
      }
      return true;
    }).toList();
  }

  @override
  Widget build(BuildContext context) {
    final gutter = pageGutter(context);
    final canPost = state.hasPerm(Permissions.purchasesPost);
    final header = PageHeader(
      title: 'Supplier invoices',
      subtitle: 'Bills from suppliers, what is paid and what is still owed.',
      primaryAction: canPost
          ? ElevatedButton.icon(
              onPressed: _recordInvoice,
              icon: const Icon(Icons.add_outlined, size: 18),
              label: const Text('Record invoice'),
            )
          : null,
    );

    if (store.loading && !store.loaded) {
      return Padding(
        padding: EdgeInsets.all(gutter),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            header,
            const Expanded(child: Center(child: CircularProgressIndicator()))
          ],
        ),
      );
    }
    if (store.error != null && !store.loaded) {
      return Padding(
        padding: EdgeInsets.all(gutter),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            header,
            Expanded(
                child:
                    ErrorRetryPanel(message: store.error!, onRetry: store.load))
          ],
        ),
      );
    }
    if (store.invoices.isEmpty) {
      return Padding(
        padding: EdgeInsets.all(gutter),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            header,
            Expanded(
              child: EmptyStatePanel(
                icon: Icons.receipt_long_outlined,
                title: 'No supplier invoices yet',
                message:
                    'Record a bill by hand or import a spreadsheet of bills to track what you owe.',
                actionLabel: canPost ? 'Import from Excel' : null,
                onAction: canPost ? () => widget.onSection('imports') : null,
              ),
            ),
          ],
        ),
      );
    }

    final list = _visible;
    final owed = list.fold<int>(0, (s, i) => s + toInt(i['balance_paisa']));

    return LayoutBuilder(builder: (context, c) {
      final table = c.maxWidth >= _tableBreakpoint;
      return ListView(
        controller: _scroll,
        padding: EdgeInsets.all(gutter),
        children: [
          header,
          const SizedBox(height: ViolaSpace.s16),
          RefreshErrorBanner(store: store),
          if (_rowMessage != null) ...[
            InlineMessage(_rowMessage!, isError: _rowMessageIsError),
            const SizedBox(height: ViolaSpace.s12),
          ],
          _filters(),
          const SizedBox(height: ViolaSpace.s12),
          Text(
            '${list.length} ${list.length == 1 ? 'invoice' : 'invoices'} shown. Invoice balance still unpaid: ${formatPkr(owed)}.',
            style: ViolaType.body14Semi,
          ),
          const SizedBox(height: ViolaSpace.s12),
          if (list.isEmpty)
            SizedBox(
              height: 240,
              child: EmptyStatePanel(
                icon: Icons.filter_alt_off_outlined,
                title: 'No invoices match',
                message: 'Try another status or supplier, or clear the search.',
                actionLabel: 'Show all invoices',
                onAction: () => setState(() {
                  _filter = 'all';
                  _supplierId = null;
                  _search.clear();
                }),
              ),
            )
          else if (table)
            _table(list)
          else
            for (final i in list) _card(i),
        ],
      );
    });
  }

  Widget _filters() {
    final base = store.invoices
        .where((i) =>
            _supplierId == null || toInt(i['supplier_id']) == _supplierId)
        .toList();
    int count(String f) => base.where((i) => _matches(i, f)).length;
    const chips = [
      ('all', 'All'),
      ('unpaid', 'Unpaid'),
      ('partial', 'Partially paid'),
      ('overdue', 'Overdue'),
      ('paid', 'Paid'),
    ];
    return ViolaPanel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: ViolaSpace.s8,
            runSpacing: ViolaSpace.s8,
            children: [
              for (final c in chips)
                ChoiceChip(
                  label: Text('${c.$2} (${count(c.$1)})'),
                  selected: _filter == c.$1,
                  onSelected: (_) => setState(() => _filter = c.$1),
                ),
            ],
          ),
          const SizedBox(height: ViolaSpace.s12),
          Wrap(
            spacing: ViolaSpace.s12,
            runSpacing: ViolaSpace.s12,
            children: [
              SizedBox(
                width: 320,
                child: DropdownButtonFormField<int?>(
                  key: ValueKey('sup-$_supplierId'),
                  initialValue: _supplierId,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'Supplier'),
                  items: [
                    const DropdownMenuItem<int?>(
                        value: null, child: Text('All suppliers')),
                    for (final s in store.suppliers)
                      DropdownMenuItem<int?>(
                        value: toInt(s['id']),
                        child: Text('${s['name']}',
                            overflow: TextOverflow.ellipsis),
                      ),
                  ],
                  onChanged: (v) => setState(() => _supplierId = v),
                ),
              ),
              SizedBox(
                width: 320,
                child: TextField(
                  controller: _search,
                  onChanged: (_) => setState(() {}),
                  decoration: InputDecoration(
                    labelText: 'Search',
                    hintText: 'Invoice or voucher number',
                    prefixIcon: const Icon(Icons.search_outlined),
                    suffixIcon: _search.text.isEmpty
                        ? null
                        : IconButton(
                            tooltip: 'Clear search',
                            icon: const Icon(Icons.close_outlined, size: 18),
                            onPressed: () => setState(_search.clear),
                          ),
                  ),
                ),
              ),
              if (_filter != 'all' || _supplierId != null || _search.text.trim().isNotEmpty)
                TextButton.icon(
                  onPressed: () => setState(() {
                    _filter = 'all';
                    _supplierId = null;
                    _search.clear();
                  }),
                  icon: const Icon(Icons.filter_alt_off_outlined, size: 18),
                  label: const Text('Clear filters'),
                ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _stockText(Map<String, dynamic> i) {
    final received = i['stock_received'] == true;
    return Text(
      received ? 'Stock received' : 'Stock not received',
      style: ViolaType.caption12Semi
          .copyWith(color: received ? ViolaColors.muted : ViolaColors.warning),
    );
  }

  Widget _pills(Map<String, dynamic> i) {
    final days = overdueDays(i);
    return Wrap(
      spacing: ViolaSpace.s8,
      runSpacing: ViolaSpace.s4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        invoiceStatusPill(i['status']),
        if (days != null) overduePill(days),
      ],
    );
  }

  bool _canPay(Map<String, dynamic> i) =>
      toInt(i['balance_paisa']) > 0 && state.hasPerm(Permissions.supplierPay);
  bool _canReceive(Map<String, dynamic> i) =>
      i['stock_received'] != true && state.hasPerm(Permissions.purchasesPost);

  Widget _card(Map<String, dynamic> i) {
    final id = toInt(i['id']);
    final bal = toInt(i['balance_paisa']);
    return Padding(
      padding: const EdgeInsets.only(bottom: ViolaSpace.s12),
      child: Material(
        color: ViolaColors.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(ViolaRadius.md),
          side: const BorderSide(color: ViolaColors.border),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(ViolaRadius.md),
          onTap: () => _openVoucher(id),
          child: Padding(
            padding: const EdgeInsets.all(ViolaSpace.s16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('Invoice ${i['invoice_number']}',
                              style: ViolaType.body16Bold),
                          Text('${i['supplier_name']}',
                              style: ViolaType.body14),
                          Text(
                            [
                              if ((i['voucher_number'] ?? '').toString().isNotEmpty) '${i['voucher_number']}',
                              if ((i['due_date'] ?? '').toString().isNotEmpty) 'Due ${formatDay(i['due_date'])}',
                            ].join(' · '),
                            style: ViolaType.caption12,
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: ViolaSpace.s8),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        const Text('Invoice total', style: ViolaType.caption12),
                        Text(formatPkr(i['total_paisa']),
                            style: ViolaType.amount16()),
                      ],
                    ),
                  ],
                ),
                const SizedBox(height: ViolaSpace.s8),
                _pills(i),
                const SizedBox(height: ViolaSpace.s4),
                _stockText(i),
                const SizedBox(height: ViolaSpace.s12),
                Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text('Paid', style: ViolaType.caption12),
                          Text(formatPkr(i['paid_paisa']),
                              style: ViolaType.amount14(
                                  color: ViolaColors.success)),
                        ],
                      ),
                    ),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          const Text('Invoice balance',
                              style: ViolaType.caption12),
                          Text(formatPkr(bal),
                              style: ViolaType.amount14(
                                  color: bal > 0
                                      ? ViolaColors.warning
                                      : ViolaColors.ink)),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: ViolaSpace.s12),
                Wrap(
                  spacing: ViolaSpace.s8,
                  runSpacing: ViolaSpace.s8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (_canPay(i))
                      ElevatedButton.icon(
                        onPressed: () => _pay(i),
                        icon: const Icon(Icons.payments_outlined, size: 18),
                        label: const Text('Record payment'),
                      ),
                    if (_canReceive(i))
                      OutlinedButton.icon(
                        onPressed:
                            _busyReceiveId == id ? null : () => _receive(i),
                        icon: _busyReceiveId == id
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child:
                                    CircularProgressIndicator(strokeWidth: 2))
                            : const Icon(Icons.inventory_2_outlined, size: 18),
                        label: const Text('Receive stock'),
                      ),
                    TextButton.icon(
                      onPressed: () => _openVoucher(id),
                      icon: const Icon(Icons.chevron_right_outlined, size: 18),
                      label: const Text('View voucher'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _table(List<Map<String, dynamic>> list) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(ViolaRadius.md),
      child: Container(
        decoration: BoxDecoration(
          color: ViolaColors.surface,
          borderRadius: BorderRadius.circular(ViolaRadius.md),
          border: Border.all(color: ViolaColors.border),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const ViolaTableHeader(
              children: [
                Expanded(
                    flex: 4,
                    child: Text('Invoice and supplier',
                        style: ViolaType.caption12Semi)),
                Expanded(
                    flex: 2,
                    child: Text('Due date', style: ViolaType.caption12Semi)),
                Expanded(
                    flex: 2,
                    child: Text('Invoice total',
                        textAlign: TextAlign.right,
                        style: ViolaType.caption12Semi)),
                Expanded(
                    flex: 2,
                    child: Text('Paid',
                        textAlign: TextAlign.right,
                        style: ViolaType.caption12Semi)),
                Expanded(
                    flex: 2,
                    child: Text('Invoice balance',
                        textAlign: TextAlign.right,
                        style: ViolaType.caption12Semi)),
                SizedBox(width: ViolaSpace.s16),
                Expanded(
                    flex: 3,
                    child: Text('Status', style: ViolaType.caption12Semi)),
                SizedBox(
                    width: 248,
                    child: Text('Actions',
                        textAlign: TextAlign.right,
                        style: ViolaType.caption12Semi)),
              ],
            ),
            for (final i in list)
              () {
                final id = toInt(i['id']);
                final bal = toInt(i['balance_paisa']);
                return InkWell(
                  onTap: () => _openVoucher(id),
                  child: Container(
                    constraints: const BoxConstraints(minHeight: 72),
                    padding: const EdgeInsets.symmetric(
                        horizontal: ViolaSpace.s16, vertical: ViolaSpace.s12),
                    decoration: const BoxDecoration(
                        border: Border(
                            bottom: BorderSide(color: ViolaColors.border))),
                    child: Row(
                      children: [
                        Expanded(
                          flex: 4,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('Invoice ${i['invoice_number']}',
                                  style: ViolaType.body14Bold),
                              Text('${i['supplier_name']}',
                                  style: ViolaType.body14,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis),
                              Text('${i['voucher_number']}',
                                  style: ViolaType.caption12),
                            ],
                          ),
                        ),
                        Expanded(
                            flex: 2,
                            child: Text(formatDay(i['due_date']),
                                style: ViolaType.body14)),
                        Expanded(
                            flex: 2,
                            child: Text(formatPkr(i['total_paisa']),
                                textAlign: TextAlign.right,
                                style: ViolaType.amount14(bold: false))),
                        Expanded(
                          flex: 2,
                          child: Text(formatPkr(i['paid_paisa']),
                              textAlign: TextAlign.right,
                              style: ViolaType.amount14(
                                  color: ViolaColors.success, bold: false)),
                        ),
                        Expanded(
                          flex: 2,
                          child: Text(
                            formatPkr(bal),
                            textAlign: TextAlign.right,
                            style: ViolaType.amount14(
                                color: bal > 0
                                    ? ViolaColors.warning
                                    : ViolaColors.ink),
                          ),
                        ),
                        const SizedBox(width: ViolaSpace.s16),
                        Expanded(
                          flex: 3,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              _pills(i),
                              const SizedBox(height: ViolaSpace.s4),
                              _stockText(i)
                            ],
                          ),
                        ),
                        SizedBox(
                          width: 248,
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.end,
                            children: [
                              Expanded(
                                child: Wrap(
                                  alignment: WrapAlignment.end,
                                  spacing: ViolaSpace.s8,
                                  runSpacing: ViolaSpace.s8,
                                  children: [
                                    if (_canPay(i))
                                      OutlinedButton(
                                        style: OutlinedButton.styleFrom(
                                          padding: const EdgeInsets.symmetric(horizontal: ViolaSpace.s12),
                                        ),
                                        onPressed: () => _pay(i),
                                        child: const Text('Pay'),
                                      ),
                                    if (_canReceive(i))
                                      OutlinedButton(
                                        style: OutlinedButton.styleFrom(
                                          padding: const EdgeInsets.symmetric(horizontal: ViolaSpace.s12),
                                        ),
                                        onPressed: _busyReceiveId == id ? null : () => _receive(i),
                                        child: const Text('Receive'),
                                      ),
                                    if (!_canPay(i) && !_canReceive(i))
                                      Text(
                                        'View voucher',
                                        style: ViolaType.caption12Semi.copyWith(color: ViolaColors.primary),
                                      ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: ViolaSpace.s4),
                              const Icon(Icons.chevron_right_outlined, color: ViolaColors.subtle),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              }(),
          ],
        ),
      ),
    );
  }
}
