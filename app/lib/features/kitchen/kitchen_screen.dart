import 'dart:async';
import 'package:flutter/material.dart';
import 'package:viola_shared/viola_shared.dart';
import '../../core/format/labels.dart';
import '../../core/state/app_state.dart';
import '../../core/theme/viola_theme.dart';
import '../../core/widgets/common_widgets.dart';
import '../tables/screen_controls.dart';

/// A New or Preparing ticket waiting at least this long is flagged as overdue.
const int kKitchenOverdueMinutes = 10;

/// Waiting at least this many times the overdue threshold turns the warning red.
const int kKitchenCriticalFactor = 2;

const Duration _kPollEvery = Duration(seconds: 12);
const Duration _kTickEvery = Duration(seconds: 30);

const _stations = [
  ('all', 'All stations'),
  ('espresso_bar', 'Espresso bar'),
  ('hot_kitchen', 'Hot kitchen'),
  ('bakery', 'Bakery'),
];

const _columns = [
  ('new', 'New', 'No new tickets', Icons.inbox_outlined),
  ('preparing', 'Preparing', 'Nothing is being prepared', Icons.local_fire_department_outlined),
  ('ready', 'Ready', 'Nothing is waiting to be served', Icons.check_circle_outline),
];

/// One kitchen ticket: all items of one order that are in the same status.
class _Ticket {
  final String key;
  final int orderId;
  final String status;
  final String orderNumber;
  final String orderType;
  final String? tableNumber;
  final List<Map<String, dynamic>> items;
  final int baseWaitSeconds;

  _Ticket({
    required this.key,
    required this.orderId,
    required this.status,
    required this.orderNumber,
    required this.orderType,
    required this.tableNumber,
    required this.items,
    required this.baseWaitSeconds,
  });
}

class KitchenScreen extends StatefulWidget {
  final ViolaAppState state;
  const KitchenScreen({super.key, required this.state});

  @override
  State<KitchenScreen> createState() => _KitchenScreenState();
}

class _KitchenScreenState extends State<KitchenScreen> {
  String _station = 'all';
  String _segment = 'new';
  List<Map<String, dynamic>> _items = [];
  bool _loading = true;
  String? _loadError;
  DateTime _fetchedAt = DateTime.now();
  DateTime _now = DateTime.now();
  int _requestSeq = 0;
  int _lastTick = 0;
  final Set<String> _busy = {};
  final Map<String, String> _cardErrors = {};
  Timer? _pollTimer;
  Timer? _clockTimer;
  bool _isVisible = true;

