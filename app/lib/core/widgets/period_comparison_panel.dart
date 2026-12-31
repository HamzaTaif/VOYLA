import 'package:flutter/material.dart';
import '../format/labels.dart';
import '../state/app_state.dart';
import '../theme/viola_theme.dart';
import 'common_widgets.dart';

/// Reusable Day-vs-Day & Month-vs-Month Comparison widget embedded across Overview,
/// Reports, Accounting (P&L), Wastage, and the dedicated Compare & Forecast hub.
class PeriodComparisonPanel extends StatefulWidget {
  final ViolaAppState state;
  final String focusSection; // 'all' | 'sales' | 'pnl' | 'waste' | 'kpra'
  final bool compact;

  const PeriodComparisonPanel({
    super.key,
    required this.state,
    this.focusSection = 'all',
    this.compact = false,
  });

  @override
  State<PeriodComparisonPanel> createState() => _PeriodComparisonPanelState();
}

class _PeriodComparisonPanelState extends State<PeriodComparisonPanel> {
  String _preset = 'month_vs_month'; // day_vs_day | month_vs_month | week_vs_week | custom
  late String _aFrom;
  late String _aTo;
  late String _bFrom;
  late String _bTo;
  bool _loading = true;
  String? _error;
  Map<String, dynamic>? _data;

  @override
  void initState() {
    super.initState();
    _applyPreset('month_vs_month', load: false);
    _load();
  }

  void _applyPreset(String preset, {bool load = true}) {
    final today = todayPkt();
    final parts = today.split('-').map(int.parse).toList();
    final now = DateTime.utc(parts[0], parts[1], parts[2]);

    String fmt(DateTime d) =>
        '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

    if (preset == 'day_vs_day') {
      _aFrom = today;
      _aTo = today;
      final yest = now.subtract(const Duration(days: 1));
      _bFrom = fmt(yest);
      _bTo = fmt(yest);
    } else if (preset == 'week_vs_week') {
      _aFrom = fmt(now.subtract(const Duration(days: 6)));
      _aTo = today;
      _bFrom = fmt(now.subtract(const Duration(days: 13)));
      _bTo = fmt(now.subtract(const Duration(days: 7)));
    } else {
      // Current Month vs Last Month
      _aFrom = fmt(DateTime.utc(now.year, now.month, 1));
      _aTo = today;
      final prevEnd = DateTime.utc(now.year, now.month, 0);
      _bFrom = fmt(DateTime.utc(prevEnd.year, prevEnd.month, 1));
      _bTo = fmt(prevEnd);
    }
    _preset = preset;
    if (load) _load();
  }

