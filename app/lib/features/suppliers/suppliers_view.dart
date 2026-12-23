import 'package:flutter/material.dart';
import 'package:viola_shared/viola_shared.dart';
import '../../core/format/labels.dart';
import '../../core/state/app_state.dart';
import '../../core/theme/viola_theme.dart';
import '../../core/widgets/common_widgets.dart';
import 'supplier_common.dart';
import 'supplier_forms.dart';
import 'supplier_vouchers.dart';

/// Section "Suppliers": supplier list with search on the left, the selected supplier's ledger on the right.
/// On narrow screens the list and the ledger are two steps (list, then ledger with a back button).
class SuppliersView extends StatefulWidget {
  final ViolaAppState state;
  final SupplierStore store;
  final ValueChanged<String> onSection;

  const SuppliersView({super.key, required this.state, required this.store, required this.onSection});

  @override
  State<SuppliersView> createState() => _SuppliersViewState();
}

class _SuppliersViewState extends State<SuppliersView> {
  static const double _wideBreakpoint = 960;

  final _search = TextEditingController();
  final _listScroll = ScrollController();
  final _detailScroll = ScrollController();

  int? _selectedId;
  Map<String, dynamic>? _ledger;
  int? _ledgerFor;
  bool _ledgerLoading = false;
  String? _ledgerError;

  // Ledger filters live here so they survive opening and closing vouchers.
  String _typeFilter = 'all'; // all | purchase | payment
  String? _from;
  String? _to;