  @override
  void initState() {
    super.initState();
    _lastTick = widget.state.realtimeTick;
    widget.state.addListener(_onAppState);
    _load();
    _pollTimer = Timer.periodic(_kPollEvery, (_) {
      if (_isVisible) _load(silent: true);
    });
    _clockTimer = Timer.periodic(_kTickEvery, (_) {
      if (mounted && _isVisible) setState(() => _now = DateTime.now());
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final visible = TickerMode.valuesOf(context).enabled;
    if (visible && !_isVisible) {
      _load(silent: true);
    }
    _isVisible = visible;
  }

  @override
  void dispose() {
    widget.state.removeListener(_onAppState);
    _pollTimer?.cancel();
    _clockTimer?.cancel();
    super.dispose();
  }

  void _onAppState() {
    if (widget.state.realtimeTick != _lastTick) {
      _lastTick = widget.state.realtimeTick;
      _load(silent: true);
    }
  }

  Future<void> _load({bool silent = false}) async {
    final seq = ++_requestSeq;
    final station = _station;
    if (!silent) {
      setState(() {
        _loading = true;
        _loadError = null;
      });
    }
    try {
      final res = await widget.state.api.get('/api/kitchen/tickets?station=$station');
      if (!mounted || seq != _requestSeq) return;
      setState(() {
        _items = (res['tickets'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();
        _fetchedAt = DateTime.now();
        _now = _fetchedAt;
        _loadError = null;
        _loading = false;
      });
    } catch (e) {
      if (!mounted || seq != _requestSeq) return;
      setState(() {
        // A failed background refresh keeps the last good queue on screen.
        if (!silent || _items.isEmpty) _loadError = errorText(e);
        _loading = false;
      });
    }
  }

  List<_Ticket> _tickets(String status) {
    final groups = <String, List<Map<String, dynamic>>>{};
    for (final it in _items) {
      if (it['kitchen_status']?.toString() != status) continue;
      groups.putIfAbsent('${it['order_id']}|$status', () => []).add(it);
    }
    final out = groups.entries.map((e) {
      final first = e.value.first;
      final wait = e.value.map((i) => toInt(i['wait_seconds'])).reduce((a, b) => a > b ? a : b);
      return _Ticket(
        key: e.key,
        orderId: toInt(first['order_id']),
        status: status,
        orderNumber: first['order_number']?.toString() ?? '',
        orderType: first['order_type']?.toString() ?? '',
        tableNumber: first['table_number']?.toString(),
        items: e.value,
        baseWaitSeconds: wait,
      );
    }).toList();
    out.sort((a, b) => b.baseWaitSeconds.compareTo(a.baseWaitSeconds));
    return out;
  }

  Duration _wait(_Ticket t) => Duration(seconds: t.baseWaitSeconds) + _now.difference(_fetchedAt);

  Future<void> _setStatus(_Ticket t, String next, {String? undoFrom}) async {
    setState(() {
      _busy.add(t.key);
      _cardErrors.remove(t.key);
    });
    var updated = 0;
    try {
      for (final it in t.items) {
        await widget.state.api.patch('/api/kitchen/items/${it['id']}/status', {'kitchen_status': next});
        updated++;
      }
      if (mounted && undoFrom != null) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: Text('${t.orderNumber} marked ${prettyCode(next).toLowerCase()}.'),
              action: SnackBarAction(
                label: 'Undo',
                textColor: Colors.white,
                onPressed: () => _setStatus(t, undoFrom),
              ),
            ),
          );
      }
    } catch (e) {
      if (mounted) {
        setState(() => _cardErrors[t.key] = updated > 0
            ? 'Some items updated before an error occurred: ${errorText(e)}'
            : errorText(e));
      }
    }
    if (mounted) setState(() => _busy.remove(t.key));
    await _load(silent: true);
  }

  Future<void> _advance(_Ticket t) {
    final next = switch (t.status) {
      'new' => 'preparing',
      'preparing' => 'ready',
      _ => 'served',
    };
    return _setStatus(t, next, undoFrom: t.status);
  }

  Future<void> _stepBack(_Ticket t) => _setStatus(
        t,
        switch (t.status) {
          'ready' => 'preparing',
          _ => 'new',
        },
      );

  @override
  Widget build(BuildContext context) {
    final phone = isPhoneWidth(context);
    final gutter = pageGutter(context);
    final counts = {for (final c in _columns) c.$1: _tickets(c.$1).length};
    final total = counts.values.fold<int>(0, (a, b) => a + b);

    return Padding(
      padding: EdgeInsets.fromLTRB(gutter, gutter, gutter, phone ? ViolaSpace.s8 : gutter),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          PageHeader(
            title: 'Kitchen',
            subtitle: _loading
                ? 'Loading the queue'
                : '${_station == 'all' ? '' : '${prettyCode(_station)}: '}'
                    '$total open ticket${total == 1 ? '' : 's'}. Updated ${formatTimePkt(_fetchedAt.toUtc().toIso8601String())}.',
            actions: [
              OutlinedButton.icon(
                onPressed: _loading ? null : () => _load(),
                icon: const Icon(Icons.refresh_outlined, size: 20),
                label: const Text('Refresh'),
              ),
            ],
          ),
          const SizedBox(height: ViolaSpace.s16),
          _stationFilter(phone),
          const SizedBox(height: ViolaSpace.s16),
          if (phone && !_loading && _loadError == null) ...[
            ViolaSectionSelector<String>(
              label: 'Status',
              value: _segment,
              stacked: true,
              options: [for (final c in _columns) SectionOption(c.$1, c.$2, count: counts[c.$1])],
              onChanged: (v) => setState(() => _segment = v),
            ),
            const SizedBox(height: ViolaSpace.s12),
          ],
          Expanded(child: _body(phone)),
        ],
      ),
    );
  }

  Widget _stationFilter(bool phone) {
    if (phone) {
      return DropdownButtonFormField<String>(
        key: ValueKey('station-$_station'),
        initialValue: _station,
        isExpanded: true,
        decoration: const InputDecoration(labelText: 'Station'),
        items: [for (final s in _stations) DropdownMenuItem(value: s.$1, child: Text(s.$2))],
        onChanged: (v) {
          if (v == null) return;
          setState(() => _station = v);
          _load();
        },
      );
    }
    return Wrap(
      spacing: ViolaSpace.s8,
      runSpacing: ViolaSpace.s8,
      children: [
        for (final s in _stations)
          ChoiceChip(
            materialTapTargetSize: MaterialTapTargetSize.padded,
            padding: const EdgeInsets.symmetric(horizontal: ViolaSpace.s12, vertical: ViolaSpace.s8),
            label: Text(s.$2),
            selected: _station == s.$1,
            onSelected: (_) {
              setState(() => _station = s.$1);
              _load();
            },
          ),
      ],
    );
  }

  Widget _body(bool phone) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_loadError != null) return ErrorRetryPanel(message: _loadError!, onRetry: _load);
    if (phone) {
      final col = _columns.firstWhere((c) => c.$1 == _segment);
      return _columnList(col);
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < _columns.length; i++) ...[
          if (i > 0) const SizedBox(width: ViolaSpace.s16),
          Expanded(child: _desktopColumn(_columns[i])),
        ],
      ],
    );
  }

  Widget _desktopColumn((String, String, String, IconData) col) {
    final tickets = _tickets(col.$1);
    return Container(
      decoration: BoxDecoration(
        color: ViolaColors.surfaceSubtle,
        borderRadius: BorderRadius.circular(ViolaRadius.md),
        border: Border.all(color: ViolaColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.all(ViolaSpace.s12),
            child: Row(
              children: [
                Icon(col.$4, size: 20, color: ViolaColors.muted),
                const SizedBox(width: ViolaSpace.s8),
                Expanded(child: Text(col.$2, style: ViolaType.body16Bold)),
                Text('${tickets.length}', style: ViolaType.amount16()),
              ],
            ),
          ),
          const Divider(),
          Expanded(child: _columnList(col, tickets: tickets, inColumn: true)),
        ],
      ),
    );
  }

  Widget _columnList(
    (String, String, String, IconData) col, {
    List<_Ticket>? tickets,
    bool inColumn = false,
  }) {
    final list = tickets ?? _tickets(col.$1);
    if (list.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(ViolaSpace.s16),
        child: EmptyStatePanel(
          icon: col.$4,
          title: col.$3,
          message: _station == 'all'
              ? 'Orders sent from the till or tables appear here by themselves.'
              : 'Nothing for ${prettyCode(_station)} right now.',
        ),
      );
    }
    final listView = ListView.separated(
      padding: EdgeInsets.all(inColumn ? ViolaSpace.s12 : 0),
      itemCount: list.length,
      separatorBuilder: (_, __) => const SizedBox(height: ViolaSpace.s12),
      itemBuilder: (_, i) => _ticketCard(list[i]),
    );
    return inColumn ? listView : RefreshIndicator(onRefresh: _load, child: listView);
  }

  Widget _ticketCard(_Ticket t) {
    final wait = _wait(t);
    final mins = wait.inMinutes;
    final tracksOverdue = t.status == 'new' || t.status == 'preparing';
    final overdue = tracksOverdue && mins >= kKitchenOverdueMinutes;
    final critical = tracksOverdue && mins >= kKitchenOverdueMinutes * kKitchenCriticalFactor;
    final waitColor = critical
        ? ViolaColors.danger
        : overdue
            ? ViolaColors.warning
            : ViolaColors.muted;
    final waitText = overdue ? 'Overdue ${formatWait(wait)}' : 'Waiting ${formatWait(wait)}';
    final busy = _busy.contains(t.key);
    final error = _cardErrors[t.key];
    final stations = t.items.map((i) => i['kitchen_station']?.toString() ?? '').where((s) => s.isNotEmpty).toSet();
    final customer = (t.items.first['customer_name'] ?? '').toString().trim();
    final place = t.tableNumber != null && t.tableNumber!.isNotEmpty
        ? '${prettyCode(t.orderType)} • Table ${t.tableNumber}'
        : [prettyCode(t.orderType), if (customer.isNotEmpty) customer].join(' • ');
    final (label, icon) = switch (t.status) {
      'new' => ('Start preparing', Icons.play_arrow_outlined),
      'preparing' => ('Mark ready', Icons.check_outlined),
      _ => ('Mark served', Icons.done_all_outlined),
    };

    return Container(
      padding: const EdgeInsets.all(ViolaSpace.s16),
      decoration: BoxDecoration(
        color: ViolaColors.surface,
        borderRadius: BorderRadius.circular(ViolaRadius.md),
        border: Border.all(
          color: critical
              ? ViolaColors.danger
              : overdue
                  ? ViolaColors.warning
                  : ViolaColors.border,
          width: overdue ? 2 : 1,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(t.orderNumber, style: ViolaType.body16Bold, maxLines: 1, overflow: TextOverflow.ellipsis),
          Text(place, style: ViolaType.body14.copyWith(color: ViolaColors.muted)),
          const SizedBox(height: ViolaSpace.s4),
          Row(
            children: [
              Icon(overdue ? Icons.warning_amber_outlined : Icons.timer_outlined, size: 18, color: waitColor),
              const SizedBox(width: ViolaSpace.s4),
              Expanded(
                child: Text(
                  waitText,
                  style: ViolaType.body14Bold.copyWith(color: waitColor),
                ),
              ),
            ],
          ),
          const Divider(height: ViolaSpace.s24),
          for (var i = 0; i < t.items.length; i++) ...[
            if (i > 0) const SizedBox(height: ViolaSpace.s12),
            _itemLine(t.items[i], showStation: _station == 'all' && stations.length > 1),
          ],
          if (error != null) ...[
            const SizedBox(height: ViolaSpace.s12),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(Icons.error_outline, size: 18, color: ViolaColors.danger),
                const SizedBox(width: ViolaSpace.s8),
                Expanded(child: Text(error, style: ViolaType.body14Semi.copyWith(color: ViolaColors.danger))),
              ],
            ),
          ],
          const SizedBox(height: ViolaSpace.s16),
          if (widget.state.hasPerm(Permissions.kitchenUpdateStatus))
            LayoutBuilder(
              builder: (context, c) {
                final narrowCard = c.maxWidth < 260 && t.status != 'new';
                return Row(
                  children: [
                    if (t.status != 'new') ...[
                      SizedBox(
                        height: 52,
                        child: narrowCard
                            ? OutlinedButton(
                                style: OutlinedButton.styleFrom(minimumSize: const Size(52, 52), padding: EdgeInsets.zero),
                                onPressed: busy ? null : () => _stepBack(t),
                                child: const Tooltip(message: 'Step back', child: Icon(Icons.undo_outlined, size: 20)),
                              )
                            : OutlinedButton.icon(
                                onPressed: busy ? null : () => _stepBack(t),
                                icon: const Icon(Icons.undo_outlined, size: 18),
                                label: const Text('Back'),
                              ),
                      ),
                      const SizedBox(width: ViolaSpace.s8),
                    ],
                    Expanded(
                      child: SizedBox(
                        height: 52,
                        child: ElevatedButton.icon(
                          style: ElevatedButton.styleFrom(
                            padding: const EdgeInsets.symmetric(horizontal: ViolaSpace.s12),
                            textStyle: ViolaType.body14Semi,
                          ),
                          onPressed: busy ? null : () => _advance(t),
                          icon: busy
                              ? const SizedBox(
                                  width: 20,
                                  height: 20,
                                  child: CircularProgressIndicator(strokeWidth: 2, color: ViolaColors.muted),
                                )
                              : Icon(icon, size: 20),
                          label: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
                        ),
                      ),
                    ),
                  ],
                );
              },
            ),
        ],
      ),
    );
  }

  Widget _itemLine(Map<String, dynamic> it, {required bool showStation}) {
    final variant = (it['variant_name']?.toString() ?? '').trim();
    final mods = (it['modifiers_json'] as List<dynamic>? ?? [])
        .map((m) => m is Map ? (m['name'] ?? '').toString() : m.toString())
        .where((m) => m.isNotEmpty)
        .join(', ');
    final notes = (it['notes']?.toString() ?? '').trim();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '${it['quantity']} × ${it['item_name']}${variant.isEmpty ? '' : ' ($variant)'}',
          style: ViolaType.body16Bold,
        ),
        if (mods.isNotEmpty) Text('+ $mods', style: ViolaType.body14),
        if (notes.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: ViolaSpace.s4),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(Icons.sticky_note_2_outlined, size: 18, color: ViolaColors.warning),
                const SizedBox(width: ViolaSpace.s4),
                Expanded(child: Text('Note: $notes', style: ViolaType.body14Semi.copyWith(color: ViolaColors.warning))),
              ],
            ),
          ),
        if (showStation)
          Text(prettyCode(it['kitchen_station']), style: ViolaType.caption12),
      ],
    );
  }
}
