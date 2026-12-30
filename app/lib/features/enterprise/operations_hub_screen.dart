import 'dart:async';
import 'package:flutter/material.dart';
import 'package:viola_shared/viola_shared.dart';
import '../../core/format/labels.dart';
import '../../core/security/security_capture.dart';
import '../../core/state/app_state.dart';
import '../../core/theme/viola_theme.dart';
import '../../core/widgets/common_widgets.dart';
import '../../core/widgets/period_comparison_panel.dart';
import '../pos/pos_dialogs.dart' show InlineError, OptionChip;

/// Unified Enterprise Operations Hub:
/// 1. Day-vs-Day & Month-vs-Month Comparison (Sales, P&L / Munafa, Waste, KPRA, Items)
/// 2. Daily Transaction & Average Summary + Table / Server / Guest (Pax) Summary
/// 3. Sales & Item Demand Forecasting (7d / 30d)
/// 4. Safe Account, Live Petty Cash ("Patty Chat"), & Cash/CC/SadaPay Plus/Minus Ledger
class OperationsHubScreen extends StatefulWidget {
  final ViolaAppState state;
  const OperationsHubScreen({super.key, required this.state});

  @override
  State<OperationsHubScreen> createState() => _OperationsHubScreenState();
}

class _OperationsHubScreenState extends State<OperationsHubScreen> {
  String _tab = 'compare';
  bool _loading = false;
  String? _error;

  Map<String, dynamic> _dailySummary = {};
  Map<String, dynamic> _tableServer = {};
  Map<String, dynamic> _forecast = {};
  Map<String, dynamic> _safe = {};
  Map<String, dynamic> _pettyCash = {};
  Map<String, dynamic> _plusMinus = {};

  @override
  void initState() {
    super.initState();
    _lastTick = widget.state.realtimeTick;
    _lastBranchId = widget.state.activeBranchId;
    _loadData();
    widget.state.addListener(_onStateTick);
  }

  int _lastTick = -1;
  int _lastBranchId = -1;
  Timer? _tickDebounce;

  void _onStateTick() {
    if (!mounted) return;
    if (widget.state.activeBranchId != _lastBranchId) {
      _lastBranchId = widget.state.activeBranchId;
      _lastTick = widget.state.realtimeTick;
      _tickDebounce?.cancel();
      _loadData();
      return;
    }
    if (widget.state.realtimeTick != _lastTick) {
      _lastTick = widget.state.realtimeTick;
      _tickDebounce?.cancel();
      _tickDebounce = Timer(const Duration(milliseconds: 1200), () {
        if (mounted) _loadData(silent: true);
      });
    }
  }

  @override
  void dispose() {
    _tickDebounce?.cancel();
    widget.state.removeListener(_onStateTick);
    super.dispose();
  }