  int _lastLinkId = 0;
  bool _wideSelectScheduled = false;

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
    _search.dispose();
    _listScroll.dispose();
    _detailScroll.dispose();
    super.dispose();
  }

  void _onStore() {
    if (!mounted) return;
    setState(() {});
    _applyLink();
  }

  Future<void> _applyLink() async {
    final link = store.link.value;
    if (!mounted || link == null || link.target != 'suppliers' || link.id == _lastLinkId) return;
    if (!store.loaded) return;
    _lastLinkId = link.id;

    final inv = link.invoiceId != null ? store.invoiceById(link.invoiceId) : store.invoiceByVoucher(link.voucherNumber);
    var supplierId = link.supplierId;
    if (supplierId == null && inv != null) supplierId = toInt(inv['supplier_id']);
    if (supplierId != null && store.supplierById(supplierId) != null) {
      await _selectSupplier(supplierId);
    }
    if (!mounted) return;
    final voucher = (link.voucherNumber ?? '').toUpperCase();
    if (voucher.startsWith('SPV') && _ledger != null) {
      final entries = (_ledger!['ledger'] as List? ?? []).cast<Map<String, dynamic>>();
      for (final e in entries) {
        if ((e['voucher_number'] ?? '').toString().toUpperCase() == voucher && e['entry_type'] == 'payment') {
          await _openEntry(e);
          return;
        }
      }
      showToast(context, 'Payment voucher ${link.voucherNumber} was not found in this supplier\'s ledger.', isError: true);
    } else if (inv != null) {
      await _openEntry({'entry_type': 'purchase', 'voucher_id': inv['id']});
    }
  }

  Future<void> _selectSupplier(int id) async {
    setState(() => _selectedId = id);
    await _loadLedger(id);
  }

  Future<void> _loadLedger(int id, {bool silent = false}) async {
    if (!silent) {
      setState(() {
        _ledgerLoading = true;
        _ledgerError = null;
        if (_ledgerFor != id) _ledger = null;
      });
    }
    try {
      final res = await state.api.get('/api/suppliers/$id/ledger');
      if (!mounted || _selectedId != id) return;
      setState(() {
        _ledger = res;
        _ledgerFor = id;
        _ledgerError = null;
      });
    } catch (e) {
      if (mounted && _selectedId == id && !silent) setState(() => _ledgerError = e.toString());
    } finally {
      if (mounted && !silent) setState(() => _ledgerLoading = false);
    }
  }

  Future<void> _openEntry(Map<String, dynamic> e) async {
    final type = e['entry_type'];
    final vid = e['voucher_id'];
    if (vid == null) return;
    if (type == 'purchase') {
      await showPurchaseVoucher(context, state: state, store: store, invoiceId: toInt(vid), closeLabel: 'Back to ledger');
    } else if (type == 'payment') {
      await showPaymentVoucher(context, state: state, store: store, paymentId: toInt(vid), closeLabel: 'Back to ledger');
    } else {
      return;
    }
    // Something may have been paid or received inside the voucher: refresh quietly, filters stay as they are.
    final id = _selectedId;
    if (mounted && id != null) await _loadLedger(id, silent: true);
  }

  Future<void> _addSupplier() async {
    final id = await showAddSupplierDialog(context, state: state, store: store);
    if (!mounted) return;
    if (id != null) {
      showToast(context, 'Supplier saved.');
      await _selectSupplier(id);
    }
  }

  Future<void> _recordInvoiceFor(int supplierId) async {
    final ok = await showRecordInvoiceDialog(context, state: state, store: store, supplierId: supplierId);
    if (!mounted) return;
    if (ok == true) {
      showToast(context, 'Invoice saved.');
      await _loadLedger(supplierId, silent: true);
    }
  }

  bool get _hasFilters => _typeFilter != 'all' || _from != null || _to != null;

  void _clearFilters() => setState(() {
        _typeFilter = 'all';
        _from = null;
        _to = null;
      });

  List<Map<String, dynamic>> get _filteredSuppliers {
    final q = _search.text.trim().toLowerCase();
    if (q.isEmpty) return store.suppliers;
    return store.suppliers.where((s) {
      final hay = '${s['name']} ${s['code']} ${s['contact_person']} ${s['phone']}'.toLowerCase();
      return hay.contains(q);
    }).toList();
  }

  // -------------------------------------------------------------------------
  // Build
  // -------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final gutter = pageGutter(context);
    final canManage = state.hasPerm(Permissions.suppliersManage);
    final header = PageHeader(
      title: 'Suppliers',
      subtitle: 'Who we buy from and how much we owe each supplier.',
      primaryAction: canManage
          ? ElevatedButton.icon(
              onPressed: _addSupplier,
              icon: const Icon(Icons.add_outlined, size: 18),
              label: const Text('Add supplier'),
            )
          : null,
    );

    if (store.loading && !store.loaded) {
      return Padding(
        padding: EdgeInsets.all(gutter),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [header, const Expanded(child: Center(child: CircularProgressIndicator()))],
        ),
      );
    }
    if (store.error != null && !store.loaded) {
      return Padding(
        padding: EdgeInsets.all(gutter),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [header, Expanded(child: ErrorRetryPanel(message: store.error!, onRetry: store.load))],
        ),
      );
    }
    if (store.suppliers.isEmpty) {
      return Padding(
        padding: EdgeInsets.all(gutter),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            header,
            Expanded(
              child: EmptyStatePanel(
                icon: Icons.storefront_outlined,
                title: 'No suppliers yet',
                message: canManage
                    ? 'Add the people you buy from, then record their invoices and payments here.'
                    : 'Suppliers added by the Owner will appear here.',
                actionLabel: canManage ? 'Add supplier' : null,
                onAction: canManage ? _addSupplier : null,
              ),
            ),
          ],
        ),
      );
    }

    return LayoutBuilder(builder: (context, c) {
      final wide = c.maxWidth >= _wideBreakpoint;
      if (wide && _selectedId == null && !_wideSelectScheduled) {
        _wideSelectScheduled = true;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _wideSelectScheduled = false;
          if (mounted && _selectedId == null && store.suppliers.isNotEmpty) {
            _selectSupplier(toInt(store.suppliers.first['id']));
          }
        });
      }
      if (wide) {
        return Padding(
          padding: EdgeInsets.all(gutter),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              header,
              const SizedBox(height: ViolaSpace.s16),
              RefreshErrorBanner(store: store),
              Expanded(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                      width: 340,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _summary(340),
                          const SizedBox(height: ViolaSpace.s16),
                          _searchField(),
                          const SizedBox(height: ViolaSpace.s12),
                          Expanded(
                            child: ListView(
                              controller: _listScroll,
                              children: [_supplierList()],
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: ViolaSpace.s24),
                    Expanded(
                      child: LayoutBuilder(
                        builder: (context, dc) => ListView(
                          controller: _detailScroll,
                          children: _selectedId == null ? const [] : _detail(dc.maxWidth),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      }
      final inDetail = _selectedId != null;
      final width = c.maxWidth - gutter * 2;
      return ListView(
        key: PageStorageKey<String>(inDetail ? 'suppliers-detail' : 'suppliers-list'),
        controller: inDetail ? _detailScroll : _listScroll,
        padding: EdgeInsets.all(gutter),
        children: [
          header,
          const SizedBox(height: ViolaSpace.s16),
          RefreshErrorBanner(store: store),
          if (!inDetail) ...[
            _summary(width),
            const SizedBox(height: ViolaSpace.s16),
            _searchField(),
            const SizedBox(height: ViolaSpace.s12),
            _supplierList(),
          ] else ...[
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () => setState(() => _selectedId = null),
                icon: const Icon(Icons.arrow_back_outlined, size: 18),
                label: const Text('All suppliers'),
              ),
            ),
            const SizedBox(height: ViolaSpace.s8),
            ..._detail(width),
          ],
        ],
      );
    });
  }

  Widget _summary(double width) {
    final total = store.suppliers.fold<int>(0, (s, e) => s + toInt(e['balance_owed_paisa']));
    var overdueCount = 0;
    var overdueAmount = 0;
    for (final i in store.invoices) {
      if (overdueDays(i) != null) {
        overdueCount++;
        overdueAmount += toInt(i['balance_paisa']);
      }
    }
    final cols = width >= 560 ? 2 : 1;
    final w = (width - ViolaSpace.s12 * (cols - 1)) / cols;
    return Wrap(
      spacing: ViolaSpace.s12,
      runSpacing: ViolaSpace.s12,
      children: [
        SizedBox(
          width: w,
          child: KpiCard(
            title: 'Total owed to suppliers',
            value: formatPkr(total),
            subtitle: 'Sum of every supplier balance (${store.suppliers.length} suppliers)',
            icon: Icons.account_balance_wallet_outlined,
            accent: total > 0 ? ViolaColors.warning : ViolaColors.primary,
          ),
        ),
        SizedBox(
          width: w,
          child: KpiCard(
            title: 'Overdue invoices',
            value: '$overdueCount',
            subtitle: overdueCount == 0 ? 'Nothing is past its due date' : 'Invoice balance ${formatPkr(overdueAmount)}. Tap to review.',
            icon: Icons.event_busy_outlined,
            accent: overdueCount > 0 ? ViolaColors.danger : ViolaColors.primary,
            onTap: overdueCount == 0
                ? null
                : () {
                    store.openLink(target: 'invoices', filter: 'overdue');
                    widget.onSection('invoices');
                  },
          ),
        ),
      ],
    );
  }

  Widget _searchField() {
    return TextField(
      controller: _search,
      onChanged: (_) => setState(() {}),
      decoration: InputDecoration(
        labelText: 'Search suppliers',
        hintText: 'Name, code, contact or phone',
        prefixIcon: const Icon(Icons.search_outlined),
        suffixIcon: _search.text.isEmpty
            ? null
            : IconButton(
                tooltip: 'Clear search',
                icon: const Icon(Icons.close_outlined, size: 18),
                onPressed: () => setState(_search.clear),
              ),
      ),
    );
  }

  Widget _supplierList() {
    final list = _filteredSuppliers;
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
                Expanded(child: Text('Supplier', style: ViolaType.caption12Semi)),
                Text('Supplier balance', textAlign: TextAlign.right, style: ViolaType.caption12Semi),
              ],
            ),
            if (list.isEmpty)
              const Padding(
                padding: EdgeInsets.all(ViolaSpace.s16),
                child: Text('No supplier matches your search.', style: ViolaType.body14),
              ),
            for (final s in list) _supplierRow(s),
          ],
        ),
      ),
    );
  }

  Widget _supplierRow(Map<String, dynamic> s) {
    final id = toInt(s['id']);
    final selected = id == _selectedId;
    final owed = toInt(s['balance_owed_paisa']);
    final sub = [
      s['code'],
      if ((s['contact_person'] ?? '').toString().isNotEmpty) s['contact_person'],
      if ((s['phone'] ?? '').toString().isNotEmpty) s['phone'],
    ].join(' · ');
    return Material(
      color: selected ? ViolaColors.primaryTint : ViolaColors.surface,
      child: InkWell(
        onTap: () => _selectSupplier(id),
        child: Container(
          constraints: const BoxConstraints(minHeight: 64),
          padding: const EdgeInsets.symmetric(horizontal: ViolaSpace.s16, vertical: ViolaSpace.s12),
          decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: ViolaColors.border))),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('${s['name']}', style: ViolaType.body14Bold),
                    Text(sub, style: ViolaType.caption12, maxLines: 2, overflow: TextOverflow.ellipsis),
                  ],
                ),
              ),
              const SizedBox(width: ViolaSpace.s8),
              Text(
                formatPkr(owed),
                textAlign: TextAlign.right,
                style: ViolaType.amount14(color: owed > 0 ? ViolaColors.warning : ViolaColors.ink),
              ),
              const Icon(Icons.chevron_right_outlined, color: ViolaColors.subtle),
            ],
          ),
        ),
      ),
    );
  }

  // -------------------------------------------------------------------------
  // Supplier detail (ledger)
  // -------------------------------------------------------------------------

  Future<void> _editSupplier(Map<String, dynamic> supplier) async {
    final nameCtrl = TextEditingController(text: supplier['name']?.toString() ?? '');
    final contactCtrl = TextEditingController(text: supplier['contact_person']?.toString() ?? '');
    final phoneCtrl = TextEditingController(text: supplier['phone']?.toString() ?? '');
    final emailCtrl = TextEditingController(text: supplier['email']?.toString() ?? '');
    final addrCtrl = TextEditingController(text: supplier['address']?.toString() ?? '');
    final ntnCtrl = TextEditingController(text: supplier['ntn']?.toString() ?? '');
    final termsCtrl = TextEditingController(text: toInt(supplier['payment_terms_days'], 15).toString());

    final ok = await showSupplierDialog<bool>(
      context,
      maxWidth: 480,
      builder: (ctx, fullscreen) {
        var saving = false;
        String? error;
        return StatefulBuilder(
          builder: (ctx, setDlg) {
            Future<void> save() async {
              final name = nameCtrl.text.trim();
              if (name.isEmpty) {
                setDlg(() => error = 'Enter the supplier name.');
                return;
              }
              final terms = int.tryParse(termsCtrl.text.trim());
              if (terms == null || terms < 0 || terms > 365) {
                setDlg(() => error = 'Payment terms must be between 0 and 365 days.');
                return;
              }
              setDlg(() {
                saving = true;
                error = null;
              });
              try {
                await state.api.put('/api/suppliers/${supplier['id']}', {
                  'name': name,
                  'contact_person': contactCtrl.text.trim(),
                  'phone': phoneCtrl.text.trim(),
                  'email': emailCtrl.text.trim(),
                  'address': addrCtrl.text.trim(),
                  'ntn': ntnCtrl.text.trim(),
                  'payment_terms_days': terms,
                });
                await store.load();
                await _loadLedger(toInt(supplier['id']));
                if (ctx.mounted) Navigator.pop(ctx, true);
              } catch (e) {
                if (ctx.mounted) {
                  setDlg(() {
                    saving = false;
                    error = friendlyError(e);
                  });
                }
              }
            }

            return SupplierDialogFrame(
              title: 'Edit ${supplier['name']}',
              closeLabel: 'Cancel',
              fullscreen: fullscreen,
              message: error == null ? null : InlineMessage(error!, isError: true),
              body: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextField(
                    controller: nameCtrl,
                    enabled: !saving,
                    autofocus: true,
                    textInputAction: TextInputAction.next,
                    decoration: const InputDecoration(labelText: 'Supplier name'),
                  ),
                  const SizedBox(height: ViolaSpace.s12),
                  TextField(
                    controller: contactCtrl,
                    enabled: !saving,
                    textInputAction: TextInputAction.next,
                    decoration: const InputDecoration(labelText: 'Contact person (optional)'),
                  ),
                  const SizedBox(height: ViolaSpace.s12),
                  TextField(
                    controller: phoneCtrl,
                    enabled: !saving,
                    keyboardType: TextInputType.phone,
                    textInputAction: TextInputAction.next,
                    decoration: const InputDecoration(labelText: 'Phone (optional)'),
                  ),
                  const SizedBox(height: ViolaSpace.s12),
                  TextField(
                    controller: emailCtrl,
                    enabled: !saving,
                    keyboardType: TextInputType.emailAddress,
                    textInputAction: TextInputAction.next,
                    decoration: const InputDecoration(labelText: 'Email (optional)'),
                  ),
                  const SizedBox(height: ViolaSpace.s12),
                  TextField(
                    controller: addrCtrl,
                    enabled: !saving,
                    textInputAction: TextInputAction.next,
                    decoration: const InputDecoration(labelText: 'Address (optional)'),
                  ),
                  const SizedBox(height: ViolaSpace.s12),
                  TextField(
                    controller: ntnCtrl,
                    enabled: !saving,
                    textInputAction: TextInputAction.next,
                    decoration: const InputDecoration(labelText: 'NTN (optional)'),
                  ),
                  const SizedBox(height: ViolaSpace.s12),
                  TextField(
                    controller: termsCtrl,
                    enabled: !saving,
                    keyboardType: TextInputType.number,
                    textInputAction: TextInputAction.done,
                    onSubmitted: (_) => save(),
                    decoration: const InputDecoration(labelText: 'Payment terms (days)'),
                  ),
                ],
              ),
              actions: [
                OutlinedButton(onPressed: saving ? null : () => Navigator.pop(ctx, false), child: const Text('Cancel')),
                ElevatedButton(onPressed: saving ? null : save, child: Text(saving ? 'Saving…' : 'Save changes')),
              ],
            );
          },
        );
      },
    );
    nameCtrl.dispose();
    contactCtrl.dispose();
    phoneCtrl.dispose();
    emailCtrl.dispose();
    addrCtrl.dispose();
    ntnCtrl.dispose();
    termsCtrl.dispose();
    if (ok == true && mounted) showToast(context, 'Supplier updated.');
  }

  Future<void> _deleteSupplier(Map<String, dynamic> supplier) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Delete ${supplier['name']}?'),
        content: const Text('Suppliers without invoices or payments can be deleted.'),
        actions: [
          OutlinedButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: ViolaColors.danger, foregroundColor: Colors.white),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await state.api.delete('/api/suppliers/${supplier['id']}');
      if (mounted) {
        setState(() => _selectedId = null);
        showToast(context, 'Supplier deleted.');
      }
      await store.load();
    } catch (e) {
      if (mounted) showToast(context, friendlyError(e), isError: true);
    }
  }

  List<Widget> _detail(double width) {
    final id = _selectedId!;
    final supplier = store.supplierById(id);
    if (supplier == null) {
      return const [EmptyStatePanel(icon: Icons.storefront_outlined, title: 'Supplier not found', message: 'Choose a supplier from the list.')];
    }
    final canPost = state.hasPerm(Permissions.purchasesPost);

    final info = <String>[
      'Code ${supplier['code']}',
      if ((supplier['contact_person'] ?? '').toString().isNotEmpty) 'Contact ${supplier['contact_person']}',
      if ((supplier['phone'] ?? '').toString().isNotEmpty) '${supplier['phone']}',
      'Payment terms ${toInt(supplier['payment_terms_days'])} days',
    ];

    final head = <Widget>[
      Semantics(header: true, child: Text('${supplier['name']}', style: ViolaType.title20)),
      const SizedBox(height: ViolaSpace.s4),
      Text(info.join(' · '), style: ViolaType.body14.copyWith(color: ViolaColors.muted)),
      const SizedBox(height: ViolaSpace.s12),
      Wrap(
        spacing: ViolaSpace.s8,
        runSpacing: ViolaSpace.s8,
        children: [
          OutlinedButton.icon(
            onPressed: () {
              store.openLink(target: 'invoices', supplierId: id);
              widget.onSection('invoices');
            },
            icon: const Icon(Icons.receipt_long_outlined, size: 18),
            label: const Text('See invoices'),
          ),
          if (canPost)
            OutlinedButton.icon(
              onPressed: () => _recordInvoiceFor(id),
              icon: const Icon(Icons.add_outlined, size: 18),
              label: const Text('Record invoice'),
            ),
          if (state.hasPerm(Permissions.suppliersManage)) ...[
            OutlinedButton.icon(
              onPressed: () => _editSupplier(supplier),
              icon: const Icon(Icons.edit_outlined, size: 18),
              label: const Text('Edit'),
            ),
            IconButton(
              tooltip: 'Delete supplier',
              onPressed: () => _deleteSupplier(supplier),
              icon: const Icon(Icons.delete_outline, color: ViolaColors.danger),
            ),
          ],
        ],
      ),
      const SizedBox(height: ViolaSpace.s16),
    ];

    if (_ledgerLoading && _ledger == null) {
      return [
        ...head,
        const Padding(padding: EdgeInsets.all(ViolaSpace.s32), child: Center(child: CircularProgressIndicator())),
      ];
    }
    if (_ledgerError != null && _ledger == null) {
      return [
        ...head,
        SizedBox(height: 280, child: ErrorRetryPanel(message: _ledgerError!, onRetry: () => _loadLedger(id))),
      ];
    }
    final ledger = _ledger;
    if (ledger == null) return head;

    final all = (ledger['ledger'] as List? ?? []).cast<Map<String, dynamic>>();
    final invById = <int, Map<String, dynamic>>{
      for (final i in (ledger['invoices'] as List? ?? []).cast<Map<String, dynamic>>()) toInt(i['id']): i,
    };
    final closing = toInt(ledger['closing_balance_paisa']);
    final billed = all.where((e) => e['entry_type'] == 'purchase').fold<int>(0, (s, e) => s + toInt(e['credit_paisa']));
    final paid = all.where((e) => e['entry_type'] == 'payment').fold<int>(0, (s, e) => s + toInt(e['debit_paisa']));
    final returned = all.where((e) => e['entry_type'] == 'return').fold<int>(0, (s, e) => s + toInt(e['debit_paisa']));

    final entries = all.where((e) {
      if (_typeFilter != 'all' && e['entry_type'] != _typeFilter) return false;
      final d = (e['date'] ?? '').toString();
      if (d.isNotEmpty) {
        if (_from != null && d.compareTo(_from!) < 0) return false;
        if (_to != null && d.compareTo(_to!) > 0) return false;
      }
      return true;
    }).toList();

    var overdueCount = 0;
    var overdueAmount = 0;
    for (final i in store.invoices) {
      if (toInt(i['supplier_id']) == id && overdueDays(i) != null) {
        overdueCount++;
        overdueAmount += toInt(i['balance_paisa']);
      }
    }

    final cols = width >= 640 ? 3 : (width >= 420 ? 2 : 1);
    final kw = (width - ViolaSpace.s12 * (cols - 1)) / cols;
    final table = width >= 760;

    return [
      ...head,
      Wrap(
        spacing: ViolaSpace.s12,
        runSpacing: ViolaSpace.s12,
        children: [
          SizedBox(
            width: kw,
            child: KpiCard(
              title: 'Supplier balance',
              value: formatPkr(closing),
              subtitle: 'Everything we owe this supplier, all invoices',
              icon: Icons.account_balance_wallet_outlined,
              accent: closing > 0 ? ViolaColors.warning : ViolaColors.primary,
            ),
          ),
          SizedBox(
            width: kw,
            child: KpiCard(title: 'Total billed', value: formatPkr(billed), subtitle: 'Invoices from this supplier', icon: Icons.shopping_cart_outlined),
          ),
          SizedBox(
            width: kw,
            child: KpiCard(
              title: 'Total paid',
              value: formatPkr(paid),
              subtitle: returned > 0 ? 'Plus ${formatPkr(returned)} returned to supplier' : 'Payments made to this supplier',
              icon: Icons.check_circle_outline,
              accent: ViolaColors.success,
            ),
          ),
        ],
      ),
      if (overdueCount > 0) ...[
        const SizedBox(height: ViolaSpace.s12),
        InlineMessage(
          '$overdueCount overdue ${overdueCount == 1 ? 'invoice' : 'invoices'} with an invoice balance of ${formatPkr(overdueAmount)}.',
          isError: true,
          icon: Icons.event_busy_outlined,
        ),
      ],
      const SizedBox(height: ViolaSpace.s16),
      ViolaPanel(
        title: 'Ledger',
        trailing: Text('Showing ${entries.length} of ${all.length}', style: ViolaType.caption12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: ViolaSpace.s8,
              runSpacing: ViolaSpace.s8,
              children: [
                for (final f in const [('all', 'All entries'), ('purchase', 'Purchases'), ('payment', 'Payments'), ('return', 'Returns')])
                  ChoiceChip(
                    label: Text(f.$2),
                    selected: _typeFilter == f.$1,
                    onSelected: (_) => setState(() => _typeFilter = f.$1),
                  ),
              ],
            ),
            const SizedBox(height: ViolaSpace.s12),
            Wrap(
              spacing: ViolaSpace.s12,
              runSpacing: ViolaSpace.s12,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                SizedBox(
                  width: width < 480 ? double.infinity : 208,
                  child: DateField(
                    label: 'From date',
                    value: _from,
                    onPick: () async {
                      final d = await pickDay(context, current: _from, helpText: 'Show entries from');
                      if (d != null) setState(() => _from = d);
                    },
                    onClear: () => setState(() => _from = null),
                  ),
                ),
                SizedBox(
                  width: width < 480 ? double.infinity : 208,
                  child: DateField(
                    label: 'To date',
                    value: _to,
                    onPick: () async {
                      final d = await pickDay(context, current: _to ?? _from, helpText: 'Show entries up to');
                      if (d != null) setState(() => _to = d);
                    },
                    onClear: () => setState(() => _to = null),
                  ),
                ),
                if (_hasFilters)
                  TextButton.icon(
                    onPressed: _clearFilters,
                    icon: const Icon(Icons.filter_alt_off_outlined, size: 18),
                    label: const Text('Clear filters'),
                  ),
              ],
            ),
          ],
        ),
      ),
      const SizedBox(height: ViolaSpace.s16),
      if (entries.isEmpty)
        const SizedBox(
          height: 240,
          child: EmptyStatePanel(
            icon: Icons.menu_book_outlined,
            title: 'No ledger entries match',
            message: 'Change the entry type or the dates above, or clear the filters.',
          ),
        )
      else
        table ? _ledgerTable(entries, invById) : _ledgerCards(entries, invById),
    ];
  }

  // Readable description parts for a ledger entry.
  ({String title, String detail}) _describe(Map<String, dynamic> e) {
    final type = e['entry_type'];
    final desc = (e['description'] ?? '').toString();
    final ref = (e['reference'] ?? '').toString();
    switch (type) {
      case 'purchase':
        return (title: 'Invoice $ref', detail: '');
      case 'payment':
        final m = RegExp(r'^Payment via (\S+)(?: \((.*)\))?$').firstMatch(desc);
        final method = m == null ? 'Payment' : paymentMethodLabel(m.group(1));
        final account = m?.group(2) ?? '';
        final parts = [if (account.isNotEmpty) account, if (ref.isNotEmpty) 'Ref $ref'];
        return (title: 'Payment · $method', detail: parts.join(' · '));
      case 'return':
        return (title: 'Purchase return', detail: desc.replaceFirst('Purchase Return: ', ''));
      default:
        return (title: 'Opening balance', detail: 'Owed before Voila was used');
    }
  }

  Widget _purchaseExtras(Map<String, dynamic> e, Map<int, Map<String, dynamic>> invById, {required bool compact}) {
    final inv = invById[toInt(e['voucher_id'])];
    if (inv == null) return const SizedBox.shrink();
    final days = overdueDays(inv);
    final bal = toInt(inv['balance_paisa']);
    return Padding(
      padding: const EdgeInsets.only(top: ViolaSpace.s4),
      child: Wrap(
        spacing: ViolaSpace.s8,
        runSpacing: ViolaSpace.s4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          invoiceStatusPill(inv['status']),
          if (days != null) overduePill(days),
          Text(
            bal > 0 ? 'Invoice balance ${formatPkr(bal)}' : 'Invoice balance PKR 0',
            style: ViolaType.caption12,
          ),
          if (!compact && (e['due_date'] ?? '').toString().isNotEmpty) Text('Due ${formatDay(e['due_date'])}', style: ViolaType.caption12),
        ],
      ),
    );
  }

  bool _clickable(Map<String, dynamic> e) =>
      e['voucher_id'] != null && (e['entry_type'] == 'purchase' || e['entry_type'] == 'payment');

  Widget _ledgerTable(List<Map<String, dynamic>> entries, Map<int, Map<String, dynamic>> invById) {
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
                SizedBox(width: 112, child: Text('Date', style: ViolaType.caption12Semi)),
                Expanded(flex: 4, child: Text('Entry', style: ViolaType.caption12Semi)),
                Expanded(flex: 2, child: Text('Billed', textAlign: TextAlign.right, style: ViolaType.caption12Semi)),
                Expanded(flex: 2, child: Text('Paid', textAlign: TextAlign.right, style: ViolaType.caption12Semi)),
                Expanded(flex: 2, child: Text('Supplier balance', textAlign: TextAlign.right, style: ViolaType.caption12Semi)),
                SizedBox(width: 136),
              ],
            ),
            for (final e in entries)
              () {
                final d = _describe(e);
                final clickable = _clickable(e);
                final debit = toInt(e['debit_paisa']);
                final credit = toInt(e['credit_paisa']);
                final date = (e['date'] ?? '').toString();
                return InkWell(
                  onTap: clickable ? () => _openEntry(e) : null,
                  child: Container(
                    constraints: const BoxConstraints(minHeight: 64),
                    padding: const EdgeInsets.symmetric(horizontal: ViolaSpace.s16, vertical: ViolaSpace.s12),
                    decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: ViolaColors.border))),
                    child: Row(
                      children: [
                        SizedBox(
                          width: 112,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(date.isEmpty ? 'Opening' : formatDay(date), style: ViolaType.body14Semi),
                              Text((e['voucher_number'] ?? '').toString().replaceAll('OPENING', ''), style: ViolaType.caption12),
                            ],
                          ),
                        ),
                        Expanded(
                          flex: 4,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(d.title, style: ViolaType.body14Semi),
                              if (d.detail.isNotEmpty) Text(d.detail, style: ViolaType.caption12),
                              if (e['entry_type'] == 'purchase') _purchaseExtras(e, invById, compact: false),
                            ],
                          ),
                        ),
                        Expanded(
                          flex: 2,
                          child: Text(credit > 0 ? formatPkr(credit) : '—', textAlign: TextAlign.right, style: ViolaType.amount14(bold: false)),
                        ),
                        Expanded(
                          flex: 2,
                          child: Text(
                            debit > 0 ? formatPkr(debit) : '—',
                            textAlign: TextAlign.right,
                            style: ViolaType.amount14(color: debit > 0 ? ViolaColors.success : ViolaColors.ink, bold: false),
                          ),
                        ),
                        Expanded(
                          flex: 2,
                          child: Text(formatPkr(e['running_balance_paisa']), textAlign: TextAlign.right, style: ViolaType.amount14()),
                        ),
                        SizedBox(
                          width: 136,
                          child: clickable
                              ? Row(
                                  mainAxisAlignment: MainAxisAlignment.end,
                                  children: [
                                    Text('View voucher', style: ViolaType.caption12Semi.copyWith(color: ViolaColors.primary)),
                                    const Icon(Icons.chevron_right_outlined, color: ViolaColors.primary),
                                  ],
                                )
                              : null,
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

  Widget _ledgerCards(List<Map<String, dynamic>> entries, Map<int, Map<String, dynamic>> invById) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final e in entries)
          () {
            final d = _describe(e);
            final clickable = _clickable(e);
            final debit = toInt(e['debit_paisa']);
            final credit = toInt(e['credit_paisa']);
            final date = (e['date'] ?? '').toString();
            final isPayment = debit > 0;
            final amount = isPayment ? debit : credit;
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
                  onTap: clickable ? () => _openEntry(e) : null,
                  child: Padding(
                    padding: const EdgeInsets.all(ViolaSpace.s12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(child: Text(date.isEmpty ? 'Opening balance' : formatDay(date), style: ViolaType.body14Bold)),
                            Text((e['voucher_number'] ?? '').toString().replaceAll('OPENING', ''), style: ViolaType.caption12),
                          ],
                        ),
                        const SizedBox(height: ViolaSpace.s4),
                        Text(d.title, style: ViolaType.body14Semi),
                        if (d.detail.isNotEmpty) Text(d.detail, style: ViolaType.caption12),
                        if (e['entry_type'] == 'purchase') _purchaseExtras(e, invById, compact: false),
                        const SizedBox(height: ViolaSpace.s12),
                        Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(isPayment ? 'Paid' : 'Billed', style: ViolaType.caption12),
                                  Text(
                                    amount > 0 ? formatPkr(amount) : '—',
                                    style: ViolaType.amount14(color: isPayment ? ViolaColors.success : ViolaColors.ink),
                                  ),
                                ],
                              ),
                            ),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.end,
                                children: [
                                  const Text('Supplier balance', style: ViolaType.caption12),
                                  Text(formatPkr(e['running_balance_paisa']), style: ViolaType.amount14()),
                                ],
                              ),
                            ),
                          ],
                        ),
                        if (clickable)
                          ConstrainedBox(
                            constraints: const BoxConstraints(minHeight: 48),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.end,
                              children: [
                                Text('View voucher', style: ViolaType.body14Semi.copyWith(color: ViolaColors.primary)),
                                const Icon(Icons.chevron_right_outlined, color: ViolaColors.primary),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            );
          }(),
      ],
    );
  }
}
