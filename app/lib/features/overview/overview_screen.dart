import 'dart:async';
import 'package:flutter/material.dart';
import 'package:viola_shared/viola_shared.dart';
import '../../core/format/labels.dart';
import '../../core/state/app_state.dart';
import '../../core/theme/viola_theme.dart';
import '../../core/widgets/charts.dart';
import '../../core/widgets/common_widgets.dart';
import '../../core/widgets/date_range_bar.dart';
import '../../core/widgets/period_comparison_panel.dart';
import '../reports/bills_list.dart';

/// Landing page for the Owner and the Manager: selected dates, headline sales figures,
/// the sales trend, what needs attention, recent sales and best sellers. All numbers
/// come from `/api/reports/overview`, the same totals that Reports and the Excel exports use.
class OverviewScreen extends StatefulWidget {
  final ViolaAppState state;
  const OverviewScreen({super.key, required this.state});

  @override
  State<OverviewScreen> createState() => _OverviewScreenState();
}

class _OverviewScreenState extends State<OverviewScreen> {
  DateRangeValue _range = DateRangeValue.today();
  Map<String, dynamic>? _data;
  bool _loading = true;
  String? _error;
  int? _selected;
  int _lastTick = 0;
  int _lastBranchId = 0;
  Timer? _tickDebounce;

  ViolaAppState get s => widget.state;

  @override
  void initState() {
    super.initState();
    _lastTick = s.realtimeTick;
    _lastBranchId = s.activeBranchId;
    s.addListener(_onAppState);
    _load();
  }

