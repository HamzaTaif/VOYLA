import 'dart:async';
import 'package:flutter/material.dart';
import 'package:viola_shared/viola_shared.dart';
import '../../core/files/save_file.dart';
import '../../core/format/labels.dart';
import '../../core/state/app_state.dart';
import '../../core/theme/viola_theme.dart';
import '../../core/widgets/charts.dart';
import '../../core/widgets/common_widgets.dart';
import '../../core/widgets/date_range_bar.dart';
import '../../core/widgets/period_comparison_panel.dart';
import 'bills_list.dart';

class _Report {
  final String id;
  final String label;
  final String blurb;
  final IconData icon;
  const _Report(this.id, this.label, this.blurb, this.icon);
}

/// Reports. Every figure is net sales as defined by the server (excluding sales tax, after
/// refunds), so the cards, charts, tables and Excel exports on this page always agree.
class ReportsScreen extends StatefulWidget {
  final ViolaAppState state;
  const ReportsScreen({super.key, required this.state});

  @override
  State<ReportsScreen> createState() => _ReportsScreenState();
}

class _ReportsScreenState extends State<ReportsScreen> {
  static const _all = [
    _Report('item_wise', 'Item-wise & summary', 'Every item sold (qty, price, net sales) reconciled with summary & comparison', Icons.inventory_outlined),
    _Report('hourly', 'Hourly sales', 'Sales for each hour of each day', Icons.schedule_outlined),
    _Report('best_sellers', 'Best sellers and payments', 'What sold, and how it was paid', Icons.leaderboard_outlined),
    _Report('sales', 'Sales summary', 'Totals, discounts, refunds, tax, and daily figures', Icons.summarize_outlined),
    _Report('cost', 'Food cost and waste', 'Cost of ingredients used against net sales', Icons.scale_outlined),
  ];

  String _section = 'item_wise';
  DateRangeValue _range = DateRangeValue.today();
  int _lastNavId = 0;
  int _lastTick = 0;
  int _lastBranchId = 0;
  Timer? _tickDebounce;

  Map<String, dynamic>? _itemWise;
  Map<String, dynamic>? _hourly;
  Map<String, dynamic>? _sales;
  Map<String, dynamic>? _cost;
  bool _loading = true;
  String? _error;
  String? _loadedKey;

  // Item-wise & Summary comparison controls
  String _compareMode = 'prev_period'; // none | prev_period | last_month | custom
  String? _customCompareFrom;
  String? _customCompareTo;
  String _itemCategory = 'all';
  String _itemSort = 'net_sales'; // net_sales | net_quantity | gross_profit | delta | name
  final TextEditingController _itemSearchCtrl = TextEditingController();

  // Hourly selection (phone: the chosen date; desktop: highlighted cell)
  String? _selDate;
  int? _selHour;
  bool _exporting = false;

  ViolaAppState get s => widget.state;

  List<_Report> get _visible => [
        for (final r in _all)
          if (r.id == 'cost' ? s.hasPerm(Permissions.reportsInventory) : s.hasPerm(Permissions.reportsSales)) r,
      ];

  @override
  void initState() {
    super.initState();
    _lastTick = s.realtimeTick;
    _lastBranchId = s.activeBranchId;
    s.addListener(_onStateChanged);
    s.navRequest.addListener(_onNav);
    _onNav();
    if (_visible.isNotEmpty && !_visible.any((r) => r.id == _section)) _section = _visible.first.id;
    _load();
  }

  @override
  void dispose() {
    _tickDebounce?.cancel();
    s.removeListener(_onStateChanged);
    s.navRequest.removeListener(_onNav);
    _itemSearchCtrl.dispose();
    super.dispose();
  }

  void _onStateChanged() {
    if (!mounted) return;
    if (s.activeBranchId != _lastBranchId) {
      _lastBranchId = s.activeBranchId;
      _lastTick = s.realtimeTick;
      _tickDebounce?.cancel();
      _load(force: true);
      return;
    }
    if (s.realtimeTick != _lastTick) {
      _lastTick = s.realtimeTick;
      _tickDebounce?.cancel();
      _tickDebounce = Timer(const Duration(milliseconds: 1500), () {
        if (mounted) _load(force: true);
      });
    }
    setState(() {});
  }

  void _onNav() {
    final req = s.navRequest.value;
    if (req == null || req.screen != 'reports' || req.id == _lastNavId) return;
    _lastNavId = req.id;
    if (req.section != null && _visible.any((r) => r.id == req.section)) _section = req.section!;
    final f = req.args['from_date']?.toString();
    final t = req.args['to_date']?.toString();
    if (f != null && t != null) _range = DateRangeValue(f, t, 'custom');
    if (mounted) {
      setState(() {});
      _load();
    }
  }

  (String?, String?) get _compareDates {
    if (_compareMode == 'none') return (null, null);
    if (_compareMode == 'custom' && _customCompareFrom != null && _customCompareTo != null) {
      return (_customCompareFrom, _customCompareTo);
    }
    final fromDt = DateTime.tryParse(_range.from);
    final toDt = DateTime.tryParse(_range.to);
    if (fromDt == null || toDt == null) return (null, null);
    String fmt(DateTime d) =>
        '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
    if (_compareMode == 'last_month') {
      final prevEnd = DateTime.utc(fromDt.year, fromDt.month, 0);
      final prevStart = DateTime.utc(prevEnd.year, prevEnd.month, 1);
      return (fmt(prevStart), fmt(prevEnd));
    }
    // prev_period: same number of days immediately preceding `_range.from` (e.g. Today -> Yesterday, 7d -> Prior 7d)
    final spanDays = toDt.difference(fromDt).inDays + 1;
    final prevTo = fromDt.subtract(const Duration(days: 1));
    final prevFrom = prevTo.subtract(Duration(days: spanDays - 1));
    return (fmt(prevFrom), fmt(prevTo));
  }

  String _itemWiseQuery() {
    final (cf, ct) = _compareDates;
    final parts = <String>[
      _range.query,
      'branch_id=${s.activeBranchId}',
      'sort_by=$_itemSort',
      if (_itemCategory != 'all') 'category=${Uri.encodeQueryComponent(_itemCategory)}',
      if (_itemSearchCtrl.text.trim().isNotEmpty) 'q=${Uri.encodeQueryComponent(_itemSearchCtrl.text.trim())}',
      if (cf != null && ct != null) 'compare_from=$cf&compare_to=$ct',
    ];
    return parts.join('&');
  }