  Future<void> _loadData({bool silent = false}) async {
    if (!silent) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final bid = widget.state.activeBranchId;
      final today = todayPkt();
      final d30 = shiftDay(today, -29);
      final futures = <Future<Map<String, dynamic>>>[
        widget.state.api.get('/api/reports/daily-summary?from_date=$d30&to_date=$today&branch_id=$bid'),
        widget.state.api.get('/api/reports/table-server-summary?from_date=$d30&to_date=$today&branch_id=$bid'),
        widget.state.api.get('/api/reports/forecast?branch_id=$bid'),
        if (widget.state.hasPerm(Permissions.accountingView))
          widget.state.api.get('/api/safe?branch_id=$bid')
        else
          Future.value({}),
        widget.state.api.get('/api/petty-cash?branch_id=$bid'),
        if (widget.state.hasPerm(Permissions.accountingView))
          widget.state.api.get('/api/accounting/channel-plus-minus?from_date=$d30&to_date=$today&branch_id=$bid')
        else
          Future.value({}),
      ];
      final res = await Future.wait(futures);
      if (mounted) {
        setState(() {
          _dailySummary = res[0];
          _tableServer = res[1];
          _forecast = res[2];
          _safe = res[3];
          _pettyCash = res[4];
          _plusMinus = res[5];
          _loading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = friendlyError(e);
          _loading = false;
        });
      }
    }
  }

  Future<void> _openTakePettyCashDialog() async {
    final whoCtrl = TextEditingController(text: (widget.state.currentUser?['full_name'] ?? '').toString());
    final purposeCtrl = TextEditingController();
    final amtCtrl = TextEditingController();
    String? err;
    final ok = await showDialog<bool>(
      context: context,
      builder: (dCtx) => StatefulBuilder(
        builder: (dCtx, setM) => AlertDialog(
          title: const Text('Log Live Petty Cash Taken (Visible to All)'),
          content: SizedBox(
            width: 420,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  'Log cash BEFORE leaving the till. This updates live for Owner & Manager immediately; enter the actual bill after returning.',
                  style: ViolaType.caption12,
                ),
                const SizedBox(height: 12),
                TextField(controller: whoCtrl, decoration: const InputDecoration(labelText: 'Taken by (Name)')),
                const SizedBox(height: 8),
                TextField(controller: purposeCtrl, decoration: const InputDecoration(labelText: 'Purpose (e.g. Fresh milk & ice)')),
                const SizedBox(height: 8),
                TextField(
                  controller: amtCtrl,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: 'Cash Taken (PKR)', prefixText: 'PKR '),
                ),
                if (err != null) ...[const SizedBox(height: 8), InlineError(err!)],
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dCtx, false), child: const Text('Cancel')),
            ElevatedButton(
              onPressed: () async {
                final amt = double.tryParse(amtCtrl.text.trim()) ?? 0;
                if (whoCtrl.text.trim().isEmpty || purposeCtrl.text.trim().isEmpty || amt <= 0) {
                  setM(() => err = 'Fill in name, purpose, and amount > 0.');
                  return;
                }
                try {
                  await widget.state.api.post('/api/petty-cash', {
                    'branch_id': widget.state.activeBranchId,
                    'taken_by_name': whoCtrl.text.trim(),
                    'purpose': purposeCtrl.text.trim(),
                    'cash_taken_paisa': (amt * 100).round(),
                  });
                  if (dCtx.mounted) Navigator.pop(dCtx, true);
                } catch (e) {
                  setM(() => err = friendlyError(e));
                }
              },
              child: const Text('Broadcast Live Cash Taken'),
            ),
          ],
        ),
      ),
    );
    whoCtrl.dispose();
    purposeCtrl.dispose();
    amtCtrl.dispose();
    if (ok == true) {
      if (mounted) showToast(context, 'Live petty cash recorded and broadcasted!');
      await _loadData();
    }
  }

  Future<void> _settlePettyCashDialog(Map<String, dynamic> adv) async {
    final spentCtrl = TextEditingController(text: (toInt(adv['cash_taken_paisa']) / 100).toStringAsFixed(0));
    final noteCtrl = TextEditingController();
    String? err;
    final ok = await showDialog<bool>(
      context: context,
      builder: (dCtx) => StatefulBuilder(
        builder: (dCtx, setM) => AlertDialog(
          title: Text('Settle ${adv['advance_number']}'),
          content: SizedBox(
            width: 400,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text('Taken: ${formatPkr(adv['cash_taken_paisa'])} by ${adv['taken_by_name']}', style: ViolaType.body14Bold),
                Text('Purpose: ${adv['purpose']}', style: ViolaType.caption12),
                const SizedBox(height: 12),
                TextField(
                  controller: spentCtrl,
                  keyboardType: TextInputType.number,
                  decoration: const InputDecoration(labelText: 'Actual Bill Spent (PKR)', prefixText: 'PKR '),
                ),
                const SizedBox(height: 8),
                TextField(controller: noteCtrl, decoration: const InputDecoration(labelText: 'Receipt / Return Note')),
                if (err != null) ...[const SizedBox(height: 8), InlineError(err!)],
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dCtx, false), child: const Text('Cancel')),
            ElevatedButton(
              onPressed: () async {
                final spent = double.tryParse(spentCtrl.text.trim()) ?? -1;
                if (spent < 0) {
                  setM(() => err = 'Enter valid actual bill spent.');
                  return;
                }
                try {
                  await widget.state.api.post('/api/petty-cash/${adv['id']}/settle', {
                    'actual_spent_paisa': (spent * 100).round(),
                    'receipt_note': noteCtrl.text.trim(),
                  });
                  if (dCtx.mounted) Navigator.pop(dCtx, true);
                } catch (e) {
                  setM(() => err = friendlyError(e));
                }
              },
              child: const Text('Settle & Update Live Ledger'),
            ),
          ],
        ),
      ),
    );
    spentCtrl.dispose();
    noteCtrl.dispose();
    if (ok == true) {
      if (mounted) showToast(context, 'Petty cash settled & expense posted!');
      await _loadData();
    }
  }

  Future<void> _openSafeTxDialog() async {
    var txType = 'deposit_from_till';
    final amtCtrl = TextEditingController();
    final reasonCtrl = TextEditingController();
    final pinCtrl = TextEditingController();
    String? err;
    final ok = await showDialog<bool>(
      context: context,
      builder: (dCtx) => StatefulBuilder(
        builder: (dCtx, setM) {
          final isOut = txType == 'owner_withdrawal' || txType == 'bank_deposit' || txType == 'expense_payout';
          final needsPin = isOut && !widget.state.hasPerm(Permissions.safeManage);
          return AlertDialog(
            title: const Text('Record Safe Account Transaction'),
            content: SizedBox(
              width: 420,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  DropdownButtonFormField<String>(
                    initialValue: txType,
                    decoration: const InputDecoration(labelText: 'Transaction Type'),
                    items: const [
                      DropdownMenuItem(value: 'deposit_from_till', child: Text('Deposit from Till -> Safe (+)')),
                      DropdownMenuItem(value: 'owner_deposit', child: Text('Owner Deposit -> Safe (+)')),
                      DropdownMenuItem(value: 'bank_deposit', child: Text('Safe -> Bank Deposit (-)')),
                      DropdownMenuItem(value: 'owner_withdrawal', child: Text('Owner Withdrawal from Safe (-)')),
                      DropdownMenuItem(value: 'expense_payout', child: Text('Safe Expense Payout (-)')),
                    ],
                    onChanged: (v) => setM(() => txType = v ?? 'deposit_from_till'),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: amtCtrl,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(labelText: 'Amount (PKR)', prefixText: 'PKR '),
                  ),
                  const SizedBox(height: 8),
                  TextField(controller: reasonCtrl, decoration: const InputDecoration(labelText: 'Reason (Required)')),
                  if (needsPin) ...[
                    const SizedBox(height: 8),
                    TextField(
                      controller: pinCtrl,
                      obscureText: true,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(labelText: 'Owner Security PIN (Required for Withdrawal)'),
                    ),
                  ],
                  if (err != null) ...[const SizedBox(height: 8), InlineError(err!)],
                ],
              ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(dCtx, false), child: const Text('Cancel')),
              ElevatedButton(
                onPressed: () async {
                  final amt = double.tryParse(amtCtrl.text.trim()) ?? 0;
                  if (amt <= 0 || reasonCtrl.text.trim().isEmpty) {
                    setM(() => err = 'Enter amount > 0 and a reason.');
                    return;
                  }
                  try {
                    await widget.state.api.post('/api/safe/transactions', {
                      'branch_id': widget.state.activeBranchId,
                      'tx_type': txType,
                      'amount_paisa': (amt * 100).round(),
                      'reason': reasonCtrl.text.trim(),
                      if (pinCtrl.text.trim().isNotEmpty) 'owner_pin': pinCtrl.text.trim(),
                    });
                    if (dCtx.mounted) Navigator.pop(dCtx, true);
                  } catch (e) {
                    if (needsPin) {
                      await SecurityCaptureService.instance.captureAndReport(
                        state: widget.state,
                        incidentType: 'safe_access_attempt',
                        severity: 'critical',
                        title: 'Unauthorized Safe Withdrawal Attempt',
                        description: 'Failed Safe withdrawal ($txType) of PKR $amt: $e',
                        amountPaisa: (amt * 100).round(),
                      );
                    }
                    setM(() => err = friendlyError(e));
                  }
                },
                child: const Text('Record'),
              ),
            ],
          );
        },
      ),
    );
    amtCtrl.dispose();
    reasonCtrl.dispose();
    pinCtrl.dispose();
    if (ok == true) {
      if (mounted) showToast(context, 'Safe transaction posted!');
      await _loadData();
    }
  }

  @override
  Widget build(BuildContext context) {
    final gutter = pageGutter(context);
    final pendingPc = toInt(_pettyCash['pending_count']);

    return Scaffold(
      backgroundColor: ViolaColors.canvas,
      body: RefreshIndicator(
        onRefresh: _loadData,
        child: ListView(
          padding: EdgeInsets.all(gutter),
          children: [
            PageHeader(
              title: 'Compare, Forecast & Safe / Petty Cash',
              subtitle: 'Day/Month comparisons across everything, Daily Avg summaries, Forecasting, Safe Vault & Live Petty Cash',
              actions: [
                IconButton(onPressed: _loadData, icon: const Icon(Icons.refresh)),
              ],
            ),
            const SizedBox(height: ViolaSpace.s12),
            Wrap(
              spacing: ViolaSpace.s8,
              runSpacing: ViolaSpace.s8,
              children: [
                OptionChip(label: 'Day & Month Compare', selected: _tab == 'compare', onTap: () => setState(() => _tab = 'compare')),
                OptionChip(label: 'Daily & Avg Summary', selected: _tab == 'daily', onTap: () => setState(() => _tab = 'daily')),
                OptionChip(label: 'Forecasting', selected: _tab == 'forecast', onTap: () => setState(() => _tab = 'forecast')),
                OptionChip(
                  label: 'Safe, Live Petty Cash & +/-${pendingPc > 0 ? ' ($pendingPc live)' : ''}',
                  selected: _tab == 'safe',
                  onTap: () => setState(() => _tab = 'safe'),
                ),
              ],
            ),
            const SizedBox(height: ViolaSpace.s16),
            if (_error != null) InlineError(_error!),
            if (_tab == 'compare')
              PeriodComparisonPanel(state: widget.state, focusSection: 'all')
            else if (_loading)
              const Center(child: Padding(padding: EdgeInsets.all(40), child: CircularProgressIndicator()))
            else if (_tab == 'daily')
              _buildDailyTab()
            else if (_tab == 'forecast')
              _buildForecastTab()
            else
              _buildSafeAndPettyCashTab(),
          ],
        ),
      ),
    );
  }

  Widget _buildDailyTab() {
    final avg = (_dailySummary['averages'] as Map<String, dynamic>?) ?? {};
    final days = (_dailySummary['days'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();
    final byServer = (_tableServer['by_server'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();
    final byTable = (_tableServer['by_table'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ViolaCard(
          title: 'Daily Average Summary (Last 30 Days)',
          child: Wrap(
            spacing: ViolaSpace.s16,
            runSpacing: ViolaSpace.s12,
            children: [
              _miniKpi('Avg Daily Sales', formatPkr(avg['avg_daily_sales_paisa'])),
              _miniKpi('Avg Daily Bills', '${avg['avg_daily_bills'] ?? 0}'),
              _miniKpi('Average Bill (AOV)', formatPkr(avg['avg_bill_value_paisa'])),
              _miniKpi('Average per Guest', formatPkr(avg['avg_per_guest_paisa'])),
              _miniKpi('Total Guests (Pax)', '${toInt(avg['total_guests'])}'),
            ],
          ),
        ),
        const SizedBox(height: ViolaSpace.s16),
        ViolaCard(
          title: 'Daily Transaction Summary (Cash / CC / SadaPay)',
          child: days.isEmpty
              ? const Text('No completed transactions in this range.')
              : SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: DataTable(
                    columns: const [
                      DataColumn(label: Text('Date (PKT)')),
                      DataColumn(label: Text('Bills'), numeric: true),
                      DataColumn(label: Text('Guests'), numeric: true),
                      DataColumn(label: Text('Net Sales'), numeric: true),
                      DataColumn(label: Text('Avg Bill'), numeric: true),
                      DataColumn(label: Text('Cash'), numeric: true),
                      DataColumn(label: Text('Card (CC)'), numeric: true),
                      DataColumn(label: Text('SadaPay'), numeric: true),
                      DataColumn(label: Text('vs Avg'), numeric: true),
                    ],
                    rows: days.map((d) {
                      final vs = toDouble(d['vs_daily_avg_percent']);
                      return DataRow(cells: [
                        DataCell(Text(formatDay(d['business_date']))),
                        DataCell(Text('${toInt(d['bills'])}')),
                        DataCell(Text('${toInt(d['guests'])}')),
                        DataCell(Text(formatPkr(d['net_sales_paisa']), style: ViolaType.amount14())),
                        DataCell(Text(formatPkr(d['average_bill_paisa']))),
                        DataCell(Text(formatPkr(d['cash_paisa']))),
                        DataCell(Text(formatPkr(d['card_paisa']))),
                        DataCell(Text(formatPkr(d['sadapay_paisa']))),
                        DataCell(Text(
                          '${vs >= 0 ? '+' : ''}${vs.toStringAsFixed(1)}%',
                          style: ViolaType.caption12Semi.copyWith(color: vs >= 0 ? ViolaColors.success : ViolaColors.danger),
                        )),
                      ]);
                    }).toList(),
                  ),
                ),
        ),
        const SizedBox(height: ViolaSpace.s16),
        ViolaCard(
          title: 'Server & Table Punch Summary',
          subtitle: 'Tracked from Table No, Server No & Guest Count punched on every order',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text('By Server / Waiter', style: ViolaType.body14Bold),
              const SizedBox(height: 6),
              for (final s in byServer)
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text((s['server_label'] ?? 'Counter').toString(), style: ViolaType.body14Semi),
                  subtitle: Text('${toInt(s['orders_count'])} orders • ${toInt(s['guests_served'])} guests • Avg/guest: ${formatPkr(s['avg_per_guest_paisa'])}'),
                  trailing: Text(formatPkr(s['net_sales_paisa']), style: ViolaType.amount14()),
                ),
              const Divider(),
              const Text('By Table', style: ViolaType.body14Bold),
              const SizedBox(height: 6),
              for (final t in byTable.take(15))
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text('${t['table_label']} (${t['floor_area']})', style: ViolaType.body14Semi),
                  subtitle: Text('${toInt(t['orders_count'])} orders • ${toInt(t['guests_served'])} guests • Avg bill: ${formatPkr(t['avg_bill_paisa'])}'),
                  trailing: Text(formatPkr(t['net_sales_paisa']), style: ViolaType.amount14()),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildForecastTab() {
    final next7 = (_forecast['next_7_days'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();
    final items = (_forecast['item_demand_forecast'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();
    final trend = toDouble(_forecast['growth_trend_percent']);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ViolaCard(
          title: 'Sales Forecast (Next 7 & 30 Days)',
          subtitle: 'Weekday-weighted projection with recent momentum (${trend >= 0 ? '+' : ''}${trend.toStringAsFixed(1)}%)',
          child: Wrap(
            spacing: ViolaSpace.s16,
            runSpacing: ViolaSpace.s12,
            children: [
              _miniKpi('7-Day Projected Sales', formatPkr(_forecast['forecast_7d_sales_paisa'])),
              _miniKpi('30-Day Projected Sales', formatPkr(_forecast['forecast_30d_sales_paisa'])),
              _miniKpi('Historical Daily Avg', formatPkr(_forecast['avg_daily_sales_paisa'])),
              _miniKpi('Momentum Trend', '${trend >= 0 ? '+' : ''}${trend.toStringAsFixed(1)}%'),
            ],
          ),
        ),
        const SizedBox(height: ViolaSpace.s16),
        ViolaCard(
          title: 'Next 7 Days Day-by-Day Projection',
          child: Column(
            children: [
              for (final d in next7)
                ListTile(
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text('${d['weekday']} • ${formatDay(d['date'])}', style: ViolaType.body14Semi),
                  subtitle: Text('Projected ~${toInt(d['projected_bills'])} bills'),
                  trailing: Text(formatPkr(d['projected_sales_paisa']), style: ViolaType.amount14()),
                ),
            ],
          ),
        ),
        const SizedBox(height: ViolaSpace.s16),
        ViolaCard(
          title: 'Item Demand Forecast',
          child: items.isEmpty
              ? const Text('Need sales history to forecast item demand.')
              : SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: DataTable(
                    columns: const [
                      DataColumn(label: Text('Menu Item')),
                      DataColumn(label: Text('Daily Avg'), numeric: true),
                      DataColumn(label: Text('Next 7d Qty'), numeric: true),
                      DataColumn(label: Text('Next 30d Qty'), numeric: true),
                    ],
                    rows: items.take(15).map((i) => DataRow(cells: [
                      DataCell(Text((i['item_name'] ?? '').toString())),
                      DataCell(Text('${i['daily_avg_qty']}')),
                      DataCell(Text('${toInt(i['forecast_7d_qty'])}')),
                      DataCell(Text('${toInt(i['forecast_30d_qty'])}')),
                    ])).toList(),
                  ),
                ),
        ),
      ],
    );
  }

  Widget _buildSafeAndPettyCashTab() {
    final advances = (_pettyCash['advances'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();
    final safeTxs = (_safe['transactions'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();
    final channels = (_plusMinus['channels'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Live Petty Cash ("Patty Chat" replacement)
        ViolaCard(
          title: 'Live Petty Cash Tracker (Real-Time "Patty Chat")',
          subtitle: 'Staff log cash taken immediately BEFORE leaving; everyone sees pending cash out in real time until settled',
          trailing: ElevatedButton.icon(
            onPressed: _openTakePettyCashDialog,
            icon: const Icon(Icons.add_circle_outline, size: 18),
            label: const Text('Log Cash Taken'),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                spacing: ViolaSpace.s16,
                runSpacing: ViolaSpace.s8,
                children: [
                  _miniKpi('Pending Cash Out (Unsettled)', formatPkr(_pettyCash['pending_cash_out_paisa'])),
                  _miniKpi('Pending Advances', '${toInt(_pettyCash['pending_count'])}'),
                  _miniKpi('Total Settled Spent', formatPkr(_pettyCash['settled_spent_paisa'])),
                ],
              ),
              const SizedBox(height: ViolaSpace.s12),
              if (advances.isEmpty)
                const Text('No petty cash advances logged yet.')
              else
                for (final a in advances.take(20))
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(
                      a['status'] == 'pending_settlement' ? Icons.pending_actions : Icons.check_circle_outline,
                      color: a['status'] == 'pending_settlement' ? ViolaColors.warning : ViolaColors.success,
                    ),
                    title: Text('${a['taken_by_name']} — ${a['purpose']}', style: ViolaType.body14Bold),
                    subtitle: Text(
                      '${a['advance_number']} • Taken: ${formatPkr(a['cash_taken_paisa'])} • ${formatDateTimePkt(a['taken_at'])}'
                      '${a['status'] == 'settled' ? ' • Spent: ${formatPkr(a['actual_spent_paisa'])} • Change returned: ${formatPkr(a['change_returned_paisa'])}' : ' • LIVE PENDING'}',
                    ),
                    trailing: a['status'] == 'pending_settlement'
                        ? ElevatedButton(
                            onPressed: () => _settlePettyCashDialog(a),
                            child: const Text('Settle Bill'),
                          )
                        : StatusPill.fromStatus('settled'),
                  ),
            ],
          ),
        ),
        const SizedBox(height: ViolaSpace.s16),
        // Safe Account
        if (widget.state.hasPerm(Permissions.accountingView)) ...[
          ViolaCard(
            title: 'Safe Account (Vault)',
            subtitle: 'Running vault balance — withdrawals require Owner authorization PIN',
            trailing: ElevatedButton.icon(
              onPressed: _openSafeTxDialog,
              icon: const Icon(Icons.account_balance_wallet_outlined, size: 18),
              label: const Text('Safe Entry'),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Wrap(
                  spacing: ViolaSpace.s16,
                  runSpacing: ViolaSpace.s8,
                  children: [
                    _miniKpi('Safe Balance', formatPkr(_safe['safe_balance_paisa'])),
                    _miniKpi('Total In (+)', formatPkr(_safe['total_in_paisa'])),
                    _miniKpi('Total Out (-)', formatPkr(_safe['total_out_paisa'])),
                  ],
                ),
                const SizedBox(height: ViolaSpace.s12),
                for (final tx in safeTxs.take(15))
                  ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: Text('${prettyCode(tx['tx_type'])} • ${tx['tx_number']}', style: ViolaType.body14Semi),
                    subtitle: Text('${tx['reason']} • by ${tx['actor_name']} • ${formatDateTimePkt(tx['created_at'])}'),
                    trailing: Text(formatPkr(tx['amount_paisa']), style: ViolaType.amount14()),
                  ),
              ],
            ),
          ),
          const SizedBox(height: ViolaSpace.s16),
          // Cash / CC / SadaPay Plus (+) and Minus (-) Breakdown
          ViolaCard(
            title: 'Cash, Credit Card (CC) & SadaPay — Plus (+) & Minus (−) Ledger',
            subtitle: 'Last 30 days transparent inflows (+) vs refunds/expenses/cash-out (−)',
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: DataTable(
                columns: const [
                  DataColumn(label: Text('Channel')),
                  DataColumn(label: Text('Tx'), numeric: true),
                  DataColumn(label: Text('Plus (+)'), numeric: true),
                  DataColumn(label: Text('Refunds (−)'), numeric: true),
                  DataColumn(label: Text('Expenses/Out (−)'), numeric: true),
                  DataColumn(label: Text('Net Balance'), numeric: true),
                ],
                rows: channels.map((c) {
                  final outMinus = toInt(c['expenses_minus_paisa']) + toInt(c['cash_out_minus_paisa']);
                  return DataRow(cells: [
                    DataCell(Text((c['label'] ?? '').toString(), style: ViolaType.body14Bold)),
                    DataCell(Text('${toInt(c['tx_count'])}')),
                    DataCell(Text('+${formatPkr(c['total_plus_paisa'])}', style: ViolaType.amount14(color: ViolaColors.success))),
                    DataCell(Text('-${formatPkr(c['refunds_minus_paisa'])}', style: ViolaType.amount14(color: ViolaColors.danger))),
                    DataCell(Text('-${formatPkr(outMinus)}', style: ViolaType.amount14(color: ViolaColors.warning))),
                    DataCell(Text(formatPkr(c['net_paisa']), style: ViolaType.amount14())),
                  ]);
                }).toList(),
              ),
            ),
          ),
        ],
      ],
    );
  }

  Widget _miniKpi(String label, String value) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: ViolaColors.surfaceSubtle,
        borderRadius: BorderRadius.circular(ViolaRadius.sm),
        border: Border.all(color: ViolaColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: ViolaType.caption12),
          const SizedBox(height: 2),
          Text(value, style: ViolaType.amount16()),
        ],
      ),
    );
  }
}