  @override
  void dispose() {
    _tickDebounce?.cancel();
    s.removeListener(_onAppState);
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant OverviewScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.state != widget.state) {
      oldWidget.state.removeListener(_onAppState);
      widget.state.addListener(_onAppState);
    }
    _onAppState();
  }

  void _onAppState() {
    if (!mounted) return;
    if (s.activeBranchId != _lastBranchId) {
      _lastBranchId = s.activeBranchId;
      _lastTick = s.realtimeTick;
      _tickDebounce?.cancel();
      _load(silent: false);
      return;
    }
    if (s.realtimeTick != _lastTick) {
      _lastTick = s.realtimeTick;
      _tickDebounce?.cancel();
      _tickDebounce = Timer(const Duration(milliseconds: 1200), () {
        if (mounted) _load(silent: true);
      });
    }
  }

  Future<void> _load({bool silent = false}) async {
    if (!silent) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final res = await s.api.get('/api/reports/overview?${_range.query}&branch_id=${s.activeBranchId}');
      if (!mounted) return;
      setState(() {
        _data = res;
        _error = null;
        _selected = silent ? _selected : _defaultSelection(res);
      });
    } catch (e) {
      if (mounted && !silent) _error = friendlyError(e);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  int? _defaultSelection(Map<String, dynamic> res) {
    final pts = _points(res);
    var idx = -1;
    for (var i = 0; i < pts.length; i++) {
      if (pts[i].count > 0) idx = i;
    }
    return idx >= 0 ? idx : null;
  }

  Map<String, dynamic> get _trend => (_data?['trend'] as Map<String, dynamic>?) ?? const {};
  bool get _hourly => _trend['granularity'] == 'hour';

  List<ChartPoint> _points(Map<String, dynamic> res) {
    final t = (res['trend'] as Map<String, dynamic>?) ?? const {};
    final hourly = t['granularity'] == 'hour';
    return [
      for (final p in (t['points'] as List? ?? []).cast<Map<String, dynamic>>())
        ChartPoint(
          key: p['key'].toString(),
          label: hourly ? formatHourShort(toInt(p['hour'])) : formatDayTiny(p['business_date']),
          detail: hourly
              ? '${formatDayShort(p['business_date'])}, ${formatHourWindow(toInt(p['hour']))}'
              : formatDayShort(p['business_date']),
          valuePaisa: toInt(p['net_sales_paisa']),
          count: toInt(p['order_count']),
        ),
    ];
  }

  void _openBillsForSelection() {
    final idx = _selected;
    if (idx == null || _data == null) return;
    final raw = ((_trend['points'] as List).cast<Map<String, dynamic>>())[idx];
    final q = _hourly
        ? 'business_date=${raw['business_date']}&hour=${raw['hour']}&branch_id=${s.activeBranchId}'
        : 'business_date=${raw['business_date']}&branch_id=${s.activeBranchId}';
    final pt = _points(_data!)[idx];
    showBillsDialog(context, s, title: 'Bills: ${pt.detail}', query: q);
  }

  void _openAlertTarget(Map<String, dynamic> target) {
    final screen = target['screen'].toString();
    final args = Map<String, dynamic>.from(target)..remove('screen');
    s.openScreen(screen, section: screen == 'suppliers' ? 'invoices' : null, args: args);
  }

  void _showDefinition() {
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('How net sales is worked out'),
        content: Text(
          (_data?['definition'] ?? ReportDefinitions.netSales).toString(),
          style: ViolaType.body14,
        ),
        actions: [ElevatedButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close'))],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final phone = isPhoneWidth(context);
    final gutter = pageGutter(context);
    final canSell = s.hasPerm(Permissions.posOperate);

    if (!s.hasPerm(Permissions.reportsSales)) {
      return ListView(
        padding: EdgeInsets.fromLTRB(gutter, ViolaSpace.s16, gutter, ViolaSpace.s32),
        children: [
          const PageHeader(title: 'Overview', subtitle: 'Sales reports aren\'t enabled for your role.'),
          const SizedBox(height: ViolaSpace.s16),
          _QuickLinks(state: s),
        ],
      );
    }
    if (_loading && _data == null) return const Center(child: CircularProgressIndicator());
    if (_error != null && _data == null) {
      return ErrorRetryPanel(message: _error!, onRetry: _load);
    }
    final data = _data!;
    final summary = (data['summary'] as Map<String, dynamic>?) ?? const {};
    final points = _points(data);
    final attention = (data['attention'] as List? ?? []).cast<Map<String, dynamic>>();
    final recent = (data['recent_sales'] as List? ?? []).cast<Map<String, dynamic>>();
    final best = (data['best_sellers'] as List? ?? []).cast<Map<String, dynamic>>();
    final demoCount = toInt(data['demo_order_count']);
    final bills = toInt(summary['order_count']);

    final header = PageHeader(
      title: 'Overview',
      subtitle: 'Updated ${formatTimePkt(data['synced_at'])}',
      // On the phone the Sales tab and pull-to-refresh cover these, so the figures sit higher.
      primaryAction: (canSell && !phone)
          ? ElevatedButton.icon(
              onPressed: () => s.openScreen('pos'),
              icon: const Icon(Icons.point_of_sale_outlined, size: 20),
              label: const Text('New sale'),
            )
          : null,
      actions: phone
          ? [
              IconButton(
                tooltip: 'Refresh overview',
                onPressed: _loading ? null : () => _load(),
                icon: _loading
                    ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.refresh_outlined),
              ),
            ]
          : [
              OutlinedButton.icon(
                onPressed: _loading ? null : () => _load(),
                icon: _loading
                    ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                    : const Icon(Icons.refresh_outlined, size: 20),
                label: const Text('Refresh'),
              ),
            ],
    );

    final rangeRow = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        DateRangeBar(
          value: _range,
          onChanged: (r) {
            setState(() => _range = r);
            _load();
          },
        ),
        const SizedBox(height: ViolaSpace.s8),
        Text(_range.label, style: ViolaType.body16Semi),
      ],
    );

    final stats = _StatsStrip(
      phone: phone,
      netSales: formatPkr(summary['net_sales_paisa']),
      bills: bills.toString(),
      average: formatPkr(summary['average_bill_paisa']),
      refundNote: toInt(summary['refund_count']) > 0
          ? 'After ${formatPkr(summary['refund_pre_tax_paisa'])} refunded'
          : null,
      onDefinition: _showDefinition,
    );

    final chart = ViolaPanel(
      title: _hourly ? 'Net sales by hour' : 'Net sales by day',
      trailing: _selected != null && points.isNotEmpty && points[_selected!].count > 0
          ? TextButton(onPressed: _openBillsForSelection, child: const Text('View bills'))
          : null,
      child: bills == 0
          ? const Padding(
              padding: EdgeInsets.symmetric(vertical: ViolaSpace.s24),
              child: Center(child: Text('No paid bills in this period yet.', style: ViolaType.body14)),
            )
          : BarChart(
              points: points,
              selectedIndex: _selected,
              onSelect: (i) => setState(() => _selected = i),
              height: phone ? 180 : 260,
            ),
    );

    final attentionPanel = _AttentionPanel(
      alerts: attention,
      onOpen: _openAlertTarget,
    );

    final recentPanel = ViolaPanel(
      title: 'Recent sales',
      trailing: TextButton(
        onPressed: () => s.openScreen('reports', section: 'sales'),
        child: const Text('All reports'),
      ),
      padding: EdgeInsets.zero,
      child: recent.isEmpty
          ? const Padding(
              padding: EdgeInsets.all(ViolaSpace.s16),
              child: Text('No sales yet.', style: ViolaType.body14),
            )
          : Column(
              children: [
                for (var i = 0; i < recent.length; i++) ...[
                  if (i > 0) const Divider(height: 1),
                  _RecentRow(row: recent[i], onTap: () => s.openScreen('pos', args: {'order_id': recent[i]['id']})),
                ],
              ],
            ),
    );

    final bestPanel = ViolaPanel(
      title: 'Best sellers',
      trailing: TextButton(
        onPressed: () => s.openScreen('reports', section: 'best_sellers', args: {'from_date': _range.from, 'to_date': _range.to}),
        child: const Text('See all'),
      ),
      child: best.isEmpty
          ? const Text('No items sold in this period.', style: ViolaType.body14)
          : HorizontalBars(
              labelWidth: 176,
              rows: [
                for (final b in best)
                  BarRow(
                    label: b['item_name'].toString(),
                    sublabel: '${toInt(b['net_quantity'])} sold',
                    value: toInt(b['net_item_sales_paisa']),
                    valueLabel: formatPkr(b['net_item_sales_paisa']),
                    onTap: () => showBillsDialog(
                      context,
                      s,
                      title: 'Bills with ${b['item_name']}',
                      subtitle: '${_range.label}. Whole bills that include this item.',
                      query: 'menu_item_id=${b['menu_item_id']}&${_range.query}',
                    ),
                  ),
              ],
            ),
    );

    final demoNote = demoCount > 0
        ? Padding(
            padding: const EdgeInsets.only(top: ViolaSpace.s4),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(Icons.science_outlined, size: 16, color: ViolaColors.muted),
                const SizedBox(width: ViolaSpace.s8),
                Expanded(
                  child: Text(
                    'Sample data: $demoCount of the $bills bills in this period are sample practice bills, not real sales.',
                    style: ViolaType.caption12.copyWith(color: ViolaColors.muted),
                  ),
                ),
              ],
            ),
          )
        : const SizedBox.shrink();

    final comparisonPanel = PeriodComparisonPanel(
      state: s,
      focusSection: 'sales',
      compact: true,
    );

    final body = phone
        ? <Widget>[
            header,
            const SizedBox(height: ViolaSpace.s12),
            rangeRow,
            const SizedBox(height: ViolaSpace.s16),
            stats,
            demoNote,
            const SizedBox(height: ViolaSpace.s16),
            comparisonPanel,
            const SizedBox(height: ViolaSpace.s16),
            chart,
            const SizedBox(height: ViolaSpace.s16),
            attentionPanel,
            const SizedBox(height: ViolaSpace.s16),
            _QuickLinks(state: s),
            const SizedBox(height: ViolaSpace.s16),
            recentPanel,
            const SizedBox(height: ViolaSpace.s16),
            bestPanel,
          ]
        : <Widget>[
            header,
            const SizedBox(height: ViolaSpace.s16),
            rangeRow,
            const SizedBox(height: ViolaSpace.s16),
            stats,
            demoNote,
            const SizedBox(height: ViolaSpace.s16),
            comparisonPanel,
            const SizedBox(height: ViolaSpace.s16),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(flex: 3, child: chart),
                const SizedBox(width: ViolaSpace.s16),
                SizedBox(width: 340, child: attentionPanel),
              ],
            ),
            const SizedBox(height: ViolaSpace.s16),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: recentPanel),
                const SizedBox(width: ViolaSpace.s16),
                Expanded(child: bestPanel),
              ],
            ),
          ];

    return RefreshIndicator(
      onRefresh: () => _load(silent: true),
      child: ListView(
        padding: EdgeInsets.fromLTRB(gutter, ViolaSpace.s16, gutter, ViolaSpace.s32),
        children: body,
      ),
    );
  }
}

