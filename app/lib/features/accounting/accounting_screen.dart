import 'dart:async';
import 'package:flutter/material.dart';
import 'package:viola_shared/viola_shared.dart';
import '../../core/format/labels.dart';
import '../../core/state/app_state.dart';
import '../../core/theme/viola_theme.dart';
import '../../core/widgets/common_widgets.dart';
import '../../core/widgets/period_comparison_panel.dart';
import '../inventory/section_layout.dart';
import '../tables/screen_controls.dart' show showViolaForm;

/// Screen id used by deep links (`state.openScreen('accounts', section: 'journals')`).
const String kAccountsScreenId = 'accounts';

class AccountingScreen extends StatefulWidget {
  final ViolaAppState state;
  const AccountingScreen({super.key, required this.state});

  @override
  State<AccountingScreen> createState() => _AccountingScreenState();
}

const Map<String, String> _voucherLabels = {
  'sales': 'Sale',
  'refund': 'Refund',
  'purchase': 'Supplier invoice',
  'supplier_payment': 'Supplier payment',
  'expense': 'Expense',
  'inventory_adjustment': 'Stock adjustment',
  'waste': 'Waste',
  'manual': 'Manual entry',
  'reversal': 'Reversal',
};

String _voucherLabel(dynamic code) => _voucherLabels[code?.toString() ?? ''] ?? prettyCode(code);

const _sectionIds = ['pnl', 'expenses', 'journals', 'cashbook', 'payables', 'trial', 'coa'];

class _AccountingScreenState extends State<AccountingScreen> {
  List<Map<String, dynamic>> _accounts = [];
  List<Map<String, dynamic>> _journals = [];
  List<Map<String, dynamic>> _expenses = [];
  Map<String, dynamic>? _cashbook;
  Map<String, dynamic>? _aging;
  Map<String, dynamic>? _trialBalance;
  Map<String, dynamic>? _pnl;
  bool _loading = true;
  bool _refreshing = false;
  bool _reloadQueued = false;
  String? _loadError;
  DateTime? _updatedAt;

  String _section = 'pnl';
  String _period = 'month'; // month | 30d | all
  final TextEditingController _journalSearch = TextEditingController();

  int _lastTick = 0;
  int _lastNavId = -1;
  bool _wasActive = true;
  Timer? _tickDebounce;

  bool get _canPost => widget.state.hasPerm(Permissions.accountingPost);
  bool get _canReverse => widget.state.hasPerm(Permissions.accountingReverse);
  bool get _hasData => _pnl != null;

  @override
  void initState() {
    super.initState();
    _lastTick = widget.state.realtimeTick;
    widget.state.addListener(_onStateChanged);
    widget.state.navRequest.addListener(_onNavRequest);
    final pending = widget.state.navRequest.value;
    if (pending != null && pending.screen == kAccountsScreenId) {
      _lastNavId = pending.id;
      if (pending.section != null && _sectionIds.contains(pending.section)) _section = pending.section!;
    }
    _load();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final active = TickerMode.valuesOf(context).enabled;
    final stale = _updatedAt == null || DateTime.now().difference(_updatedAt!) > const Duration(seconds: 15);
    if (active && !_wasActive && _hasData && stale) _load(silent: true);
    _wasActive = active;
  }

  @override
  void dispose() {
    _tickDebounce?.cancel();
    widget.state.removeListener(_onStateChanged);
    widget.state.navRequest.removeListener(_onNavRequest);
    _journalSearch.dispose();
    super.dispose();
  }

  void _onStateChanged() {
    if (!mounted) return;
    final tick = widget.state.realtimeTick;
    if (tick != _lastTick) {
      _lastTick = tick;
      _tickDebounce?.cancel();
      _tickDebounce = Timer(const Duration(seconds: 2), () {
        if (mounted) _load(silent: true);
      });
    }
    // Permissions can change after the Owner edits Manager access.
    setState(() {});
  }

  void _onNavRequest() {
    final req = widget.state.navRequest.value;
    if (req == null || req.screen != kAccountsScreenId || req.id == _lastNavId) return;
    _lastNavId = req.id;
    final sec = req.section;
    if (sec != null && _sectionIds.contains(sec)) setState(() => _section = sec);
  }

  (String?, String?) get _periodRange {
    final today = todayPkt();
    switch (_period) {
      case 'month':
        return ('${today.substring(0, 7)}-01', today);
      case '30d':
        return (shiftDay(today, -29), today);
      default:
        return (null, null);
    }
  }

  String get _pnlQuery {
    final (from, to) = _periodRange;
    if (from == null) return '';
    return '?from_date=$from&to_date=$to';
  }

  Future<void> _load({bool silent = false}) async {
    if (_refreshing) {
      _reloadQueued = true;
      return;
    }
    final firstLoad = !_hasData;
    setState(() {
      if (firstLoad) _loading = true;
      _refreshing = true;
      if (!silent) _loadError = null;
    });
    try {
      final api = widget.state.api;
      final r = await Future.wait([
        api.get('/api/accounting/accounts'),
        api.get('/api/accounting/journals'),
        api.get('/api/accounting/expenses'),
        api.get('/api/accounting/cashbook'),
        api.get('/api/accounting/payables-aging'),
        api.get('/api/accounting/trial-balance'),
        api.get('/api/accounting/profit-loss$_pnlQuery'),
      ]);
      _accounts = (r[0]['accounts'] as List? ?? []).cast<Map<String, dynamic>>();
      _journals = (r[1]['journals'] as List? ?? []).cast<Map<String, dynamic>>();
      _expenses = (r[2]['expenses'] as List? ?? []).cast<Map<String, dynamic>>();
      _cashbook = r[3];
      _aging = r[4];
      _trialBalance = r[5];
      _pnl = r[6];
      _updatedAt = DateTime.now();
      _loadError = null;
    } catch (e) {
      if (!_hasData) {
        _loadError = e.toString();
      } else if (!silent && mounted) {
        showToast(context, 'Could not refresh accounts. Showing the last loaded figures. $e', isError: true);
      }
    } finally {
      if (mounted) {
        setState(() {
          _loading = false;
          _refreshing = false;
        });
        if (_reloadQueued) {
          _reloadQueued = false;
          _load(silent: true);
        }
      }
    }
  }

  Future<void> _loadPnlOnly() async {
    try {
      final p = await widget.state.api.get('/api/accounting/profit-loss$_pnlQuery');
      if (mounted) setState(() => _pnl = p);
    } catch (e) {
      if (mounted) showToast(context, 'Could not load profit and loss. $e', isError: true);
    }
  }

