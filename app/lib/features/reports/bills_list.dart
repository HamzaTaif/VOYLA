import 'package:flutter/material.dart';
import 'package:viola_shared/viola_shared.dart';
import '../../core/format/labels.dart';
import '../../core/state/app_state.dart';
import '../../core/theme/viola_theme.dart';
import '../../core/widgets/common_widgets.dart';

/// Bills behind a number on a report or chart. [query] is passed to `/api/reports/orders`
/// (for example `business_date=2026-12-05&hour=14`), so the list always matches the figure clicked.
/// Picking a bill opens its receipt in Sales.
Future<void> showBillsDialog(
  BuildContext context,
  ViolaAppState state, {
  required String title,
  String? subtitle,
  required String query,
}) {
  final phone = isPhoneWidth(context);
  final body = _BillsBody(state: state, title: title, subtitle: subtitle, query: query);
  return showDialog<void>(
    context: context,
    builder: (ctx) => phone
        ? Dialog.fullscreen(child: SafeArea(child: body))
        : Dialog(
            insetPadding: const EdgeInsets.all(ViolaSpace.s24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 640, maxHeight: 640),
              child: body,
            ),
          ),
  );
}

class _BillsBody extends StatefulWidget {
  final ViolaAppState state;
  final String title;
  final String? subtitle;
  final String query;
  const _BillsBody({required this.state, required this.title, required this.subtitle, required this.query});

  @override
  State<_BillsBody> createState() => _BillsBodyState();
}

class _BillsBodyState extends State<_BillsBody> {
  List<Map<String, dynamic>>? _rows;
  String? _error;
  bool _loading = true;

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
      final res = await widget.state.api.get('/api/reports/orders?${widget.query}');
      _rows = (res['orders'] as List? ?? []).cast<Map<String, dynamic>>();
    } catch (e) {
      _error = friendlyError(e);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final rows = _rows ?? const <Map<String, dynamic>>[];
    final net = rows.fold<int>(0, (a, r) => a + toInt(r['net_sales_paisa']));
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(ViolaSpace.s16, ViolaSpace.s16, ViolaSpace.s8, ViolaSpace.s8),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Semantics(header: true, child: Text(widget.title, style: ViolaType.title20)),
                    if (widget.subtitle != null)
                      Text(widget.subtitle!, style: ViolaType.body14.copyWith(color: ViolaColors.muted)),
                    if (!_loading && _error == null)
                      Padding(
                        padding: const EdgeInsets.only(top: ViolaSpace.s4),
                        child: Text(
                          '${rows.length} ${rows.length == 1 ? 'bill' : 'bills'} • Net sales on these bills ${formatPkr(net)}',
                          style: ViolaType.body14Semi,
                        ),
                      ),
                  ],
                ),
              ),
              IconButton(
                tooltip: 'Close',
                constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
                onPressed: () => Navigator.pop(context),
                icon: const Icon(Icons.close_outlined),
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : _error != null
                  ? ErrorRetryPanel(message: _error!, onRetry: _load)
                  : rows.isEmpty
                      ? const EmptyStatePanel(
                          icon: Icons.receipt_long_outlined,
                          title: 'No bills',
                          message: 'No paid bills match this selection.',
                        )
                      : ListView.separated(
                          itemCount: rows.length,
                          separatorBuilder: (_, __) => const Divider(height: 1),
                          itemBuilder: (_, i) => _BillRow(
                            row: rows[i],
                            onOpen: () {
                              Navigator.pop(context);
                              widget.state.openScreen('pos', args: {'order_id': rows[i]['id']});
                            },
                          ),
                        ),
        ),
      ],
    );
  }
}

class _BillRow extends StatelessWidget {
  final Map<String, dynamic> row;
  final VoidCallback onOpen;
  const _BillRow({required this.row, required this.onOpen});

  @override
  Widget build(BuildContext context) {
    final number = (row['invoice_number'] ?? row['order_number']).toString();
    final methods = (row['payment_methods'] ?? '').toString().split(',').where((e) => e.isNotEmpty).map(prettyCode).join(', ');
    final refunded = toInt(row['refunded_paisa']);
    final type = OrderType.fromCode((row['order_type'] ?? 'takeaway').toString()).label;
    final parts = [
      '${formatDay(row['business_date'])}, ${formatTimePkt(row['completed_at'])}',
      type,
      if (methods.isNotEmpty) methods,
      if (row['is_demo'] == true) 'Sample',
    ];
    return InkWell(
      onTap: onOpen,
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
                    Text(number, style: ViolaType.body14Semi),
                    Text(parts.join(' • '), style: ViolaType.caption12.copyWith(color: ViolaColors.muted)),
                    if (refunded > 0)
                      Text('Refunded ${formatPkr(refunded)}', style: ViolaType.caption12Semi.copyWith(color: ViolaColors.warning)),
                  ],
                ),
              ),
              const SizedBox(width: ViolaSpace.s12),
              Text(formatPkr(row['total_paisa']), style: ViolaType.amount14()),
              const SizedBox(width: ViolaSpace.s4),
              const Icon(Icons.chevron_right_outlined, size: 20, color: ViolaColors.muted),
            ],
          ),
        ),
      ),
    );
  }
}