  Future<void> _pickCustomRange(bool isPeriodA) async {
    final now = DateTime.now();
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(now.year - 3),
      lastDate: now,
    );
    if (picked == null) return;
    String fmt(DateTime d) =>
        '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
    setState(() {
      _preset = 'custom';
      if (isPeriodA) {
        _aFrom = fmt(picked.start);
        _aTo = fmt(picked.end);
      } else {
        _bFrom = fmt(picked.start);
        _bTo = fmt(picked.end);
      }
    });
    await _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final bid = widget.state.activeBranchId;
      final res = await widget.state.api.get(
        '/api/reports/compare?a_from=$_aFrom&a_to=$_aTo&b_from=$_bFrom&b_to=$_bTo&branch_id=$bid',
      );
      if (mounted) {
        setState(() {
          _data = res;
          _loading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = e.toString();
          _loading = false;
        });
      }
    }
  }

  Widget _deltaBadge(num pct, {bool lowerIsBetter = false}) {
    final positive = pct >= 0;
    final good = lowerIsBetter ? !positive : positive;
    final color = pct == 0 ? ViolaColors.muted : (good ? ViolaColors.success : ViolaColors.danger);
    final bg = pct == 0 ? ViolaColors.surfaceSubtle : (good ? ViolaColors.successBg : ViolaColors.dangerBg);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(12)),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            pct == 0 ? Icons.remove : (positive ? Icons.arrow_upward : Icons.arrow_downward),
            size: 13,
            color: color,
          ),
          const SizedBox(width: 2),
          Text(
            '${positive ? '+' : ''}${pct.toStringAsFixed(1)}%',
            style: ViolaType.caption12Semi.copyWith(color: color),
          ),
        ],
      ),
    );
  }

  Widget _compareCard(String title, Map<String, dynamic> d, {bool isMoney = true, bool lowerIsBetter = false}) {
    final a = toInt(d['period_a']);
    final b = toInt(d['period_b']);
    final delta = toInt(d['delta']);
    final pct = toDouble(d['delta_percent']);
    String fmtVal(int v) => isMoney ? formatPkr(v) : '$v';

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
            children: [
              Expanded(child: Text(title, style: ViolaType.caption12Semi)),
              _deltaBadge(pct, lowerIsBetter: lowerIsBetter),
            ],
          ),
          const SizedBox(height: ViolaSpace.s8),
          Text(fmtVal(a), style: ViolaType.amount16()),
          const SizedBox(height: 2),
          Text(
            'Prev: ${fmtVal(b)} (${delta >= 0 ? '+' : ''}${fmtVal(delta)})',
            style: ViolaType.caption12,
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final deltas = (_data?['deltas'] as Map<String, dynamic>?) ?? {};
    final items = (_data?['item_comparison'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();

    final cards = <Widget>[];
    if (deltas.isNotEmpty) {
      if (widget.focusSection == 'all' || widget.focusSection == 'sales') {
        cards.add(_compareCard('Net Sales', deltas['net_sales'] ?? {}));
        cards.add(_compareCard('Bills', deltas['bills'] ?? {}, isMoney: false));
        cards.add(_compareCard('Avg Bill', deltas['average_bill'] ?? {}));
        cards.add(_compareCard('Guests (Pax)', deltas['total_guests'] ?? {}, isMoney: false));
      }
      if (widget.focusSection == 'all' || widget.focusSection == 'pnl') {
        cards.add(_compareCard('Gross Profit', deltas['gross_profit'] ?? {}));
        cards.add(_compareCard('Expenses', deltas['expenses'] ?? {}, lowerIsBetter: true));
        cards.add(_compareCard('Net Profit (Munafa)', deltas['net_profit'] ?? {}));
        cards.add(_compareCard('COGS', deltas['cogs'] ?? {}, lowerIsBetter: true));
      }
      if (widget.focusSection == 'all' || widget.focusSection == 'waste') {
        cards.add(_compareCard('Total Waste', deltas['total_waste'] ?? {}, lowerIsBetter: true));
        cards.add(_compareCard('Supplier Waste', deltas['supplier_waste'] ?? {}, lowerIsBetter: true));
        cards.add(_compareCard('Ready-to-Cook Waste', deltas['ready_to_cook_waste'] ?? {}, lowerIsBetter: true));
        cards.add(_compareCard('Violation Waste', deltas['violation_waste'] ?? {}, lowerIsBetter: true));
      }
      if (widget.focusSection == 'all' || widget.focusSection == 'kpra') {
        cards.add(_compareCard('Cash Sales', deltas['cash'] ?? {}));
        cards.add(_compareCard('Card (CC) Sales', deltas['card'] ?? {}));
        cards.add(_compareCard('SadaPay Sales', deltas['sadapay'] ?? {}));
        cards.add(_compareCard('KPRA Sales Tax', deltas['kpra_tax'] ?? {}));
      }
    }

    return ViolaCard(
      title: 'Period Comparison (Day vs Day / Month vs Month)',
      subtitle: 'Period A: ${formatDay(_aFrom)} – ${formatDay(_aTo)}  vs  Period B: ${formatDay(_bFrom)} – ${formatDay(_bTo)}',
      trailing: IconButton(
        tooltip: 'Refresh comparison',
        onPressed: _load,
        icon: const Icon(Icons.refresh, size: 20),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: ViolaSpace.s8,
            runSpacing: ViolaSpace.s8,
            children: [
              ChoiceChip(
                label: const Text('Today vs Yesterday'),
                selected: _preset == 'day_vs_day',
                onSelected: (_) => _applyPreset('day_vs_day'),
              ),
              ChoiceChip(
                label: const Text('This Month vs Last Month'),
                selected: _preset == 'month_vs_month',
                onSelected: (_) => _applyPreset('month_vs_month'),
              ),
              ChoiceChip(
                label: const Text('Last 7d vs Prior 7d'),
                selected: _preset == 'week_vs_week',
                onSelected: (_) => _applyPreset('week_vs_week'),
              ),
              OutlinedButton.icon(
                onPressed: () => _pickCustomRange(true),
                icon: const Icon(Icons.calendar_today, size: 15),
                label: const Text('Pick Period A'),
              ),
              OutlinedButton.icon(
                onPressed: () => _pickCustomRange(false),
                icon: const Icon(Icons.event_repeat, size: 15),
                label: const Text('Pick Period B'),
              ),
            ],
          ),
          const SizedBox(height: ViolaSpace.s12),
          if (_loading)
            const Padding(
              padding: EdgeInsets.all(ViolaSpace.s24),
              child: Center(child: CircularProgressIndicator()),
            )
          else if (_error != null)
            Text(_error!, style: ViolaType.body14.copyWith(color: ViolaColors.danger))
          else ...[
            LayoutBuilder(
              builder: (context, constraints) {
                final cols = constraints.maxWidth >= 900 ? 4 : (constraints.maxWidth >= 560 ? 2 : 1);
                final w = (constraints.maxWidth - (cols - 1) * ViolaSpace.s12) / cols;
                return Wrap(
                  spacing: ViolaSpace.s12,
                  runSpacing: ViolaSpace.s12,
                  children: [
                    for (final c in cards) SizedBox(width: w, child: c),
                  ],
                );
              },
            ),
            if (!widget.compact && items.isNotEmpty) ...[
              const SizedBox(height: ViolaSpace.s16),
              Text('Item-by-Item Comparison (${items.length} items — Reconciled with Summary)', style: ViolaType.body14Bold),
              const SizedBox(height: ViolaSpace.s8),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: DataTable(
                  headingRowHeight: 36,
                  dataRowMinHeight: 38,
                  dataRowMaxHeight: 44,
                  columns: const [
                    DataColumn(label: Text('Item')),
                    DataColumn(label: Text('Unit Price'), numeric: true),
                    DataColumn(label: Text('Period A Qty'), numeric: true),
                    DataColumn(label: Text('Period B Qty'), numeric: true),
                    DataColumn(label: Text('Qty Diff'), numeric: true),
                    DataColumn(label: Text('Period A Net'), numeric: true),
                    DataColumn(label: Text('Period B Net'), numeric: true),
                    DataColumn(label: Text('Change'), numeric: true),
                  ],
                  rows: items.map((it) {
                    final pct = toDouble(it['delta_percent']);
                    final qd = toInt(it['qty_delta']);
                    return DataRow(cells: [
                      DataCell(Text((it['item_name'] ?? '').toString())),
                      DataCell(Text(formatPkr(toInt(it['unit_price_paisa'])))),
                      DataCell(Text('${toInt(it['qty_a'])}')),
                      DataCell(Text('${toInt(it['qty_b'])}')),
                      DataCell(Text(
                        '${qd >= 0 ? '+' : ''}$qd',
                        style: ViolaType.body14Semi.copyWith(
                          color: qd > 0 ? ViolaColors.success : (qd < 0 ? ViolaColors.danger : ViolaColors.muted),
                        ),
                      )),
                      DataCell(Text(formatPkr(toInt(it['sales_a_paisa'])))),
                      DataCell(Text(formatPkr(toInt(it['sales_b_paisa'])))),
                      DataCell(_deltaBadge(pct)),
                    ]);
                  }).toList(),
                ),
              ),
            ],
          ],
        ],
      ),
    );
  }
}