  Future<void> _recordExpense() async {
    final expAccs = _accounts
        .where((a) => a['account_type'] == 'expense' && a['sub_type'] != 'cogs' && a['is_active'] != false)
        .toList();
    final payAccs = _accounts
        .where((a) => (a['sub_type'] == 'cash' || a['sub_type'] == 'bank') && a['is_active'] != false)
        .toList();
    if (expAccs.isEmpty || payAccs.isEmpty) {
      showToast(context, 'No operating expense or cash/bank accounts are set up yet.', isError: true);
      return;
    }
    final done = await showDialog<bool>(
      context: context,
      builder: (ctx) => _ExpenseDialog(state: widget.state, expenseAccounts: expAccs, paymentAccounts: payAccs),
    );
    if (done == true) {
      if (mounted) {
        setState(() => _section = 'expenses');
        showToast(context, 'Expense recorded.');
      }
      _load(silent: true);
    }
  }

  Future<void> _editExpense(Map<String, dynamic> e) async {
    final payeeCtrl = TextEditingController(text: (e['payee'] ?? '').toString());
    final descCtrl = TextEditingController(text: (e['description'] ?? '').toString());
    final dateCtrl = TextEditingController(text: (e['expense_date'] ?? '').toString().split('T').first);
    final amtCtrl = TextEditingController(text: (toInt(e['amount_paisa']) / 100.0).toStringAsFixed(0));
    final reasonCtrl = TextEditingController();
    final expAccs = _accounts
        .where((a) => a['account_type'] == 'expense' && a['sub_type'] != 'cogs' && a['is_active'] != false)
        .toList();
    final payAccs = _accounts
        .where((a) => (a['sub_type'] == 'cash' || a['sub_type'] == 'bank') && a['is_active'] != false)
        .toList();
    var expAccId = toInt(e['expense_account_id'], expAccs.isNotEmpty ? toInt(expAccs.first['id']) : 0);
    var payAccId = toInt(e['payment_account_id'], payAccs.isNotEmpty ? toInt(payAccs.first['id']) : 0);

    final ok = await showViolaForm(
      context,
      title: 'Edit expense ${e['voucher_number']}',
      subtitle: 'Re-posts the accounting entry cleanly and logs an audit trail.',
      confirmLabel: 'Save changes',
      builder: (_, refresh, submit) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (expAccs.any((a) => toInt(a['id']) == expAccId)) ...[
            DropdownButtonFormField<int>(
              initialValue: expAccId,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Expense account'),
              items: [
                for (final a in expAccs)
                  DropdownMenuItem(value: toInt(a['id']), child: Text('${a['code']} - ${a['name']}', overflow: TextOverflow.ellipsis)),
              ],
              onChanged: (v) {
                if (v != null) expAccId = v;
                refresh();
              },
            ),
            const SizedBox(height: ViolaSpace.s12),
          ],
          if (payAccs.any((a) => toInt(a['id']) == payAccId)) ...[
            DropdownButtonFormField<int>(
              initialValue: payAccId,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Paid from'),
              items: [
                for (final a in payAccs)
                  DropdownMenuItem(value: toInt(a['id']), child: Text('${a['code']} - ${a['name']}', overflow: TextOverflow.ellipsis)),
              ],
              onChanged: (v) {
                if (v != null) payAccId = v;
                refresh();
              },
            ),
            const SizedBox(height: ViolaSpace.s12),
          ],
          TextField(
            controller: amtCtrl,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(labelText: 'Amount (PKR)', prefixText: 'PKR '),
          ),
          const SizedBox(height: ViolaSpace.s12),
          TextField(controller: dateCtrl, decoration: const InputDecoration(labelText: 'Expense date (YYYY-MM-DD)')),
          const SizedBox(height: ViolaSpace.s12),
          TextField(controller: payeeCtrl, decoration: const InputDecoration(labelText: 'Payee')),
          const SizedBox(height: ViolaSpace.s12),
          TextField(controller: descCtrl, decoration: const InputDecoration(labelText: 'Description')),
          const SizedBox(height: ViolaSpace.s12),
          TextField(
            controller: reasonCtrl,
            onSubmitted: (_) => submit(),
            decoration: const InputDecoration(labelText: 'Reason for edit (audit log)', hintText: 'e.g. Fixed bill amount typo'),
          ),
        ],
      ),
      onSubmit: () async {
        final paisa = Money.parse(amtCtrl.text.trim().isEmpty ? '0' : amtCtrl.text.trim()).paisa;
        if (paisa <= 0) return 'Enter an amount greater than 0.';
        await widget.state.api.put('/api/accounting/expenses/${e['id']}', {
          'expense_date': dateCtrl.text.trim(),
          'expense_account_id': expAccId,
          'payment_account_id': payAccId,
          'amount_paisa': paisa,
          'payee': payeeCtrl.text.trim(),
          'description': descCtrl.text.trim(),
          'reason': reasonCtrl.text.trim().isEmpty ? 'Manual expense correction' : reasonCtrl.text.trim(),
        });
        return null;
      },
    );
    payeeCtrl.dispose();
    descCtrl.dispose();
    dateCtrl.dispose();
    amtCtrl.dispose();
    reasonCtrl.dispose();
    if (ok && mounted) {
      showToast(context, 'Expense updated and ledger synced.');
      _load(silent: true);
    }
  }

  Future<void> _deleteExpense(Map<String, dynamic> e) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Delete expense ${e['voucher_number']}?'),
        content: const Text('This reverses its journal entry and removes the expense record.'),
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
      await widget.state.api.delete('/api/accounting/expenses/${e['id']}');
      if (mounted) showToast(context, 'Expense deleted and journal reversed.');
      _load(silent: true);
    } catch (err) {
      if (mounted) showToast(context, friendlyError(err), isError: true);
    }
  }

  Future<void> _manualJournal() async {
    final active = _accounts.where((a) => a['is_active'] != false).toList();
    if (active.length < 2) {
      showToast(context, 'At least 2 accounts are needed.', isError: true);
      return;
    }
    var debitCode = active.first['code'].toString();
    var creditCode = active.last['code'].toString();
    final amtCtrl = TextEditingController();
    final descCtrl = TextEditingController();

    final ok = await showViolaForm(
      context,
      title: 'Manual journal entry',
      subtitle: 'Posts a balanced debit and credit entry directly to the general ledger.',
      confirmLabel: 'Post entry',
      fullScreenOnPhone: true,
      builder: (ctx, refresh, submit) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          DropdownButtonFormField<String>(
            initialValue: debitCode,
            isExpanded: true,
            decoration: const InputDecoration(
              labelText: 'Debit account',
              helperText: 'Account receiving value (increases expenses or cash/bank)',
            ),
            items: [
              for (final a in active)
                DropdownMenuItem(
                  value: a['code'].toString(),
                  child: Text('${a['code']} - ${a['name']}', overflow: TextOverflow.ellipsis),
                ),
            ],
            onChanged: (v) {
              debitCode = v ?? debitCode;
              refresh();
            },
          ),
          const SizedBox(height: ViolaSpace.s12),
          DropdownButtonFormField<String>(
            initialValue: creditCode,
            isExpanded: true,
            decoration: const InputDecoration(
              labelText: 'Credit account',
              helperText: 'Source account (decreases cash/bank or increases liabilities)',
            ),
            items: [
              for (final a in active)
                DropdownMenuItem(
                  value: a['code'].toString(),
                  child: Text('${a['code']} - ${a['name']}', overflow: TextOverflow.ellipsis),
                ),
            ],
            onChanged: (v) {
              creditCode = v ?? creditCode;
              refresh();
            },
          ),
          const SizedBox(height: ViolaSpace.s12),
          TextField(
            controller: amtCtrl,
            autofocus: true,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            textInputAction: TextInputAction.next,
            decoration: const InputDecoration(labelText: 'Amount (PKR)', prefixText: 'PKR '),
          ),
          const SizedBox(height: ViolaSpace.s12),
          TextField(
            controller: descCtrl,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => submit(),
            decoration: const InputDecoration(labelText: 'Description (optional)', hintText: 'e.g. Owner cash deposit'),
          ),
        ],
      ),
      onSubmit: () async {
        if (debitCode == creditCode) return 'Debit and credit accounts must be different.';
        int paisa;
        try {
          paisa = Money.parse(amtCtrl.text.trim().isEmpty ? '0' : amtCtrl.text.trim()).paisa;
        } catch (_) {
          return 'Enter a valid amount in PKR.';
        }
        if (paisa <= 0) return 'Enter an amount greater than 0.';
        await widget.state.api.post('/api/accounting/journals', {
          'branch_id': widget.state.activeBranchId,
          'description': descCtrl.text.trim().isEmpty ? 'Manual journal entry' : descCtrl.text.trim(),
          'lines': [
            {'account_code': debitCode, 'debit_paisa': paisa, 'credit_paisa': 0},
            {'account_code': creditCode, 'debit_paisa': 0, 'credit_paisa': paisa},
          ],
        });
        return null;
      },
    );
    amtCtrl.dispose();
    descCtrl.dispose();
    if (ok && mounted) {
      setState(() => _section = 'journals');
      showToast(context, 'Journal entry posted.');
      _load(silent: true);
    }
  }

  Future<void> _reverseEntry(Map<String, dynamic> je) async {
    final done = await showDialog<bool>(
      context: context,
      builder: (ctx) => _ReverseDialog(state: widget.state, entry: je),
    );
    if (done == true) {
      if (mounted) showToast(context, 'Reversal posted. The original entry is kept for the record.');
      _load(silent: true);
    }
  }

  static const _options = [
    SectionOption('pnl', 'Profit and loss', Icons.trending_up_outlined),
    SectionOption('expenses', 'Expenses', Icons.receipt_long_outlined),
    SectionOption('journals', 'Journal entries', Icons.book_outlined),
    SectionOption('cashbook', 'Cashbook', Icons.account_balance_wallet_outlined),
    SectionOption('payables', 'Supplier payables', Icons.payments_outlined),
    SectionOption('trial', 'Trial balance', Icons.balance_outlined),
    SectionOption('coa', 'Chart of accounts', Icons.account_tree_outlined),
  ];

  @override
  Widget build(BuildContext context) {
    final gutter = pageGutter(context);
    final updated = _updatedAt == null ? null : 'Updated ${formatTimePkt(_updatedAt!.toUtc())}';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(gutter, ViolaSpace.s16, gutter, ViolaSpace.s8),
          child: PageHeader(
            title: 'Profit and expenses',
            subtitle: updated ?? 'Profit, expenses, cash and the ledger',
            actions: [
              if (_canPost)
                OutlinedButton.icon(
                  onPressed: _hasData ? _manualJournal : null,
                  icon: const Icon(Icons.book_outlined, size: 18),
                  label: const Text('Manual journal'),
                ),
              OutlinedButton.icon(
                onPressed: _refreshing ? null : () => _load(),
                icon: const Icon(Icons.refresh_outlined, size: 18),
                label: const Text('Refresh'),
              ),
            ],
            primaryAction: _canPost
                ? ElevatedButton.icon(
                    onPressed: _hasData ? _recordExpense : null,
                    icon: const Icon(Icons.add_outlined, size: 18),
                    label: const Text('Record expense'),
                  )
                : null,
          ),
        ),
        if (_refreshing)
          const LinearProgressIndicator(minHeight: 2, color: ViolaColors.primary)
        else
          const SizedBox(height: 2),
        Expanded(
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : _loadError != null
                  ? ErrorRetryPanel(message: _loadError!, onRetry: () => _load())
                  : SectionLayout(
                      options: _options,
                      selectedId: _section,
                      label: 'Show',
                      onChanged: (id) => setState(() => _section = id),
                      child: _body(gutter),
                    ),
        ),
      ],
    );
  }

  Widget _body(double gutter) {
    switch (_section) {
      case 'expenses':
        return _buildExpenses(gutter);
      case 'journals':
        return _buildJournals(gutter);
      case 'cashbook':
        return _buildCashbook(gutter);
      case 'payables':
        return _buildPayables(gutter);
      case 'trial':
        return _buildTrialBalance(gutter);
      case 'coa':
        return _buildCoa(gutter);
      default:
        return _buildPnl(gutter);
    }
  }

  EdgeInsets _pad(double gutter) => EdgeInsets.fromLTRB(
        isPhoneWidth(context) ? gutter : ViolaSpace.s8,
        ViolaSpace.s8,
        gutter,
        ViolaSpace.s24,
      );

  /// Bordered table container; rows are separated by thin dividers.
  Widget _tableCard({Widget? header, required List<Widget> rows}) {
    return Container(
      decoration: BoxDecoration(
        color: ViolaColors.surface,
        borderRadius: BorderRadius.circular(ViolaRadius.md),
        border: Border.all(color: ViolaColors.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [if (header != null) header, ...rows],
      ),
    );
  }

  Widget _row(Widget child, {bool last = false}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: ViolaSpace.s16, vertical: ViolaSpace.s12),
      decoration: BoxDecoration(border: last ? null : const Border(bottom: BorderSide(color: ViolaColors.border))),
      child: child,
    );
  }

  Widget _empty(IconData icon, String title, String message) => Padding(
        padding: const EdgeInsets.only(top: ViolaSpace.s24),
        child: EmptyStatePanel(icon: icon, title: title, message: message),
      );

  Text _hdr(String t, {bool right = false}) =>
      Text(t, textAlign: right ? TextAlign.right : TextAlign.left, style: ViolaType.caption12Semi);

  // ---------------------------------------------------------------- profit and loss

  Widget _buildPnl(double gutter) {
    final pnl = _pnl ?? {};
    final revRows = (pnl['revenue_rows'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();
    final cogsRows = (pnl['cogs_rows'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();
    final expRows = (pnl['expense_rows'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();
    final (from, to) = _periodRange;
    final range = from == null ? 'All time' : '${formatDay(from)} to ${formatDay(to)}';

    Widget line(String label, dynamic paisa, {bool strong = false}) => Padding(
          padding: const EdgeInsets.symmetric(vertical: ViolaSpace.s8),
          child: Row(
            children: [
              Expanded(child: Text(label, style: strong ? ViolaType.body14Bold : ViolaType.body14)),
              const SizedBox(width: ViolaSpace.s12),
              Text(formatPkr(paisa), style: strong ? ViolaType.amount16() : ViolaType.amount14(bold: false)),
            ],
          ),
        );

    final phone = isPhoneWidth(context);
    final periodDropdown = DropdownButtonFormField<String>(
      initialValue: _period,
      isExpanded: true,
      decoration: const InputDecoration(labelText: 'Period'),
      items: const [
        DropdownMenuItem(value: 'month', child: Text('This month')),
        DropdownMenuItem(value: '30d', child: Text('Last 30 days')),
        DropdownMenuItem(value: 'all', child: Text('All time')),
      ],
      onChanged: (v) {
        if (v == null || v == _period) return;
        setState(() => _period = v);
        _loadPnlOnly();
      },
    );
    return ListView(
      key: const PageStorageKey('acc-pnl'),
      padding: _pad(gutter),
      children: [
        if (phone) ...[
          periodDropdown,
          if (range.isNotEmpty) ...[
            const SizedBox(height: ViolaSpace.s8),
            Text(range, style: ViolaType.caption12),
          ],
        ] else
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              SizedBox(width: 220, child: periodDropdown),
              const SizedBox(width: ViolaSpace.s12),
              Expanded(child: Text(range, style: ViolaType.caption12)),
            ],
          ),
        const SizedBox(height: ViolaSpace.s12),
        PeriodComparisonPanel(
          state: widget.state,
          focusSection: 'pnl',
          compact: true,
        ),
        const SizedBox(height: ViolaSpace.s12),
        ViolaPanel(
          title: 'Summary',
          child: Column(
            children: [
              line('Revenue', pnl['total_revenue_paisa']),
              line('Cost of goods sold', pnl['total_cogs_paisa']),
              const Divider(),
              line('Gross profit', pnl['gross_profit_paisa'], strong: true),
              line('Operating expenses', pnl['total_operating_expenses_paisa']),
              const Divider(),
              line('Net profit', pnl['net_profit_paisa'], strong: true),
            ],
          ),
        ),
        const SizedBox(height: ViolaSpace.s12),
        _pnlSection('Revenue', revRows),
        const SizedBox(height: ViolaSpace.s12),
        _pnlSection('Cost of goods sold', cogsRows),
        const SizedBox(height: ViolaSpace.s12),
        _pnlSection('Operating expenses', expRows),
      ],
    );
  }

  Widget _pnlSection(String title, List<Map<String, dynamic>> rows) {
    return ViolaPanel(
      title: title,
      padding: EdgeInsets.zero,
      child: rows.isEmpty
          ? const Padding(
              padding: EdgeInsets.all(ViolaSpace.s16),
              child: Text('Nothing posted in this period.', style: ViolaType.body14),
            )
          : Column(
              children: [
                for (var i = 0; i < rows.length; i++)
                  _row(
                    Row(
                      children: [
                        Expanded(child: Text('${rows[i]['code']}  ${rows[i]['name']}', style: ViolaType.body14)),
                        const SizedBox(width: ViolaSpace.s12),
                        Text(formatPkr(rows[i]['amount_paisa']), style: ViolaType.amount14(bold: false)),
                      ],
                    ),
                    last: i == rows.length - 1,
                  ),
              ],
            ),
    );
  }

  // ---------------------------------------------------------------- expenses

  Widget _buildExpenses(double gutter) {
    final phone = isPhoneWidth(context);
    final total = _expenses.fold<int>(0, (s, e) => s + toInt(e['amount_paisa']));
    if (_expenses.isEmpty) {
      return Padding(
        padding: _pad(gutter),
        child: EmptyStatePanel(
          icon: Icons.receipt_long_outlined,
          title: 'No expenses recorded',
          message: 'Rent, utilities and other costs you record are listed here and posted to the ledger.',
          actionLabel: _canPost ? 'Record expense' : null,
          onAction: _canPost ? _recordExpense : null,
        ),
      );
    }
    return ListView(
      key: const PageStorageKey('acc-expenses'),
      padding: _pad(gutter),
      children: [
        Text('${_expenses.length} expense${_expenses.length == 1 ? '' : 's'}, total ${formatPkr(total)}', style: ViolaType.body14Semi),
        const SizedBox(height: ViolaSpace.s12),
        _tableCard(
          header: phone
              ? null
              : ViolaTableHeader(
                  children: [
                    Expanded(flex: 2, child: _hdr('Date')),
                    Expanded(flex: 4, child: _hdr('Payee and description')),
                    Expanded(flex: 3, child: _hdr('Expense account')),
                    Expanded(flex: 3, child: _hdr('Paid from')),
                    Expanded(flex: 2, child: _hdr('Amount', right: true)),
                    if (_canPost || _canReverse) const SizedBox(width: 84),
                  ],
                ),
          rows: [
            for (var i = 0; i < _expenses.length; i++)
              _row(
                phone ? _expensePhone(_expenses[i]) : _expenseDesktop(_expenses[i]),
                last: i == _expenses.length - 1,
              ),
          ],
        ),
      ],
    );
  }

  Widget _expenseDesktop(Map<String, dynamic> e) {
    final payee = (e['payee'] ?? '').toString();
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(flex: 2, child: Text(formatDay(e['expense_date']), style: ViolaType.body14)),
        Expanded(
          flex: 4,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(payee.isEmpty ? e['description'].toString() : payee, style: ViolaType.body14Semi),
              if (payee.isNotEmpty) Text(e['description'].toString(), style: ViolaType.caption12),
              Text(e['voucher_number'].toString(), style: ViolaType.caption12),
            ],
          ),
        ),
        Expanded(flex: 3, child: Text(e['expense_account_name'].toString(), style: ViolaType.body14)),
        Expanded(flex: 3, child: Text(e['payment_account_name'].toString(), style: ViolaType.body14)),
        Expanded(flex: 2, child: Text(formatPkr(e['amount_paisa']), textAlign: TextAlign.right, style: ViolaType.amount14())),
        if (_canPost || _canReverse)
          SizedBox(
            width: 84,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                if (_canPost)
                  IconButton(
                    tooltip: 'Edit expense',
                    onPressed: () => _editExpense(e),
                    icon: const Icon(Icons.edit_outlined, size: 18, color: ViolaColors.primary),
                  ),
                if (_canReverse)
                  IconButton(
                    tooltip: 'Delete expense',
                    onPressed: () => _deleteExpense(e),
                    icon: const Icon(Icons.delete_outline, size: 18, color: ViolaColors.danger),
                  ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _expensePhone(Map<String, dynamic> e) {
    final payee = (e['payee'] ?? '').toString();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(child: Text(payee.isEmpty ? e['description'].toString() : payee, style: ViolaType.body14Bold)),
            const SizedBox(width: ViolaSpace.s8),
            Text(formatPkr(e['amount_paisa']), style: ViolaType.amount14()),
          ],
        ),
        if (payee.isNotEmpty) Text(e['description'].toString(), style: ViolaType.body14),
        Row(
          children: [
            Expanded(
              child: Text(
                [
                  formatDay(e['expense_date']),
                  if ((e['voucher_number'] ?? '').toString().isNotEmpty) e['voucher_number'].toString(),
                  e['expense_account_name'].toString(),
                  'paid from ${e['payment_account_name']}',
                ].join(' • '),
                style: ViolaType.caption12,
              ),
            ),
            if (_canPost)
              IconButton(
                tooltip: 'Edit expense',
                onPressed: () => _editExpense(e),
                icon: const Icon(Icons.edit_outlined, size: 18, color: ViolaColors.primary),
              ),
            if (_canReverse)
              IconButton(
                tooltip: 'Delete expense',
                onPressed: () => _deleteExpense(e),
                icon: const Icon(Icons.delete_outline, size: 18, color: ViolaColors.danger),
              ),
          ],
        ),
      ],
    );
  }

  // ---------------------------------------------------------------- journals

  Widget _buildJournals(double gutter) {
    final q = _journalSearch.text.trim().toLowerCase();
    final rows = _journals.where((j) {
      if (q.isEmpty) return true;
      return j['voucher_number'].toString().toLowerCase().contains(q) ||
          j['description'].toString().toLowerCase().contains(q) ||
          _voucherLabel(j['voucher_type']).toLowerCase().contains(q);
    }).toList();

    return ListView(
      key: const PageStorageKey('acc-journals'),
      padding: _pad(gutter),
      children: [
        SizedBox(
          width: isPhoneWidth(context) ? double.infinity : 360,
          child: TextField(
            controller: _journalSearch,
            decoration: InputDecoration(
              hintText: 'Search voucher number or description',
              prefixIcon: const Icon(Icons.search_outlined, size: 20),
              suffixIcon: _journalSearch.text.isEmpty
                  ? null
                  : IconButton(
                      tooltip: 'Clear search',
                      icon: const Icon(Icons.close_outlined, size: 18),
                      onPressed: () => setState(_journalSearch.clear),
                    ),
            ),
            onChanged: (_) => setState(() {}),
          ),
        ),
        const SizedBox(height: ViolaSpace.s8),
        Text(
          'Sales, supplier invoices, payments, expenses and refunds post here automatically. Showing the latest ${_journals.length} entries.',
          style: ViolaType.caption12,
        ),
        const SizedBox(height: ViolaSpace.s12),
        if (_journals.isEmpty)
          _empty(Icons.book_outlined, 'No journal entries yet',
              'Entries appear once the first sale, invoice or expense is recorded.')
        else if (rows.isEmpty)
          _empty(Icons.search_off_outlined, 'No entries match', 'Try a different voucher number or description.')
        else
          for (final je in rows)
            Padding(padding: const EdgeInsets.only(bottom: ViolaSpace.s8), child: _journalCard(je)),
      ],
    );
  }

  Widget _journalCard(Map<String, dynamic> je) {
    final lines = (je['lines'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();
    final phone = isPhoneWidth(context);
    final total = lines.fold<int>(0, (s, l) => s + toInt(l['debit_paisa']));
    final status = je['status'].toString();
    final canReverse = _canReverse && status == 'posted' && je['voucher_type'] != 'reversal';
    return Container(
      decoration: BoxDecoration(
        color: ViolaColors.surface,
        borderRadius: BorderRadius.circular(ViolaRadius.md),
        border: Border.all(color: ViolaColors.border),
      ),
      clipBehavior: Clip.antiAlias,
      child: ExpansionTile(
        shape: const Border(),
        collapsedShape: const Border(),
        tilePadding: const EdgeInsets.symmetric(horizontal: ViolaSpace.s16),
        childrenPadding: const EdgeInsets.fromLTRB(ViolaSpace.s16, 0, ViolaSpace.s16, ViolaSpace.s12),
        title: Row(
          children: [
            Expanded(
              child: Text(je['description'].toString(), style: ViolaType.body14Bold, maxLines: 2, overflow: TextOverflow.ellipsis),
            ),
            const SizedBox(width: ViolaSpace.s8),
            Text(formatPkr(total), style: ViolaType.amount14()),
          ],
        ),
        subtitle: Padding(
          padding: const EdgeInsets.only(top: ViolaSpace.s4),
          child: Wrap(
            spacing: ViolaSpace.s8,
            runSpacing: ViolaSpace.s4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                '${formatDay(je['entry_date'])}. ${_voucherLabel(je['voucher_type'])}. ${je['voucher_number']}',
                style: ViolaType.caption12,
              ),
              StatusPill.fromStatus(status),
            ],
          ),
        ),
        children: [
          if (!phone)
            Padding(
              padding: const EdgeInsets.only(bottom: ViolaSpace.s4),
              child: Row(
                children: [
                  Expanded(child: _hdr('Account')),
                  SizedBox(width: 128, child: _hdr('Debit', right: true)),
                  SizedBox(width: 128, child: _hdr('Credit', right: true)),
                ],
              ),
            ),
          for (final l in lines) phone ? _journalLinePhone(l) : _journalLineDesktop(l),
          if (canReverse) ...[
            const SizedBox(height: ViolaSpace.s8),
            Align(
              alignment: Alignment.centerRight,
              child: OutlinedButton.icon(
                onPressed: () => _reverseEntry(je),
                icon: const Icon(Icons.undo_outlined, size: 18),
                label: const Text('Reverse entry'),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _journalLineDesktop(Map<String, dynamic> l) {
    final dr = toInt(l['debit_paisa']);
    final cr = toInt(l['credit_paisa']);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: ViolaSpace.s4),
      child: Row(
        children: [
          Expanded(child: Text('${l['account_code']}  ${l['account_name']}', style: ViolaType.body14)),
          SizedBox(width: 128, child: Text(dr > 0 ? formatPkr(dr) : '', textAlign: TextAlign.right, style: ViolaType.amount14(bold: false))),
          SizedBox(width: 128, child: Text(cr > 0 ? formatPkr(cr) : '', textAlign: TextAlign.right, style: ViolaType.amount14(bold: false))),
        ],
      ),
    );
  }

  Widget _journalLinePhone(Map<String, dynamic> l) {
    final dr = toInt(l['debit_paisa']);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: ViolaSpace.s4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('${l['account_code']}  ${l['account_name']}', style: ViolaType.body14),
                Text(dr > 0 ? 'Debit' : 'Credit', style: ViolaType.caption12),
              ],
            ),
          ),
          const SizedBox(width: ViolaSpace.s8),
          Text(formatPkr(dr > 0 ? dr : l['credit_paisa']), style: ViolaType.amount14(bold: false)),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------- cashbook

  Widget _buildCashbook(double gutter) {
    final phone = isPhoneWidth(context);
    final entries = (_cashbook?['entries'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>().reversed.toList();
    return ListView(
      key: const PageStorageKey('acc-cashbook'),
      padding: _pad(gutter),
      children: [
        ViolaPanel(
          child: Row(
            children: [
              const Icon(Icons.account_balance_outlined, color: ViolaColors.primary, size: 20),
              const SizedBox(width: ViolaSpace.s12),
              const Expanded(child: Text('Cash and bank balance', style: ViolaType.body14Semi)),
              const SizedBox(width: ViolaSpace.s12),
              Text(formatPkr(_cashbook?['closing_balance_paisa']), style: ViolaType.amount24()),
            ],
          ),
        ),
        const SizedBox(height: ViolaSpace.s12),
        if (entries.isEmpty)
          _empty(Icons.account_balance_wallet_outlined, 'No cash or bank activity yet',
              'Cash sales, bank settlements, expenses and supplier payments appear here.')
        else
          _tableCard(
            header: phone
                ? null
                : ViolaTableHeader(
                    children: [
                      Expanded(flex: 2, child: _hdr('Date')),
                      Expanded(flex: 5, child: _hdr('Account and description')),
                      Expanded(flex: 2, child: _hdr('Money in', right: true)),
                      Expanded(flex: 2, child: _hdr('Money out', right: true)),
                      Expanded(flex: 2, child: _hdr('Balance', right: true)),
                    ],
                  ),
            rows: [
              for (var i = 0; i < entries.length; i++)
                _row(phone ? _cashPhone(entries[i]) : _cashDesktop(entries[i]), last: i == entries.length - 1),
            ],
          ),
      ],
    );
  }

  Widget _cashDesktop(Map<String, dynamic> e) {
    final dr = toInt(e['debit_paisa']);
    final cr = toInt(e['credit_paisa']);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(flex: 2, child: Text(formatDay(e['entry_date']), style: ViolaType.body14)),
        Expanded(
          flex: 5,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(e['account_name'].toString(), style: ViolaType.body14Semi),
              Text('${e['description']}. ${e['voucher_number']}', style: ViolaType.caption12),
            ],
          ),
        ),
        Expanded(flex: 2, child: Text(dr > 0 ? formatPkr(dr) : '', textAlign: TextAlign.right, style: ViolaType.amount14(bold: false))),
        Expanded(flex: 2, child: Text(cr > 0 ? formatPkr(cr) : '', textAlign: TextAlign.right, style: ViolaType.amount14(bold: false))),
        Expanded(flex: 2, child: Text(formatPkr(e['running_balance_paisa']), textAlign: TextAlign.right, style: ViolaType.amount14())),
      ],
    );
  }

  Widget _cashPhone(Map<String, dynamic> e) {
    final dr = toInt(e['debit_paisa']);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(child: Text(e['account_name'].toString(), style: ViolaType.body14Bold)),
            const SizedBox(width: ViolaSpace.s8),
            Text(
              dr > 0 ? 'In ${formatPkr(dr)}' : 'Out ${formatPkr(e['credit_paisa'])}',
              style: ViolaType.amount14(),
            ),
          ],
        ),
        Text(e['description'].toString(), style: ViolaType.body14),
        Row(
          children: [
            Expanded(child: Text('${formatDay(e['entry_date'])}. ${e['voucher_number']}', style: ViolaType.caption12)),
            Text('Balance ${formatPkr(e['running_balance_paisa'])}', style: ViolaType.caption12),
          ],
        ),
      ],
    );
  }

  // ---------------------------------------------------------------- payables

  Widget _buildPayables(double gutter) {
    final buckets = (_aging?['buckets'] as Map<String, dynamic>?) ?? {};
    final invoices = (_aging?['invoices'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();
    final phone = isPhoneWidth(context);

    Widget line(String label, dynamic paisa, {bool strong = false}) => Padding(
          padding: const EdgeInsets.symmetric(vertical: ViolaSpace.s8),
          child: Row(
            children: [
              Expanded(child: Text(label, style: strong ? ViolaType.body14Bold : ViolaType.body14)),
              Text(formatPkr(paisa), style: strong ? ViolaType.amount16() : ViolaType.amount14(bold: false)),
            ],
          ),
        );

    return ListView(
      key: const PageStorageKey('acc-payables'),
      padding: _pad(gutter),
      children: [
        ViolaPanel(
          title: 'Owed to suppliers',
          child: Column(
            children: [
              line('Not yet due', buckets['current_paisa']),
              line('1 to 30 days overdue', buckets['days_1_30_paisa']),
              line('31 to 60 days overdue', buckets['days_31_60_paisa']),
              line('61 to 90 days overdue', buckets['days_61_90_paisa']),
              line('Over 90 days overdue', buckets['days_90_plus_paisa']),
              const Divider(),
              line('Total payable', buckets['total_payable_paisa'], strong: true),
            ],
          ),
        ),
        const SizedBox(height: ViolaSpace.s12),
        if (invoices.isEmpty)
          _empty(Icons.check_circle_outline, 'No unpaid supplier invoices', 'Every posted supplier invoice is settled.')
        else
          _tableCard(
            header: phone
                ? null
                : ViolaTableHeader(
                    children: [
                      Expanded(flex: 4, child: _hdr('Supplier and invoice')),
                      Expanded(flex: 2, child: _hdr('Due')),
                      Expanded(flex: 2, child: _hdr('Status')),
                      Expanded(flex: 2, child: _hdr('Balance', right: true)),
                    ],
                  ),
            rows: [
              for (var i = 0; i < invoices.length; i++) _row(_payableRow(invoices[i], phone), last: i == invoices.length - 1),
            ],
          ),
      ],
    );
  }

  Widget _payableRow(Map<String, dynamic> inv, bool phone) {
    final overdue = toInt(inv['days_overdue']);
    final status = overdue > 0 ? '$overdue day${overdue == 1 ? '' : 's'} overdue' : 'Not yet due';
    final title = '${inv['supplier_name']}';
    final sub = 'Invoice ${inv['invoice_number']}';
    if (phone) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(child: Text(title, style: ViolaType.body14Bold)),
              Text(formatPkr(inv['balance_paisa']), style: ViolaType.amount14()),
            ],
          ),
          Text(sub, style: ViolaType.body14),
          Text('Due ${formatDay(inv['due_date'])}. $status', style: ViolaType.caption12),
        ],
      );
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          flex: 4,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: ViolaType.body14Semi),
              Text(sub, style: ViolaType.caption12),
            ],
          ),
        ),
        Expanded(flex: 2, child: Text(formatDay(inv['due_date']), style: ViolaType.body14)),
        Expanded(
          flex: 2,
          child: Text(
            status,
            style: ViolaType.body14.copyWith(color: overdue > 0 ? ViolaColors.warning : ViolaColors.ink),
          ),
        ),
        Expanded(flex: 2, child: Text(formatPkr(inv['balance_paisa']), textAlign: TextAlign.right, style: ViolaType.amount14())),
      ],
    );
  }

  // ---------------------------------------------------------------- trial balance

  Widget _buildTrialBalance(double gutter) {
    final tb = _trialBalance ?? {};
    final rows = (tb['rows'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();
    final phone = isPhoneWidth(context);
    final balanced = tb['is_balanced'] == true;
    return ListView(
      key: const PageStorageKey('acc-trial'),
      padding: _pad(gutter),
      children: [
        ViolaPanel(
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(balanced ? 'Books are balanced' : 'Books are out of balance', style: ViolaType.body16Bold),
                    const SizedBox(height: ViolaSpace.s4),
                    Text(
                      'Total debits ${formatPkr(tb['total_debit_paisa'])}. Total credits ${formatPkr(tb['total_credit_paisa'])}.',
                      style: ViolaType.body14.copyWith(color: ViolaColors.muted),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: ViolaSpace.s12),
              StatusPill.fromStatus(balanced ? 'balanced' : 'failed'),
            ],
          ),
        ),
        const SizedBox(height: ViolaSpace.s12),
        const Text(
          'Checks that total debits and credits balance across every account.',
          style: ViolaType.caption12,
        ),
        const SizedBox(height: ViolaSpace.s12),
        if (rows.isEmpty)
          _empty(Icons.balance_outlined, 'No balances yet', 'Balances appear after the first entry is posted.')
        else
          _tableCard(
            header: phone
                ? null
                : ViolaTableHeader(
                    children: [
                      Expanded(flex: 4, child: _hdr('Account')),
                      Expanded(flex: 2, child: _hdr('Debit', right: true)),
                      Expanded(flex: 2, child: _hdr('Credit', right: true)),
                    ],
                  ),
            rows: [
              for (var i = 0; i < rows.length; i++)
                _row(
                  phone
                      ? Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('${rows[i]['code']}  ${rows[i]['name']}', style: ViolaType.body14Semi),
                            const SizedBox(height: ViolaSpace.s4),
                            Row(
                              children: [
                                if (toInt(rows[i]['balance_debit_paisa']) > 0)
                                  Expanded(
                                    child: Text(
                                      'Debit ${formatPkr(rows[i]['balance_debit_paisa'])}',
                                      style: ViolaType.amount14(bold: false),
                                    ),
                                  ),
                                if (toInt(rows[i]['balance_credit_paisa']) > 0)
                                  Expanded(
                                    child: Text(
                                      'Credit ${formatPkr(rows[i]['balance_credit_paisa'])}',
                                      textAlign: toInt(rows[i]['balance_debit_paisa']) > 0 ? TextAlign.right : TextAlign.left,
                                      style: ViolaType.amount14(bold: false),
                                    ),
                                  ),
                              ],
                            ),
                          ],
                        )
                      : Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                              flex: 4,
                              child: Text('${rows[i]['code']}  ${rows[i]['name']}', style: ViolaType.body14Semi),
                            ),
                            Expanded(
                              flex: 2,
                              child: Text(
                                toInt(rows[i]['balance_debit_paisa']) > 0 ? formatPkr(rows[i]['balance_debit_paisa']) : '',
                                textAlign: TextAlign.right,
                                style: ViolaType.amount14(bold: false),
                              ),
                            ),
                            Expanded(
                              flex: 2,
                              child: Text(
                                toInt(rows[i]['balance_credit_paisa']) > 0 ? formatPkr(rows[i]['balance_credit_paisa']) : '',
                                textAlign: TextAlign.right,
                                style: ViolaType.amount14(bold: false),
                              ),
                            ),
                          ],
                        ),
                  last: false,
                ),
              _row(
                phone
                    ? Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text('Total', style: ViolaType.body14Bold),
                          const SizedBox(height: ViolaSpace.s4),
                          Row(
                            children: [
                              Expanded(child: Text('Debit ${formatPkr(tb['total_debit_paisa'])}', style: ViolaType.amount14())),
                              Expanded(
                                child: Text(
                                  'Credit ${formatPkr(tb['total_credit_paisa'])}',
                                  textAlign: TextAlign.right,
                                  style: ViolaType.amount14(),
                                ),
                              ),
                            ],
                          ),
                        ],
                      )
                    : Row(
                        children: [
                          const Expanded(flex: 4, child: Text('Total', style: ViolaType.body14Bold)),
                          Expanded(flex: 2, child: Text(formatPkr(tb['total_debit_paisa']), textAlign: TextAlign.right, style: ViolaType.amount14())),
                          Expanded(flex: 2, child: Text(formatPkr(tb['total_credit_paisa']), textAlign: TextAlign.right, style: ViolaType.amount14())),
                        ],
                      ),
                last: true,
              ),
            ],
          ),
      ],
    );
  }

  // ---------------------------------------------------------------- chart of accounts

  Widget _buildCoa(double gutter) {
    final phone = isPhoneWidth(context);
    if (_accounts.isEmpty) {
      return Padding(
        padding: _pad(gutter),
        child: const EmptyStatePanel(
          icon: Icons.account_tree_outlined,
          title: 'No accounts set up',
          message: 'The chart of accounts lists every ledger account once it is created.',
        ),
      );
    }
    return ListView(
      key: const PageStorageKey('acc-coa'),
      padding: _pad(gutter),
      children: [
        _tableCard(
          header: phone
              ? null
              : ViolaTableHeader(
                  children: [
                    Expanded(flex: 4, child: _hdr('Account')),
                    Expanded(flex: 2, child: _hdr('Type')),
                    Expanded(flex: 2, child: _hdr('Total debits', right: true)),
                    Expanded(flex: 2, child: _hdr('Total credits', right: true)),
                  ],
                ),
          rows: [
            for (var i = 0; i < _accounts.length; i++)
              _row(
                phone ? _coaPhone(_accounts[i]) : _coaDesktop(_accounts[i]),
                last: i == _accounts.length - 1,
              ),
          ],
        ),
      ],
    );
  }

  String _accountTypeLabel(Map<String, dynamic> a) {
    final inactive = a['is_active'] == false ? ' (inactive)' : '';
    return '${prettyCode(a['account_type'])}$inactive';
  }

  Widget _coaDesktop(Map<String, dynamic> a) => Row(
        children: [
          Expanded(flex: 4, child: Text('${a['code']}  ${a['name']}', style: ViolaType.body14Semi)),
          Expanded(flex: 2, child: Text(_accountTypeLabel(a), style: ViolaType.body14)),
          Expanded(flex: 2, child: Text(formatPkr(a['total_debit_paisa']), textAlign: TextAlign.right, style: ViolaType.amount14(bold: false))),
          Expanded(flex: 2, child: Text(formatPkr(a['total_credit_paisa']), textAlign: TextAlign.right, style: ViolaType.amount14(bold: false))),
        ],
      );

  Widget _coaPhone(Map<String, dynamic> a) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('${a['code']}  ${a['name']}', style: ViolaType.body14Bold),
          Text(_accountTypeLabel(a), style: ViolaType.caption12),
          const SizedBox(height: ViolaSpace.s4),
          Row(
            children: [
              Expanded(child: Text('Debits ${formatPkr(a['total_debit_paisa'])}', style: ViolaType.amount14(bold: false))),
              Text('Credits ${formatPkr(a['total_credit_paisa'])}', style: ViolaType.amount14(bold: false)),
            ],
          ),
        ],
      );
}