/// Plain-language definition shown if the API does not send one.
class ReportDefinitions {
  static const netSales =
      'Net sales = menu value minus discounts minus refunds, excluding sales tax. Refunds count on the date of the original sale.';
}

class _StatsStrip extends StatelessWidget {
  final bool phone;
  final String netSales;
  final String bills;
  final String average;
  final String? refundNote;
  final VoidCallback onDefinition;
  const _StatsStrip({
    required this.phone,
    required this.netSales,
    required this.bills,
    required this.average,
    required this.refundNote,
    required this.onDefinition,
  });

  Widget _stat(String label, String value, {String? note}) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(label, style: ViolaType.body14Semi.copyWith(color: ViolaColors.muted)),
          const SizedBox(height: ViolaSpace.s4),
          Text(value, style: ViolaType.amount24(), maxLines: 1, overflow: TextOverflow.ellipsis),
          if (note != null) Text(note, style: ViolaType.caption12.copyWith(color: ViolaColors.muted)),
        ],
      );

  @override
  Widget build(BuildContext context) {
    final net = _stat('Net sales', netSales, note: refundNote);
    final billsW = _stat('Bills', bills);
    final avgW = _stat('Average bill', average);
    return ViolaPanel(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (phone) ...[
            Text('Net sales', style: ViolaType.body14Semi.copyWith(color: ViolaColors.muted)),
            const SizedBox(height: ViolaSpace.s4),
            FittedBox(
              fit: BoxFit.scaleDown,
              alignment: Alignment.centerLeft,
              child: Text(netSales, style: ViolaType.display32.copyWith(fontFeatures: ViolaType.tabular)),
            ),
            if (refundNote != null) Text(refundNote!, style: ViolaType.caption12.copyWith(color: ViolaColors.muted)),
            const SizedBox(height: ViolaSpace.s12),
            const Divider(height: 1),
            const SizedBox(height: ViolaSpace.s12),
            Row(
              children: [
                Expanded(child: billsW),
                Expanded(child: avgW),
              ],
            ),
          ] else
            IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(flex: 2, child: net),
                  const VerticalDivider(width: ViolaSpace.s32),
                  Expanded(child: billsW),
                  const VerticalDivider(width: ViolaSpace.s32),
                  Expanded(child: avgW),
                ],
              ),
            ),
          const SizedBox(height: ViolaSpace.s8),
          TextButton(
            style: TextButton.styleFrom(
              padding: const EdgeInsets.symmetric(horizontal: ViolaSpace.s8, vertical: ViolaSpace.s8),
              minimumSize: const Size(48, 48),
              alignment: Alignment.centerLeft,
            ),
            onPressed: onDefinition,
            child: const Text('Net sales excludes sales tax. How is this worked out?'),
          ),
        ],
      ),
    );
  }
}