  Future<void> _pickCustomCompareDates() async {
    final now = DateTime.now();
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(now.year - 3),
      lastDate: now,
      helpText: 'Choose comparison period',
    );
    if (picked == null) return;
    String fmt(DateTime d) =>
        '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
    setState(() {
      _compareMode = 'custom';
      _customCompareFrom = fmt(picked.start);
      _customCompareTo = fmt(picked.end);
    });
    _load();
  }

  Future<void> _load({bool force = true}) async {
    final (cf, ct) = _compareDates;
    final key = '$_section|${_range.query}|${s.activeBranchId}|$_compareMode|$cf|$ct|$_itemCategory|$_itemSort|${_itemSearchCtrl.text}';
    if (!force && key == _loadedKey) return;
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final q = '${_range.query}&branch_id=${s.activeBranchId}';
      switch (_section) {
        case 'item_wise':
          _itemWise = await s.api.get('/api/reports/item-wise?${_itemWiseQuery()}');
        case 'hourly':
          _hourly = await s.api.get('/api/reports/hourly?$q');
          final dates = _hourlyDates();
          if (_selDate == null || !dates.contains(_selDate)) {
            _selDate = dates.isEmpty ? null : dates.last;
            _selHour = null;
          }
        case 'cost':
          _cost = await s.api.get('/api/reports/food-cost?$q');
        default:
          _sales = await s.api.get('/api/reports/sales?$q');
      }
      _loadedKey = key;
    } catch (e) {
      _error = e.toString();
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  void _select(String id) {
    setState(() => _section = id);
    _load();
  }

  void _setRange(DateRangeValue r) {
    setState(() => _range = r);
    _load();
  }

  List<String> _hourlyDates() {
    final by = (_hourly?['by_date'] as List? ?? []).cast<Map<String, dynamic>>();
    return [for (final d in by) d['business_date'].toString()]..sort();
  }

  Future<void> _exportHourly() async {
    setState(() => _exporting = true);
    try {
      final bytes = await s.api.getBytes('/api/reports/hourly/export.xlsx?${_range.query}&branch_id=${s.activeBranchId}');
      final msg = await saveBytesAs('hourly-sales_${_range.from}_to_${_range.to}.xlsx', bytes);
      if (mounted && msg != null) showToast(context, msg);
    } catch (e) {
      if (mounted) showToast(context, 'Export failed: $e', isError: true);
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  Future<void> _exportItemWise() async {
    setState(() => _exporting = true);
    try {
      final bytes = await s.api.getBytes('/api/reports/item-wise/export.xlsx?${_itemWiseQuery()}');
      final msg = await saveBytesAs('item-wise-sales_${_range.from}_to_${_range.to}.xlsx', bytes);
      if (mounted && msg != null) showToast(context, msg);
    } catch (e) {
      if (mounted) showToast(context, 'Export failed: $e', isError: true);
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final reports = _visible;
    if (reports.isEmpty) {
      return const EmptyStatePanel(
        icon: Icons.lock_outline,
        title: 'No reports for this account',
        message: 'Ask the Owner to turn on report access in Settings → Access.',
      );
    }
    final current = reports.firstWhere((r) => r.id == _section, orElse: () => reports.first);
    final phone = isPhoneWidth(context) || MediaQuery.sizeOf(context).width < 920;
    final gutter = pageGutter(context);

    final header = Padding(
      padding: EdgeInsets.fromLTRB(gutter, ViolaSpace.s16, gutter, ViolaSpace.s12),
      child: PageHeader(
        title: current.label,
        subtitle: current.blurb,
        actions: [
          IconButton(
            tooltip: 'Refresh report',
            onPressed: _loading ? null : _load,
            icon: const Icon(Icons.refresh_outlined),
          ),
        ],
        primaryAction: (current.id == 'hourly' || current.id == 'item_wise')
            ? ElevatedButton.icon(
                onPressed: _exporting || _loading
                    ? null
                    : (current.id == 'hourly' ? _exportHourly : _exportItemWise),
                icon: _exporting
                    ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                    : const Icon(Icons.download_outlined, size: 20),
                label: Text(_exporting ? 'Exporting…' : 'Export to Excel'),
              )
            : null,
      ),
    );

    final controls = Padding(
      padding: EdgeInsets.symmetric(horizontal: gutter),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (phone) ...[
            DropdownButtonFormField<String>(
              initialValue: current.id,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Report'),
              items: [for (final r in reports) DropdownMenuItem(value: r.id, child: Text(r.label))],
              onChanged: (v) => v == null ? null : _select(v),
            ),
            const SizedBox(height: ViolaSpace.s12),
          ],
          DateRangeBar(value: _range, onChanged: _setRange),
          const SizedBox(height: ViolaSpace.s8),
          Text(_range.label, style: ViolaType.body16Semi),
          const SizedBox(height: ViolaSpace.s12),
        ],
      ),
    );

    Widget content;
    // On a phone the header and date controls scroll away with the report, so the chart gets the screen.
    final Widget body = switch (_section) {
      'item_wise' => _itemWiseView(phone),
      'hourly' => _hourlyView(phone),
      'best_sellers' => _bestView(),
      'cost' => _costView(),
      _ => _salesView(),
    };
    if (_loading && _loadedKey == null) {
      content = const Center(child: CircularProgressIndicator());
    } else if (_error != null) {
      content = ErrorRetryPanel(message: _error!, onRetry: _load);
    } else {
      content = ListView(
        padding: phone
            ? const EdgeInsets.only(bottom: ViolaSpace.s32)
            : EdgeInsets.fromLTRB(gutter, ViolaSpace.s4, gutter, ViolaSpace.s32),
        children: [
          if (phone) header,
          if (phone) controls,
          if (_loading) const Padding(padding: EdgeInsets.only(bottom: ViolaSpace.s8), child: LinearProgressIndicator()),
          if (_section != 'item_wise') ...[
            Padding(
              padding: phone ? EdgeInsets.symmetric(horizontal: gutter) : EdgeInsets.zero,
              child: PeriodComparisonPanel(
                state: s,
                focusSection: _section == 'cost' ? 'waste' : 'sales',
                compact: true,
              ),
            ),
            const SizedBox(height: ViolaSpace.s12),
          ],
          if (phone) Padding(padding: EdgeInsets.symmetric(horizontal: gutter), child: body) else body,
        ],
      );
    }

    if (phone) {
      if (_loading && _loadedKey == null || _error != null) {
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [header, controls, Expanded(child: content)]);
      }
      return content;
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 240,
          child: ListView(
            padding: EdgeInsets.fromLTRB(gutter, ViolaSpace.s16, ViolaSpace.s8, ViolaSpace.s16),
            children: [
              const Padding(
                padding: EdgeInsets.only(bottom: ViolaSpace.s8),
                child: Text('Reports', style: ViolaType.heading24),
              ),
              for (final r in reports)
                Padding(
                  padding: const EdgeInsets.only(bottom: ViolaSpace.s4),
                  child: Material(
                    color: r.id == current.id ? ViolaColors.primaryTint : Colors.transparent,
                    borderRadius: BorderRadius.circular(ViolaRadius.md),
                    child: InkWell(
                      borderRadius: BorderRadius.circular(ViolaRadius.md),
                      onTap: () => _select(r.id),
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(minHeight: 48),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: ViolaSpace.s12),
                          child: Row(
                            children: [
                              Icon(r.icon, size: 20, color: r.id == current.id ? ViolaColors.primary : ViolaColors.muted),
                              const SizedBox(width: ViolaSpace.s12),
                              Expanded(
                                child: Text(
                                  r.label,
                                  style: r.id == current.id
                                      ? ViolaType.body14Bold.copyWith(color: ViolaColors.primary)
                                      : ViolaType.body14Semi,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
        const VerticalDivider(width: 1),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [header, controls, Expanded(child: content)])),
      ],
    );
  }

  // ------------------------------------------------------------ Item-wise & summary (with comparison)

  Widget _deltaPill(num pct, {int? qtyDelta, bool lowerIsBetter = false}) {
    final positive = pct >= 0;
    final good = lowerIsBetter ? !positive : positive;
    final color = pct == 0 ? ViolaColors.muted : (good ? ViolaColors.success : ViolaColors.danger);
    final bg = pct == 0 ? ViolaColors.surfaceSubtle : (good ? ViolaColors.successBg : ViolaColors.dangerBg);
    final qtyText = qtyDelta == null ? '' : '${qtyDelta >= 0 ? '+' : ''}$qtyDelta • ';
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(12)),
      child: Text(
        '$qtyText${positive ? '+' : ''}${pct.toStringAsFixed(1)}%',
        style: ViolaType.caption12Semi.copyWith(color: color),
      ),
    );
  }

  Widget _summaryMetricTile(
    String label,
    String value, {
    String? sub,
    Map<String, dynamic>? cmp,
    bool isMoney = true,
    bool lowerIsBetter = false,
  }) {
    final hasCmp = cmp != null && cmp.isNotEmpty;
    final prev = hasCmp ? toInt(cmp['previous']) : 0;
    final delta = hasCmp ? toInt(cmp['delta']) : 0;
    final pct = hasCmp ? toDouble(cmp['delta_percent']) : 0.0;
    String fmt(int v) => isMoney ? formatPkr(v) : '$v';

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
              Expanded(child: Text(label, style: ViolaType.caption12Semi)),
              if (hasCmp) _deltaPill(pct, lowerIsBetter: lowerIsBetter),
            ],
          ),
          const SizedBox(height: 6),
          Text(value, style: ViolaType.amount16()),
          const SizedBox(height: 2),
          if (hasCmp)
            Text(
              'Prev: ${fmt(prev)} (${delta >= 0 ? '+' : ''}${fmt(delta)})',
              style: ViolaType.caption12.copyWith(color: ViolaColors.muted),
            )
          else if (sub != null && sub.isNotEmpty)
            Text(sub, style: ViolaType.caption12.copyWith(color: ViolaColors.muted)),
        ],
      ),
    );
  }

  Widget _itemWiseView(bool phone) {
    final data = _itemWise ?? const {};
    final sm = (data['summary'] as Map<String, dynamic>?) ?? const {};
    final rec = (data['reconciliation'] as Map<String, dynamic>?) ?? const {};
    final cmp = data['comparison'] as Map<String, dynamic>?;
    final hasCmp = cmp != null;
    final items = (data['items'] as List? ?? []).cast<Map<String, dynamic>>();
    final categories = (data['category_summary'] as List? ?? []).cast<Map<String, dynamic>>();
    final availCats = (data['available_categories'] as List? ?? []).map((e) => e.toString()).toList();
    final filteredTot = (data['filtered_totals'] as Map<String, dynamic>?) ?? const {};
    final isExact = rec['is_exact_match'] != false;
    final prevLabel = _range.isSingleDay ? 'vs Yesterday' : 'vs Prior Period';
    final (cf, ct) = _compareDates;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Comparison selector strip
        ViolaPanel(
          title: 'Compare Summary & Every Item',
          trailing: hasCmp && cf != null && ct != null
              ? Text(
                  'Comparing with ${cf == ct ? formatDayShort(cf) : '${formatDayTiny(cf)} – ${formatDay(ct)}'}',
                  style: ViolaType.caption12Semi.copyWith(color: ViolaColors.primary),
                )
              : null,
          child: Wrap(
            spacing: ViolaSpace.s8,
            runSpacing: ViolaSpace.s8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              ChoiceChip(
                label: Text(prevLabel),
                selected: _compareMode == 'prev_period',
                onSelected: (_) {
                  setState(() => _compareMode = 'prev_period');
                  _load();
                },
              ),
              ChoiceChip(
                label: const Text('vs Last Month'),
                selected: _compareMode == 'last_month',
                onSelected: (_) {
                  setState(() => _compareMode = 'last_month');
                  _load();
                },
              ),
              ChoiceChip(
                label: const Text('No Compare'),
                selected: _compareMode == 'none',
                onSelected: (_) {
                  setState(() => _compareMode = 'none');
                  _load();
                },
              ),
              OutlinedButton.icon(
                onPressed: _pickCustomCompareDates,
                icon: const Icon(Icons.event_repeat_outlined, size: 16),
                label: const Text('Pick Compare Dates'),
              ),
            ],
          ),
        ),
        const SizedBox(height: ViolaSpace.s12),

        // Exact Price & Summary Reconciliation Verification Banner
        Container(
          padding: const EdgeInsets.all(ViolaSpace.s12),
          decoration: BoxDecoration(
            color: isExact ? ViolaColors.successBg : ViolaColors.warningBg,
            borderRadius: BorderRadius.circular(ViolaRadius.md),
            border: Border.all(color: isExact ? ViolaColors.successBorder : ViolaColors.warningBorder),
          ),
          child: Row(
            children: [
              Icon(
                isExact ? Icons.verified_outlined : Icons.info_outline,
                size: 20,
                color: isExact ? ViolaColors.success : ViolaColors.warning,
              ),
              const SizedBox(width: ViolaSpace.s8),
              Expanded(
                child: Text(
                  isExact
                      ? 'Price & Total Verified: Item-wise totals match Summary totals 100% (PKR 0 difference) — Gross ${formatPkr(rec['summary_gross_total_paisa'])}, Net ${formatPkr(rec['summary_net_total_paisa'])}.'
                      : 'Reconciliation check: Item net ${formatPkr(rec['item_net_total_paisa'])} vs Summary net ${formatPkr(rec['summary_net_total_paisa'])} (diff ${formatPkr(rec['net_diff_paisa'])}).',
                  style: ViolaType.caption12Semi.copyWith(
                    color: isExact ? ViolaColors.success : ViolaColors.warning,
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: ViolaSpace.s12),

        // Summary-Wise KPI Grid (with Comparison)
        LayoutBuilder(
          builder: (context, c) {
            final cols = c.maxWidth >= 920 ? 4 : (c.maxWidth >= 540 ? 2 : 1);
            final w = (c.maxWidth - (cols - 1) * ViolaSpace.s12) / cols;
            return Wrap(
              spacing: ViolaSpace.s12,
              runSpacing: ViolaSpace.s12,
              children: [
                SizedBox(
                  width: w,
                  child: _summaryMetricTile(
                    'Net Sales (Summary)',
                    formatPkr(sm['net_sales_paisa']),
                    sub: 'Excl. sales tax',
                    cmp: cmp?['net_sales'] as Map<String, dynamic>?,
                  ),
                ),
                SizedBox(
                  width: w,
                  child: _summaryMetricTile(
                    'Menu Value (Gross)',
                    formatPkr(sm['gross_subtotal_paisa']),
                    sub: 'Before discounts & refunds',
                    cmp: cmp?['gross_subtotal'] as Map<String, dynamic>?,
                  ),
                ),
                SizedBox(
                  width: w,
                  child: _summaryMetricTile(
                    'Total Items Sold',
                    '${toInt(sm['total_items_sold'])} pcs',
                    sub: '${items.length} menu item(s)',
                    cmp: cmp?['total_items_sold'] as Map<String, dynamic>?,
                    isMoney: false,
                  ),
                ),
                SizedBox(
                  width: w,
                  child: _summaryMetricTile(
                    'Bills & Avg Bill',
                    '${toInt(sm['order_count'])} bills • ${formatPkr(sm['average_bill_paisa'])}',
                    sub: 'Collected ${formatPkr(sm['total_collected_paisa'])}',
                    cmp: cmp?['bills'] as Map<String, dynamic>?,
                    isMoney: false,
                  ),
                ),
              ],
            );
          },
        ),
        const SizedBox(height: ViolaSpace.s12),

        // Category Rollup (tap to filter)
        if (categories.isNotEmpty) ...[
          ViolaPanel(
            title: 'Summary by Category (tap to filter)',
            child: Wrap(
              spacing: ViolaSpace.s8,
              runSpacing: ViolaSpace.s8,
              children: [
                ChoiceChip(
                  label: Text('All (${toInt(sm['total_items_sold'])} pcs)'),
                  selected: _itemCategory == 'all',
                  onSelected: (_) {
                    setState(() => _itemCategory = 'all');
                    _load();
                  },
                ),
                for (final cat in categories)
                  ChoiceChip(
                    label: Text(
                      '${cat['category_name']} • ${toInt(cat['net_quantity'])} sold • ${formatPkr(cat['net_sales_paisa'])} (${toDouble(cat['share_percent']).toStringAsFixed(0)}%)',
                    ),
                    selected: _itemCategory == cat['category_name'].toString(),
                    onSelected: (_) {
                      setState(() => _itemCategory = cat['category_name'].toString());
                      _load();
                    },
                  ),
              ],
            ),
          ),
          const SizedBox(height: ViolaSpace.s12),
        ],

        // Search (e.g. "Burger") + Sort controls
        ViolaPanel(
          title: 'Item-Wise Breakdown (${items.length} item${items.length == 1 ? '' : 's'})',
          trailing: Text(
            '${toInt(filteredTot['net_quantity'])} sold • Net ${formatPkr(filteredTot['net_sales_paisa'])}',
            style: ViolaType.body14Semi.copyWith(color: ViolaColors.primary),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Wrap(
                spacing: ViolaSpace.s8,
                runSpacing: ViolaSpace.s8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  SizedBox(
                    width: phone ? double.infinity : 280,
                    child: TextField(
                      controller: _itemSearchCtrl,
                      onSubmitted: (_) => _load(),
                      decoration: InputDecoration(
                        hintText: 'Search item (e.g. Burger, Latte)',
                        prefixIcon: const Icon(Icons.search_outlined, size: 20),
                        suffixIcon: IconButton(
                          tooltip: _itemSearchCtrl.text.isEmpty ? 'Search' : 'Clear search',
                          icon: Icon(_itemSearchCtrl.text.isEmpty ? Icons.arrow_forward : Icons.close_outlined, size: 18),
                          onPressed: () {
                            if (_itemSearchCtrl.text.isNotEmpty) _itemSearchCtrl.clear();
                            _load();
                          },
                        ),
                      ),
                    ),
                  ),
                  if (availCats.isNotEmpty && phone)
                    DropdownButtonFormField<String>(
                      initialValue: availCats.contains(_itemCategory) ? _itemCategory : 'all',
                      isExpanded: true,
                      decoration: const InputDecoration(labelText: 'Category'),
                      items: [
                        const DropdownMenuItem(value: 'all', child: Text('All categories')),
                        for (final c in availCats) DropdownMenuItem(value: c, child: Text(c)),
                      ],
                      onChanged: (v) {
                        setState(() => _itemCategory = v ?? 'all');
                        _load();
                      },
                    ),
                  for (final opt in const [
                    ('net_sales', 'Top Sales'),
                    ('net_quantity', 'Top Qty'),
                    ('gross_profit', 'Top Profit'),
                    ('delta', 'Biggest Change'),
                    ('name', 'A–Z'),
                  ])
                    if (opt.$1 != 'delta' || hasCmp)
                      ChoiceChip(
                        label: Text(opt.$2),
                        selected: _itemSort == opt.$1,
                        onSelected: (_) {
                          setState(() => _itemSort = opt.$1);
                          _load();
                        },
                      ),
                ],
              ),
              const SizedBox(height: ViolaSpace.s12),
              if (items.isEmpty)
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: ViolaSpace.s24),
                  child: EmptyStatePanel(
                    icon: Icons.inventory_outlined,
                    title: 'No items sold in this period',
                    message: 'Pick another date range or clear the search filter.',
                  ),
                )
              else if (phone)
                Column(
                  children: [
                    for (final it in items) ...[
                      InkWell(
                        onTap: () => showBillsDialog(
                          context,
                          s,
                          title: 'Bills with ${it['display_name']}',
                          subtitle: _range.label,
                          query: 'menu_item_id=${it['menu_item_id']}&${_range.query}',
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: ViolaSpace.s8),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      (it['display_name'] ?? it['item_name']).toString(),
                                      style: ViolaType.body14Bold,
                                    ),
                                  ),
                                  Text(formatPkr(it['net_sales_paisa']), style: ViolaType.amount14()),
                                ],
                              ),
                              const SizedBox(height: 2),
                              Text(
                                '${it['category_name']} • ${formatPkr(it['unit_price_paisa'])} each × ${toInt(it['net_quantity'])} sold'
                                '${toInt(it['discount_paisa']) > 0 ? ' • Disc -${formatPkr(it['discount_paisa'])}' : ''}'
                                '${toInt(it['refund_paisa']) > 0 ? ' • Ref -${formatPkr(it['refund_paisa'])}' : ''}',
                                style: ViolaType.caption12,
                              ),
                              if (hasCmp) ...[
                                const SizedBox(height: 4),
                                Wrap(
                                  spacing: 8,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: [
                                    Text(
                                      'Prev: ${toInt(it['prev_net_quantity'])} sold (${formatPkr(it['prev_net_sales_paisa'])})',
                                      style: ViolaType.caption12.copyWith(color: ViolaColors.muted),
                                    ),
                                    _deltaPill(
                                      toDouble(it['net_delta_percent']),
                                      qtyDelta: toInt(it['qty_delta']),
                                    ),
                                  ],
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                      const Divider(height: 1),
                    ],
                  ],
                )
              else
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: DataTable(
                    headingRowHeight: 40,
                    dataRowMinHeight: 44,
                    dataRowMaxHeight: 54,
                    columnSpacing: 18,
                    columns: [
                      const DataColumn(label: Text('Item & Category')),
                      const DataColumn(label: Text('Unit Price'), numeric: true),
                      const DataColumn(label: Text('Qty Sold'), numeric: true),
                      const DataColumn(label: Text('Gross Value'), numeric: true),
                      const DataColumn(label: Text('Disc / Ref'), numeric: true),
                      const DataColumn(label: Text('Net Sales'), numeric: true),
                      const DataColumn(label: Text('Share'), numeric: true),
                      if (hasCmp) ...[
                        const DataColumn(label: Text('Prev Qty'), numeric: true),
                        const DataColumn(label: Text('Prev Net'), numeric: true),
                        const DataColumn(label: Text('Comparison'), numeric: true),
                      ],
                    ],
                    rows: [
                      for (final it in items)
                        DataRow(
                          onSelectChanged: (_) => showBillsDialog(
                            context,
                            s,
                            title: 'Bills with ${it['display_name']}',
                            subtitle: _range.label,
                            query: 'menu_item_id=${it['menu_item_id']}&${_range.query}',
                          ),
                          cells: [
                            DataCell(Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text((it['display_name'] ?? it['item_name']).toString(), style: ViolaType.body14Semi),
                                Text('${it['category_name']}', style: ViolaType.caption12),
                              ],
                            )),
                            DataCell(Text(formatPkr(it['unit_price_paisa']), style: ViolaType.amount14(bold: false))),
                            DataCell(Text(
                              toInt(it['refunded_quantity']) > 0
                                  ? '${toInt(it['net_quantity'])} (${toInt(it['refunded_quantity'])} ref)'
                                  : '${toInt(it['net_quantity'])}',
                              style: ViolaType.amount14(),
                            )),
                            DataCell(Text(formatPkr(it['gross_sales_paisa']), style: ViolaType.amount14(bold: false))),
                            DataCell(Text(
                              (toInt(it['discount_paisa']) + toInt(it['refund_paisa'])) > 0
                                  ? '-${formatPkr(toInt(it['discount_paisa']) + toInt(it['refund_paisa']))}'
                                  : '—',
                              style: ViolaType.amount14(bold: false),
                            )),
                            DataCell(Text(formatPkr(it['net_sales_paisa']), style: ViolaType.amount14())),
                            DataCell(Text('${toDouble(it['share_percent']).toStringAsFixed(1)}%')),
                            if (hasCmp) ...[
                              DataCell(Text('${toInt(it['prev_net_quantity'])}')),
                              DataCell(Text(formatPkr(it['prev_net_sales_paisa']))),
                              DataCell(_deltaPill(
                                toDouble(it['net_delta_percent']),
                                qtyDelta: toInt(it['qty_delta']),
                              )),
                            ],
                          ],
                        ),
                      // Grand Total Reconciliation Row
                      _buildItemWiseTotalRow(items, filteredTot, hasCmp),
                    ],
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: ViolaSpace.s8),
        Text((data['definition'] ?? '').toString(), style: ViolaType.caption12.copyWith(color: ViolaColors.muted)),
      ],
    );
  }

  DataRow _buildItemWiseTotalRow(
    List<Map<String, dynamic>> items,
    Map<String, dynamic> filteredTot,
    bool hasCmp,
  ) {
    final isUnfiltered = _itemCategory == 'all' && _itemSearchCtrl.text.trim().isEmpty;
    final curQty = toInt(filteredTot['net_quantity']);
    final curNet = toInt(filteredTot['net_sales_paisa']);
    final prevQty = items.fold<int>(0, (acc, it) => acc + toInt(it['prev_net_quantity']));
    final prevNet = items.fold<int>(0, (acc, it) => acc + toInt(it['prev_net_sales_paisa']));
    final pct = prevNet != 0 ? ((curNet - prevNet) * 100.0) / prevNet.abs() : (curNet > 0 ? 100.0 : 0.0);

    return DataRow(
      color: WidgetStateProperty.all(ViolaColors.primaryTint),
      cells: [
        DataCell(Text(
          isUnfiltered ? 'TOTAL (Matches Summary)' : 'FILTERED TOTAL (${items.length} items)',
          style: ViolaType.body14Bold,
        )),
        const DataCell(Text('—')),
        DataCell(Text('$curQty', style: ViolaType.amount14())),
        DataCell(Text(formatPkr(filteredTot['gross_sales_paisa']), style: ViolaType.amount14())),
        DataCell(Text(
          '-${formatPkr(toInt(filteredTot['discount_paisa']) + toInt(filteredTot['refund_paisa']))}',
          style: ViolaType.amount14(bold: false),
        )),
        DataCell(Text(formatPkr(curNet), style: ViolaType.amount16())),
        DataCell(Text(isUnfiltered ? '100%' : '—')),
        if (hasCmp) ...[
          DataCell(Text('$prevQty')),
          DataCell(Text(formatPkr(prevNet))),
          DataCell(_deltaPill(pct, qtyDelta: curQty - prevQty)),
        ],
      ],
    );
  }

  // ------------------------------------------------------------ Hourly

  Widget _hourlyView(bool phone) {
    final by = (_hourly?['by_date'] as List? ?? []).cast<Map<String, dynamic>>();
    if (by.isEmpty) {
      return const EmptyStatePanel(
        icon: Icons.schedule_outlined,
        title: 'No sales in these dates',
        message: 'Pick a different date range to see hourly sales.',
      );
    }
    final dates = _hourlyDates();
    final byDate = {for (final d in by) d['business_date'].toString(): d};
    var minH = 8, maxH = 22;
    final cells = <String, Map<int, ({int net, int bills})>>{};
    for (final d in by) {
      final m = <int, ({int net, int bills})>{};
      for (final h in (d['hours'] as List).cast<Map<String, dynamic>>()) {
        final hr = toInt(h['hour']);
        if (hr < minH) minH = hr;
        if (hr > maxH) maxH = hr;
        m[hr] = (net: toInt(h['net_sales_paisa']), bills: toInt(h['order_count']));
      }
      cells[d['business_date'].toString()] = m;
    }
    final hours = [for (var h = minH; h <= maxH; h++) h];
    final totalNet = by.fold<int>(0, (a, d) => a + toInt(d['day_net_sales_paisa']));
    final totalBills = by.fold<int>(0, (a, d) => a + toInt(d['day_order_count']));

    void openBills(String date, int hour) => showBillsDialog(
          context,
          s,
          title: 'Bills: ${formatDayShort(date)}, ${formatHourWindow(hour)}',
          subtitle: formatDay(date),
          query: 'business_date=$date&hour=$hour',
        );

    final definition = Padding(
      padding: const EdgeInsets.only(top: ViolaSpace.s12),
      child: Text(
        (_hourly?['definition'] ?? '').toString(),
        style: ViolaType.caption12.copyWith(color: ViolaColors.muted),
      ),
    );

    if (phone) {
      final date = _selDate ?? dates.last;
      final idx = dates.indexOf(date);
      final day = byDate[date]!;
      final hourMap = cells[date] ?? {};
      final points = [
        for (final h in hours)
          ChartPoint(
            key: '$date#$h',
            label: formatHourShort(h).replaceAll(' ', ''),
            detail: '${formatDayShort(date)}, ${formatHourWindow(h)}',
            valuePaisa: hourMap[h]?.net ?? 0,
            count: hourMap[h]?.bills ?? 0,
          ),
      ];
      final selIdx = _selHour == null ? null : hours.indexOf(_selHour!);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ViolaPanel(
            child: Row(
              children: [
                IconButton(
                  tooltip: 'Earlier date',
                  constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                  onPressed: idx > 0 ? () => setState(() { _selDate = dates[idx - 1]; _selHour = null; }) : null,
                  icon: const Icon(Icons.chevron_left_outlined),
                ),
                Expanded(
                  child: DropdownButtonFormField<String>(
                    initialValue: date,
                    isExpanded: true,
                    decoration: const InputDecoration(labelText: 'Date'),
                    items: [for (final d in dates.reversed) DropdownMenuItem(value: d, child: Text(formatDayShort(d)))],
                    onChanged: (v) => setState(() { _selDate = v; _selHour = null; }),
                  ),
                ),
                IconButton(
                  tooltip: 'Later date',
                  constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                  onPressed: idx < dates.length - 1 ? () => setState(() { _selDate = dates[idx + 1]; _selHour = null; }) : null,
                  icon: const Icon(Icons.chevron_right_outlined),
                ),
              ],
            ),
          ),
          const SizedBox(height: ViolaSpace.s12),
          ViolaPanel(
            title: 'Net sales by hour, ${formatDayShort(date)}',
            trailing: selIdx != null && selIdx >= 0 && points[selIdx].count > 0
                ? TextButton(onPressed: () => openBills(date, _selHour!), child: const Text('View bills'))
                : null,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                BarChart(
                  points: points,
                  selectedIndex: selIdx != null && selIdx >= 0 ? selIdx : null,
                  onSelect: (i) => setState(() => _selHour = hours[i]),
                  height: 180,
                ),
                const SizedBox(height: ViolaSpace.s8),
                Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: ViolaSpace.s8,
                  runSpacing: ViolaSpace.s8,
                  children: [
                    Text(
                      '${billCount(toInt(day['day_order_count']))} • Net sales ${formatPkr(day['day_net_sales_paisa'])}',
                      style: ViolaType.body14Semi,
                    ),
                    if (selIdx != null && selIdx >= 0 && points[selIdx].count > 0)
                      OutlinedButton.icon(
                        onPressed: () => openBills(date, _selHour!),
                        icon: const Icon(Icons.receipt_long_outlined, size: 18),
                        label: const Text('View bills'),
                      ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: ViolaSpace.s12),
          ViolaPanel(
            title: 'Hours on ${formatDayShort(date)}',
            padding: EdgeInsets.zero,
            child: Column(
              children: [
                for (final h in (day['hours'] as List).cast<Map<String, dynamic>>()) ...[
                  InkWell(
                    onTap: () => openBills(date, toInt(h['hour'])),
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
                                  Text(formatHourWindow(toInt(h['hour'])), style: ViolaType.body14Semi),
                                  Text(billCount(toInt(h['order_count'])), style: ViolaType.caption12.copyWith(color: ViolaColors.muted)),
                                ],
                              ),
                            ),
                            Text(formatPkr(h['net_sales_paisa']), style: ViolaType.amount14()),
                            const Icon(Icons.chevron_right_outlined, size: 18, color: ViolaColors.muted),
                          ],
                        ),
                      ),
                    ),
                  ),
                  const Divider(height: 1),
                ],
              ],
            ),
          ),
          definition,
        ],
      );
    }

    // Desktop: date x hour heat map + detail table
    final detailRows = <Map<String, dynamic>>[
      for (final d in by.reversed)
        for (final h in (d['hours'] as List).cast<Map<String, dynamic>>()) h,
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ViolaPanel(
          title: 'Net sales by date and hour',
          trailing: Text(
            '${dates.length} ${dates.length == 1 ? 'date' : 'dates'} • ${billCount(totalBills)} • ${formatPkr(totalNet)}',
            style: ViolaType.body14Semi,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              HourHeatmap(
                dates: dates,
                hours: hours,
                cells: cells,
                selectedDate: _selDate,
                selectedHour: _selHour,
                onSelect: (d, h) {
                  setState(() {
                    _selDate = d;
                    _selHour = h;
                  });
                  openBills(d, h);
                },
              ),
              const SizedBox(height: ViolaSpace.s8),
              Text(
                'Select a cell to open the bills for that date and hour. Deeper sage green means higher net sales.',
                style: ViolaType.caption12.copyWith(color: ViolaColors.muted),
              ),
            ],
          ),
        ),
        const SizedBox(height: ViolaSpace.s16),
        ViolaPanel(
          title: 'Detail',
          padding: EdgeInsets.zero,
          child: Column(
            children: [
              const ViolaTableHeader(children: [
                Expanded(flex: 2, child: Text('Date', style: ViolaType.caption12Semi)),
                Expanded(flex: 2, child: Text('Hour', style: ViolaType.caption12Semi)),
                Expanded(child: Text('Bills', textAlign: TextAlign.right, style: ViolaType.caption12Semi)),
                Expanded(flex: 2, child: Text('Net sales', textAlign: TextAlign.right, style: ViolaType.caption12Semi)),
                Expanded(flex: 2, child: Text('Discount', textAlign: TextAlign.right, style: ViolaType.caption12Semi)),
                Expanded(flex: 2, child: Text('Tax', textAlign: TextAlign.right, style: ViolaType.caption12Semi)),
                SizedBox(width: 24),
              ]),
              for (final h in detailRows)
                InkWell(
                  onTap: () => openBills(h['business_date'].toString(), toInt(h['hour'])),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(minHeight: 40),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: ViolaSpace.s16, vertical: ViolaSpace.s8),
                      child: Row(
                        children: [
                          Expanded(flex: 2, child: Text(formatDayShort(h['business_date']), style: ViolaType.body14)),
                          Expanded(flex: 2, child: Text(formatHourWindow(toInt(h['hour'])), style: ViolaType.body14)),
                          Expanded(child: Text('${toInt(h['order_count'])}', textAlign: TextAlign.right, style: ViolaType.amount14(bold: false))),
                          Expanded(flex: 2, child: Text(formatPkr(h['net_sales_paisa']), textAlign: TextAlign.right, style: ViolaType.amount14())),
                          Expanded(flex: 2, child: Text(formatPkr(h['discount_paisa']), textAlign: TextAlign.right, style: ViolaType.amount14(bold: false))),
                          Expanded(flex: 2, child: Text(formatPkr(h['tax_paisa']), textAlign: TextAlign.right, style: ViolaType.amount14(bold: false))),
                          const SizedBox(width: 24, child: Icon(Icons.chevron_right_outlined, size: 18, color: ViolaColors.muted)),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
        definition,
      ],
    );
  }

  // ------------------------------------------------------------ Best sellers & payments

  Widget _bestView() {
    final best = [...(_sales?['best_sellers'] as List? ?? []).cast<Map<String, dynamic>>()]
      ..sort((x, y) => toInt(y['net_item_sales_paisa']).compareTo(toInt(x['net_item_sales_paisa'])));
    final pay = (_sales?['payment_breakdown'] as List? ?? []).cast<Map<String, dynamic>>();
    final bestPanel = ViolaPanel(
      title: 'Best sellers by net sales',
      child: best.isEmpty
          ? const Text('No items sold in these dates.', style: ViolaType.body14)
          : HorizontalBars(
              labelWidth: 200,
              rows: [
                for (final b in best.take(15))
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
    final payPanel = ViolaPanel(
      title: 'Payment mix',
      child: pay.isEmpty
          ? const Text('No payments in these dates.', style: ViolaType.body14)
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                HorizontalBars(
                  labelWidth: 160,
                  rows: [
                    for (final p in pay)
                      BarRow(
                        label: prettyCode(p['payment_method']),
                        sublabel: '${toInt(p['payment_count'])} payments',
                        value: toInt(p['total_paisa']),
                        valueLabel: formatPkr(p['total_paisa']),
                        onTap: () => showBillsDialog(
                          context,
                          s,
                          title: 'Bills paid by ${prettyCode(p['payment_method'])}',
                          subtitle: _range.label,
                          query: 'payment_method=${p['payment_method']}&${_range.query}',
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: ViolaSpace.s8),
                Text(
                  'Money received including sales tax, before refunds. Item bars above use net sales (excluding tax).',
                  style: ViolaType.caption12.copyWith(color: ViolaColors.muted),
                ),
              ],
            ),
    );
    if (isPhoneWidth(context)) {
      return Column(children: [bestPanel, const SizedBox(height: ViolaSpace.s16), payPanel]);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(flex: 3, child: bestPanel),
          const SizedBox(width: ViolaSpace.s16),
          Expanded(flex: 2, child: payPanel),
        ]),
      ],
    );
  }

  // ------------------------------------------------------------ Sales summary

  Widget _salesView() {
    final sm = (_sales?['summary'] as Map<String, dynamic>?) ?? const {};
    final daily = (_sales?['daily_series'] as List? ?? []).cast<Map<String, dynamic>>();
    if (toInt(sm['order_count']) == 0 && daily.isEmpty) {
      return const EmptyStatePanel(
        icon: Icons.summarize_outlined,
        title: 'No sales in these dates',
        message: 'Pick a different date range.',
      );
    }
    Widget line(String label, dynamic paisa, {bool bold = false, bool muted = false, String? note}) => Padding(
          padding: const EdgeInsets.symmetric(vertical: ViolaSpace.s8),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(label, style: bold ? ViolaType.body16Bold : ViolaType.body14.copyWith(color: muted ? ViolaColors.muted : ViolaColors.ink)),
                    if (note != null) Text(note, style: ViolaType.caption12.copyWith(color: ViolaColors.muted)),
                  ],
                ),
              ),
              Text(formatPkr(paisa), style: bold ? ViolaType.amount16() : ViolaType.amount14(bold: false)),
            ],
          ),
        );

    final summaryPanel = ViolaPanel(
      title: 'Totals for ${_range.label}',
      child: Column(
        children: [
          line('Menu value of sold items', sm['gross_subtotal_paisa']),
          line('Discounts', -toInt(sm['total_discount_paisa'])),
          line('Refunds (before tax)', -toInt(sm['refund_pre_tax_paisa']), note: toInt(sm['refund_count']) == 1 ? '1 refund' : '${toInt(sm['refund_count'])} refunds'),
          const Divider(),
          line('Net sales', sm['net_sales_paisa'], bold: true, note: 'Excludes sales tax'),
          const Divider(),
          line('Sales tax collected (after refunds)', sm['net_tax_paisa'], muted: true),
          line('Total collected from customers', sm['total_collected_paisa'], muted: true),
          const Divider(),
          Row(
            children: [
              Expanded(child: Text(billCount(toInt(sm['order_count'])), style: ViolaType.body14Semi)),
              const SizedBox(width: ViolaSpace.s12),
              Text('Average bill ${formatPkr(sm['average_bill_paisa'])}', style: ViolaType.body14Semi),
            ],
          ),
          if (toInt(sm['demo_order_count']) > 0)
            Padding(
              padding: const EdgeInsets.only(top: ViolaSpace.s8),
              child: Text(
                'Sample data: ${toInt(sm['demo_order_count'])} of these bills are sample practice bills.',
                style: ViolaType.caption12.copyWith(color: ViolaColors.muted),
              ),
            ),
          const SizedBox(height: ViolaSpace.s8),
          Text((_sales?['definition'] ?? '').toString(), style: ViolaType.caption12.copyWith(color: ViolaColors.muted)),
        ],
      ),
    );

    final dailyPanel = ViolaPanel(
      title: 'By day',
      padding: EdgeInsets.zero,
      child: Column(
        children: [
          for (final d in daily.reversed) ...[
            InkWell(
              onTap: () => showBillsDialog(
                context,
                s,
                title: 'Bills on ${formatDayShort(d['business_date'])}',
                query: 'business_date=${d['business_date']}',
              ),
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
                            Text(formatDayShort(d['business_date']), style: ViolaType.body14Semi),
                            Text(billCount(toInt(d['order_count'])), style: ViolaType.caption12.copyWith(color: ViolaColors.muted)),
                          ],
                        ),
                      ),
                      Text(formatPkr(d['net_sales_paisa']), style: ViolaType.amount14()),
                      const Icon(Icons.chevron_right_outlined, size: 18, color: ViolaColors.muted),
                    ],
                  ),
                ),
              ),
            ),
            const Divider(height: 1),
          ],
        ],
      ),
    );

    if (isPhoneWidth(context)) {
      return Column(children: [summaryPanel, const SizedBox(height: ViolaSpace.s16), dailyPanel]);
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(child: summaryPanel),
        const SizedBox(width: ViolaSpace.s16),
        Expanded(child: dailyPanel),
      ],
    );
  }

  // ------------------------------------------------------------ Food cost

  Widget _costView() {
    final c = _cost ?? const {};
    final waste = (c['waste_by_ingredient'] as List? ?? []).cast<Map<String, dynamic>>();
    final pct = toDouble(c['food_cost_percent']);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ViolaPanel(
          title: 'Food cost for ${_range.label}',
          child: Column(
            children: [
              _kv('Net sales (excluding tax)', formatPkr(c['net_sales_paisa'])),
              _kv('Cost of ingredients used', formatPkr(c['cogs_paisa'])),
              _kv('Food cost', '${pct.toStringAsFixed(1)}% of net sales', bold: true),
              _kv('Waste recorded', formatPkr(c['total_waste_cost_paisa'])),
            ],
          ),
        ),
        const SizedBox(height: ViolaSpace.s16),
        ViolaPanel(
          title: 'Waste by ingredient',
          padding: EdgeInsets.zero,
          child: waste.isEmpty
              ? const Padding(
                  padding: EdgeInsets.all(ViolaSpace.s16),
                  child: Text('No waste recorded in these dates.', style: ViolaType.body14),
                )
              : Column(
                  children: [
                    for (final w in waste) ...[
                      ConstrainedBox(
                        constraints: const BoxConstraints(minHeight: 56),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: ViolaSpace.s16, vertical: ViolaSpace.s8),
                          child: Row(
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(w['ingredient_name'].toString(), style: ViolaType.body14Semi),
                                    Text(
                                      '${toInt(w['incidents'])} ${toInt(w['incidents']) == 1 ? 'entry' : 'entries'}',
                                      style: ViolaType.caption12.copyWith(color: ViolaColors.muted),
                                    ),
                                  ],
                                ),
                              ),
                              Text(formatPkr(w['waste_cost_paisa']), style: ViolaType.amount14()),
                            ],
                          ),
                        ),
                      ),
                      const Divider(height: 1),
                    ],
                  ],
                ),
        ),
      ],
    );
  }

  Widget _kv(String k, String v, {bool bold = false}) => Padding(
        padding: const EdgeInsets.symmetric(vertical: ViolaSpace.s8),
        child: Row(
          children: [
            Expanded(child: Text(k, style: bold ? ViolaType.body16Bold : ViolaType.body14)),
            const SizedBox(width: ViolaSpace.s12),
            Text(v, style: bold ? ViolaType.amount16() : ViolaType.amount14(bold: false)),
          ],
        ),
      );
}