// -------------------------------------------------------------------- dialogs

class _ExpenseDialog extends StatefulWidget {
  final ViolaAppState state;
  final List<Map<String, dynamic>> expenseAccounts;
  final List<Map<String, dynamic>> paymentAccounts;
  const _ExpenseDialog({required this.state, required this.expenseAccounts, required this.paymentAccounts});

  @override
  State<_ExpenseDialog> createState() => _ExpenseDialogState();
}

class _ExpenseDialogState extends State<_ExpenseDialog> {
  late int _expId;
  late int _payId;
  late String _date;
  final _payee = TextEditingController();
  final _desc = TextEditingController();
  final _amount = TextEditingController();
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _expId = toInt(widget.expenseAccounts.first['id']);
    _payId = toInt(widget.paymentAccounts.first['id']);
    _date = todayPkt();
  }

  @override
  void dispose() {
    _payee.dispose();
    _desc.dispose();
    _amount.dispose();
    super.dispose();
  }

  Future<void> _pickDate() async {
    final current = DateTime.tryParse(_date) ?? DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: current,
      firstDate: DateTime(2020),
      lastDate: DateTime.now().add(const Duration(days: 1)),
    );
    if (picked != null) {
      setState(() {
        _date = '${picked.year.toString().padLeft(4, '0')}-${picked.month.toString().padLeft(2, '0')}-${picked.day.toString().padLeft(2, '0')}';
      });
    }
  }

  Future<void> _save() async {
    int paisa;
    try {
      paisa = Money.parse(_amount.text.trim().isEmpty ? '0' : _amount.text.trim()).paisa;
    } catch (_) {
      setState(() => _error = 'Enter a valid amount in PKR, for example 1500 or 1500.50.');
      return;
    }
    if (paisa <= 0) {
      setState(() => _error = 'Enter an amount greater than 0.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.state.api.post('/api/accounting/expenses', {
        'branch_id': widget.state.activeBranchId,
        'expense_date': _date,
        'expense_account_id': _expId,
        'payment_account_id': _payId,
        'amount_paisa': paisa,
        'payee': _payee.text.trim(),
        'description': _desc.text.trim().isEmpty ? 'Operating expense' : _desc.text.trim(),
      });
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = 'Could not record the expense. $e';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Record expense'),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              DropdownButtonFormField<int>(
                initialValue: _expId,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'What was it for?'),
                items: [
                  for (final a in widget.expenseAccounts)
                    DropdownMenuItem(value: toInt(a['id']), child: Text('${a['code']}  ${a['name']}', overflow: TextOverflow.ellipsis)),
                ],
                onChanged: _saving ? null : (v) => setState(() => _expId = v ?? _expId),
              ),
              const SizedBox(height: ViolaSpace.s12),
              DropdownButtonFormField<int>(
                initialValue: _payId,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Paid from'),
                items: [
                  for (final a in widget.paymentAccounts)
                    DropdownMenuItem(value: toInt(a['id']), child: Text('${a['code']}  ${a['name']}', overflow: TextOverflow.ellipsis)),
                ],
                onChanged: _saving ? null : (v) => setState(() => _payId = v ?? _payId),
              ),
              const SizedBox(height: ViolaSpace.s12),
              InkWell(
                onTap: _saving ? null : _pickDate,
                borderRadius: BorderRadius.circular(ViolaRadius.md),
                child: InputDecorator(
                  decoration: const InputDecoration(
                    labelText: 'Date',
                    suffixIcon: Icon(Icons.calendar_today_outlined, size: 18),
                  ),
                  child: Text(formatDay(_date), style: ViolaType.body14),
                ),
              ),
              const SizedBox(height: ViolaSpace.s12),
              TextField(
                controller: _payee,
                enabled: !_saving,
                decoration: const InputDecoration(labelText: 'Paid to', hintText: 'For example PESCO or landlord'),
              ),
              const SizedBox(height: ViolaSpace.s12),
              TextField(controller: _desc, enabled: !_saving, decoration: const InputDecoration(labelText: 'Description')),
              const SizedBox(height: ViolaSpace.s12),
              TextField(
                controller: _amount,
                enabled: !_saving,
                autofocus: true,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                textInputAction: TextInputAction.done,
                onSubmitted: (_) => _save(),
                decoration: const InputDecoration(labelText: 'Amount (PKR)'),
              ),
              if (_error != null) ...[
                const SizedBox(height: ViolaSpace.s12),
                Text(_error!, style: ViolaType.body14Semi.copyWith(color: ViolaColors.danger)),
              ],
            ],
          ),
        ),
      ),
      actions: [
        OutlinedButton(onPressed: _saving ? null : () => Navigator.pop(context, false), child: const Text('Cancel')),
        ElevatedButton(
          onPressed: _saving ? null : _save,
          child: _saving
              ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
              : const Text('Record expense'),
        ),
      ],
    );
  }
}