class _AttentionPanel extends StatelessWidget {
  final List<Map<String, dynamic>> alerts;
  final void Function(Map<String, dynamic> target) onOpen;
  const _AttentionPanel({required this.alerts, required this.onOpen});

  IconData _icon(String kind) => switch (kind) {
        'kpra' => Icons.qr_code_2_outlined,
        'overdue_invoices' => Icons.event_busy_outlined,
        _ => Icons.inventory_2_outlined,
      };

  @override
  Widget build(BuildContext context) {
    return ViolaPanel(
      title: 'Needs attention',
      padding: EdgeInsets.zero,
      child: alerts.isEmpty
          ? const Padding(
              padding: EdgeInsets.all(ViolaSpace.s16),
              child: Row(
                children: [
                  Icon(Icons.check_circle_outline, color: ViolaColors.success, size: 20),
                  SizedBox(width: ViolaSpace.s8),
                  Expanded(child: Text('Nothing needs attention right now.', style: ViolaType.body14)),
                ],
              ),
            )
          : Column(
              children: [
                for (var a = 0; a < alerts.length; a++) ...[
                  if (a > 0) const Divider(height: 1),
                  _alertGroup(context, alerts[a]),
                ],
              ],
            ),
    );
  }

  Widget _alertGroup(BuildContext context, Map<String, dynamic> alert) {
    final phone = isPhoneWidth(context);
    final subIndent = phone ? ViolaSpace.s24 : ViolaSpace.s48;
    final critical = alert['severity'] == 'critical';
    final color = critical ? ViolaColors.danger : ViolaColors.warning;
    final items = (alert['items'] as List? ?? []).cast<Map<String, dynamic>>();
    final total = toInt(alert['total']);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        InkWell(
          onTap: () => onOpen((alert['target'] as Map).cast<String, dynamic>()),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 56),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: ViolaSpace.s16, vertical: ViolaSpace.s8),
              child: Row(
                children: [
                  Icon(_icon(alert['kind'].toString()), size: 20, color: color),
                  const SizedBox(width: ViolaSpace.s12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(alert['title'].toString(), style: ViolaType.body14Bold.copyWith(color: color)),
                        if (alert['amount_paisa'] != null)
                          Text('${formatPkr(alert['amount_paisa'])} unpaid', style: ViolaType.caption12.copyWith(color: ViolaColors.muted)),
                      ],
                    ),
                  ),
                  const Icon(Icons.chevron_right_outlined, size: 20, color: ViolaColors.muted),
                ],
              ),
            ),
          ),
        ),
        for (final it in items)
          InkWell(
            onTap: () => onOpen((it['target'] as Map).cast<String, dynamic>()),
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 48),
              child: Padding(
                padding: EdgeInsets.fromLTRB(subIndent, ViolaSpace.s4, ViolaSpace.s16, ViolaSpace.s4),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(it['label'].toString(), style: ViolaType.body14, maxLines: 1, overflow: TextOverflow.ellipsis),
                          Text(it['detail'].toString(), maxLines: 2, overflow: TextOverflow.ellipsis, style: ViolaType.caption12.copyWith(color: ViolaColors.muted)),
                        ],
                      ),
                    ),
                    if (it['amount_paisa'] != null) ...[
                      const SizedBox(width: ViolaSpace.s8),
                      Text(formatPkr(it['amount_paisa']), style: ViolaType.amount14(bold: false)),
                    ],
                    const SizedBox(width: ViolaSpace.s4),
                    const Icon(Icons.chevron_right_outlined, size: 18, color: ViolaColors.muted),
                  ],
                ),
              ),
            ),
          ),
        if (total > items.length)
          InkWell(
            onTap: () => onOpen((alert['target'] as Map).cast<String, dynamic>()),
            child: Padding(
              padding: EdgeInsets.fromLTRB(subIndent, ViolaSpace.s4, ViolaSpace.s16, ViolaSpace.s12),
              child: Text('See all $total', style: ViolaType.body14Semi.copyWith(color: ViolaColors.primary)),
            ),
          ),
      ],
    );
  }
}