class _ReverseDialog extends StatefulWidget {
  final ViolaAppState state;
  final Map<String, dynamic> entry;
  const _ReverseDialog({required this.state, required this.entry});

  @override
  State<_ReverseDialog> createState() => _ReverseDialogState();
}

class _ReverseDialogState extends State<_ReverseDialog> {
  final _reason = TextEditingController();
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _reason.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_reason.text.trim().isEmpty) {
      setState(() => _error = 'Enter a reason for the reversal.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.state.api.post('/api/accounting/journals/${widget.entry['id']}/reverse', {
        'reason': _reason.text.trim(),
      });
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = 'Could not post the reversal. ${friendlyError(e)}';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text('Reverse ${widget.entry['voucher_number']}'),
      content: SizedBox(
        width: 400,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                'This posts a mirror entry that cancels the original. The original stays in the ledger for the audit trail.',
                style: ViolaType.body14,
              ),
              const SizedBox(height: ViolaSpace.s12),
              TextField(
                controller: _reason,
                autofocus: true,
                enabled: !_saving,
                textInputAction: TextInputAction.done,
                onSubmitted: (_) => _save(),
                decoration: const InputDecoration(labelText: 'Reason for reversal'),
              ),
              if (_error != null) ...[
                const SizedBox(height: ViolaSpace.s12),
                Text(_error!, style: ViolaType.body14Semi.copyWith(color: ViolaColors.danger)),
              ],
            ],
          ),
        ),
      ),
      actions: [
        OutlinedButton(onPressed: _saving ? null : () => Navigator.pop(context, false), child: const Text('Cancel')),
        ElevatedButton(
          onPressed: _saving ? null : _save,
          child: _saving
              ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
              : const Text('Post reversal'),
        ),
      ],
    );
  }
}