class _RecentRow extends StatelessWidget {
  final Map<String, dynamic> row;
  final VoidCallback onTap;
  const _RecentRow({required this.row, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final number = (row['invoice_number'] ?? row['order_number']).toString();
    final methods = (row['payment_methods'] ?? '').toString().split(',').where((e) => e.isNotEmpty).map(prettyCode).join(', ');
    final type = OrderType.fromCode(row['order_type'].toString()).label;
    return InkWell(
      onTap: onTap,
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 56),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: ViolaSpace.s16, vertical: ViolaSpace.s8),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(number, style: ViolaType.body14Semi, maxLines: 1, overflow: TextOverflow.ellipsis),
                    Text(
                      [
                        formatDateTimePkt(row['completed_at']),
                        type,
                        if (methods.isNotEmpty) methods,
                        if (row['is_demo'] == true) 'Sample',
                      ].join(' • '),
                      style: ViolaType.caption12.copyWith(color: ViolaColors.muted),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: ViolaSpace.s8),
              Text(formatPkr(row['total_paisa']), style: ViolaType.amount14()),
              const Icon(Icons.chevron_right_outlined, size: 18, color: ViolaColors.muted),
            ],
          ),
        ),
      ),
    );
  }
}

/// Phone Home: the sections staff reach most, one tap away.
class _QuickLinks extends StatelessWidget {
  final ViolaAppState state;
  const _QuickLinks({required this.state});

  @override
  Widget build(BuildContext context) {
    final links = <(String, String, IconData, bool)>[
      ('pos', 'Sales', Icons.point_of_sale_outlined, state.hasPerm(Permissions.posOperate)),
      ('kitchen', 'Kitchen', Icons.soup_kitchen_outlined, state.hasPerm(Permissions.kitchenView)),
      ('tables', 'Tables', Icons.table_restaurant_outlined, state.hasPerm(Permissions.tablesOperate)),
      ('stock', 'Stock', Icons.inventory_2_outlined, state.hasPerm(Permissions.inventoryView)),
      ('suppliers', 'Purchasing', Icons.local_shipping_outlined, state.hasPerm(Permissions.suppliersView)),
      ('accounts', 'Accounts', Icons.account_balance_outlined, state.hasPerm(Permissions.accountingView)),
    ].where((l) => l.$4).toList();
    if (links.isEmpty) return const SizedBox.shrink();
    return ViolaPanel(
      title: 'Open',
      child: LayoutBuilder(
        builder: (context, c) {
          final twoCol = c.maxWidth >= 320;
          final w = twoCol ? (c.maxWidth - ViolaSpace.s8) / 2 : c.maxWidth;
          return Wrap(
            spacing: ViolaSpace.s8,
            runSpacing: ViolaSpace.s8,
            children: [
              for (final l in links)
                SizedBox(
                  width: w,
                  child: OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      minimumSize: const Size(48, 48),
                      padding: const EdgeInsets.symmetric(horizontal: ViolaSpace.s12, vertical: ViolaSpace.s8),
                      alignment: Alignment.centerLeft,
                    ),
                    onPressed: () => state.openScreen(l.$1),
                    icon: Icon(l.$3, size: 20),
                    label: Text(l.$2, maxLines: 1, overflow: TextOverflow.ellipsis),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}
