import 'package:flutter/material.dart';
import 'package:viola_shared/viola_shared.dart';
import '../../core/format/labels.dart';
import '../../core/state/app_state.dart';
import '../../core/theme/viola_theme.dart';
import '../../core/widgets/common_widgets.dart';
import 'screen_controls.dart';

const _sections = [
  SectionOption('floor', 'Floor'),
  SectionOption('reservations', 'Reservations'),
  SectionOption('waitlist', 'Waitlist'),
];

/// Lists tiles in this order; the label is what staff see.
enum _Seat { free, occupied, needsBill, reserved, joined }

String _seatLabel(_Seat s) => switch (s) {
      _Seat.free => 'Free',
      _Seat.occupied => 'Occupied',
      _Seat.needsBill => 'Needs bill',
      _Seat.reserved => 'Reserved',
      _Seat.joined => 'Joined',
    };

List<Map<String, dynamic>> _rows(Map<String, dynamic> res, String key) =>
    (res[key] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();

String _dayOf(dynamic iso) {
  final t = iso == null ? null : DateTime.tryParse(iso.toString());
  return t == null ? '' : PktTime.formatDate(t);
}

class TablesScreen extends StatefulWidget {
  final ViolaAppState state;
  const TablesScreen({super.key, required this.state});

  @override
  State<TablesScreen> createState() => _TablesScreenState();
}

class _TablesScreenState extends State<TablesScreen> {
  String _section = 'floor';
  String _filter = 'all';
  String _resDay = todayPkt();

  List<Map<String, dynamic>> _tables = [];
  List<Map<String, dynamic>> _reservations = [];
  List<Map<String, dynamic>> _waitlist = [];
  List<Map<String, dynamic>> _menuItems = [];
  Set<int> _ordersInKitchen = {};
  bool _kitchenKnown = false;

  bool _loading = true;
  String? _loadError;
  String? _sectionNotice;

  /// Bumped after every data load so an open table record refreshes itself.
  final ValueNotifier<int> _dataVersion = ValueNotifier<int>(0);
  int _lastTick = 0;
  int _lastNavId = 0;
  Map<String, dynamic>? _pendingNav;

  bool get _canOperate => widget.state.hasPerm(Permissions.tablesOperate);
  bool get _canBook => widget.state.hasPerm(Permissions.reservationsManage);

  @override
  void initState() {
    super.initState();
    _lastTick = widget.state.realtimeTick;
    widget.state.addListener(_onAppState);
    widget.state.navRequest.addListener(_onNav);
    _load();
    _onNav();
  }

  @override
  void dispose() {
    widget.state.removeListener(_onAppState);
    widget.state.navRequest.removeListener(_onNav);
    _dataVersion.dispose();
    super.dispose();
  }

  void _onAppState() {
    if (widget.state.realtimeTick != _lastTick) {
      _lastTick = widget.state.realtimeTick;
      _load(silent: true);
    }
  }

  void _onNav() {
    final req = widget.state.navRequest.value;
    if (req == null || req.screen != 'tables' || req.id == _lastNavId) return;
    _lastNavId = req.id;
    if (req.section == 'reservations' || req.section == 'waitlist' || req.section == 'floor') {
      setState(() => _section = req.section!);
    }
    if (req.args['table_id'] != null || req.args['order_id'] != null) {
      _pendingNav = req.args;
      if (!_loading) _runPendingNav();
    }
  }

  Future<void> _runPendingNav() async {
    final args = _pendingNav;
    if (args == null || !mounted) return;
    _pendingNav = null;
    int? tableId = args['table_id'] == null ? null : toInt(args['table_id']);
    if (tableId == null && args['order_id'] != null) {
      final orderId = toInt(args['order_id']);
      final hit = _tables.where((t) => toInt(t['current_order_id']) == orderId).firstOrNull;
      if (hit != null) {
        tableId = toInt(hit['id']);
      } else {
        try {
          final res = await widget.state.api.get('/api/orders/$orderId');
          final o = res['order'];
          if (o is Map && o['table_id'] != null) tableId = toInt(o['table_id']);
        } catch (_) {}
      }
    }
    if (!mounted) return;
    if (tableId == null || _tableById(tableId) == null) {
      setState(() => _sectionNotice = 'That order is not on a table right now.');
      return;
    }
    setState(() {
      _section = 'floor';
      _sectionNotice = null;
    });
    _openTable(tableId);
  }

  Future<void> _load({bool silent = false}) async {
    final api = widget.state.api;
    if (!silent) {
      setState(() {
        _loading = true;
        _loadError = null;
      });
    }
    try {
      final cachedMenuItems = (widget.state.cachedMenu?['items'] as List<dynamic>?)
          ?.cast<Map<String, dynamic>>();
      final needMenu = _menuItems.isEmpty && (cachedMenuItems == null || cachedMenuItems.isEmpty);

      final tablesFut = api.get('/api/tables');
      final resFut = api.get('/api/reservations');
      final waitFut = api.get('/api/waitlist');
      final kitchenFut = api.get('/api/kitchen/tickets').then<Map<String, dynamic>?>((v) => v).catchError((_) => null);
      final menuFut = needMenu
          ? api.get('/api/menu').then<Map<String, dynamic>?>((v) => v).catchError((_) => null)
          : Future<Map<String, dynamic>?>.value(null);

      final tablesRes = await tablesFut;
      final reservationsRes = await resFut;
      final waitlistRes = await waitFut;
      final kitchenRes = await kitchenFut;
      final menuRes = await menuFut;

      final inKitchen = kitchenRes == null
          ? <int>{}
          : _rows(kitchenRes, 'tickets').map((t) => toInt(t['order_id'])).toSet();
      final known = kitchenRes != null;
      final menu = menuRes != null
          ? _rows(menuRes, 'items')
          : (cachedMenuItems ?? _menuItems);

      if (!mounted) return;
      setState(() {
        _tables = _rows(tablesRes, 'tables');
        _reservations = _rows(reservationsRes, 'reservations');
        _waitlist = _rows(waitlistRes, 'waitlist');
        _menuItems = menu;
        _ordersInKitchen = inKitchen;
        _kitchenKnown = known;
        _loadError = null;
        _loading = false;
      });
      _dataVersion.value++;
      _runPendingNav();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        if (!silent || _tables.isEmpty) _loadError = errorText(e);
        _loading = false;
      });
    }
  }

  // ---------------------------------------------------------------- helpers

  Map<String, dynamic>? _tableById(int id) => _tables.where((t) => toInt(t['id']) == id).firstOrNull;

  String _tableName(Map<String, dynamic> t) {
    final raw = (t['table_number'] ?? '').toString().trim();
    if (raw.isEmpty) return 'Table';
    return RegExp(r'^\d+$').hasMatch(raw) ? 'Table $raw' : raw;
  }

  String _tableOption(Map<String, dynamic> t) =>
      '${_tableName(t)} · ${t['floor_area']} · ${t['capacity']} seats';

  bool _hasOrder(Map<String, dynamic> t) => t['current_order_id'] != null;

  List<Map<String, dynamic>> _childrenOf(Map<String, dynamic> t) =>
      _tables.where((c) => toInt(c['joined_with_table_id']) == toInt(t['id'])).toList();

  _Seat _seatOf(Map<String, dynamic> t) {
    final status = t['status']?.toString() ?? 'available';
    if (status == 'joined') return _Seat.joined;
    if (_hasOrder(t)) {
      final billable = _kitchenKnown &&
          t['order_status']?.toString() == 'open' &&
          toInt(t['total_paisa']) > 0 &&
          !_ordersInKitchen.contains(toInt(t['current_order_id']));
      return billable ? _Seat.needsBill : _Seat.occupied;
    }
    if (status == 'occupied') return _Seat.occupied;
    if (status == 'reserved') return _Seat.reserved;
    return _Seat.free;
  }

  Widget _seatPill(_Seat s) {
    final (fg, bg, border) = switch (s) {
      _Seat.free => (ViolaColors.success, ViolaColors.successBg, ViolaColors.successBorder),
      _Seat.occupied => (ViolaColors.ink, ViolaColors.surfaceSubtle, ViolaColors.borderStrong),
      _Seat.needsBill => (ViolaColors.warning, ViolaColors.warningBg, ViolaColors.warningBorder),
      _Seat.reserved => (ViolaColors.primary, ViolaColors.primaryTint, ViolaColors.primaryBorder),
      _Seat.joined => (ViolaColors.muted, ViolaColors.surface, ViolaColors.border),
    };
    return StatusPill(label: _seatLabel(s), fg: fg, bg: bg, borderColor: border);
  }

  List<Map<String, dynamic>> _freeTables({int? except}) => _tables
      .where((t) => toInt(t['id']) != except && t['status'] == 'available' && !_hasOrder(t))
      .toList();

  List<Map<String, dynamic>> _reservationsFor(int tableId) =>
      _reservations.where((r) => toInt(r['table_id']) == tableId && r['status'] == 'confirmed').toList();

  Widget _stepper(int value, int min, int max, ValueChanged<int> onChanged, {String label = 'Count'}) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton(
          tooltip: 'Fewer $label',
          onPressed: value > min ? () => onChanged(value - 1) : null,
          icon: const Icon(Icons.remove_circle_outline),
        ),
        SizedBox(width: 32, child: Text('$value', textAlign: TextAlign.center, style: ViolaType.amount16())),
        IconButton(
          tooltip: 'More $label',
          onPressed: value < max ? () => onChanged(value + 1) : null,
          icon: const Icon(Icons.add_circle_outline),
        ),
      ],
    );
  }

  // ---------------------------------------------------------------- actions

  Future<void> _openTable(int tableId) async {
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (_) => _TableRecord(parent: this, tableId: tableId),
    );
  }

  /// Start an order on a table, or add items to its open order.
  Future<String?> _addItems(Map<String, dynamic> table) async {
    final qty = <int, int>{};
    final hasOrder = _hasOrder(table);
    final guests = TextEditingController(text: '${toInt(table['guest_count'], 2).clamp(1, 30)}');
    final search = TextEditingController();
    final items = _menuItems.where((i) => i['is_active'] != false).toList();
    final ok = await showViolaForm(
      context,
      title: hasOrder ? 'Add items to ${_tableName(table)}' : 'Start order for ${_tableName(table)}',
      subtitle: 'Items are sent to the kitchen straight away.',
      confirmLabel: 'Send to kitchen',
      fullScreenOnPhone: true,
      maxWidth: 560,
      builder: (ctx, refresh, submit) {
        final q = search.text.trim().toLowerCase();
        final shown = items.where((i) => q.isEmpty || i['name'].toString().toLowerCase().contains(q)).toList();
        final picked = qty.values.fold<int>(0, (a, b) => a + b);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (!hasOrder) ...[
              TextField(
                controller: guests,
                autofocus: true,
                keyboardType: TextInputType.number,
                textInputAction: TextInputAction.next,
                decoration: const InputDecoration(labelText: 'Guests at the table'),
              ),
              const SizedBox(height: ViolaSpace.s12),
            ],
            TextField(
              controller: search,
              autofocus: hasOrder,
              decoration: InputDecoration(
                labelText: 'Search the menu',
                prefixIcon: const Icon(Icons.search_outlined),
                suffixIcon: search.text.isEmpty
                    ? null
                    : IconButton(
                        tooltip: 'Clear search',
                        onPressed: () {
                          search.clear();
                          refresh();
                        },
                        icon: const Icon(Icons.close_outlined),
                      ),
              ),
              onChanged: (_) => refresh(),
            ),
            const SizedBox(height: ViolaSpace.s12),
            if (items.isEmpty)
              Text('The menu could not be loaded. Close this and try again.',
                  style: ViolaType.body14.copyWith(color: ViolaColors.muted))
            else if (shown.isEmpty)
              Text('No menu item matches "${search.text.trim()}".',
                  style: ViolaType.body14.copyWith(color: ViolaColors.muted))
            else
              for (final it in shown)
                Builder(builder: (_) {
                  final id = toInt(it['id']);
                  final n = qty[id] ?? 0;
                  final soldOut = it['is_sold_out'] == true;
                  return Container(
                    padding: const EdgeInsets.symmetric(vertical: ViolaSpace.s4),
                    decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: ViolaColors.border))),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(it['name'].toString(), style: ViolaType.body14Semi),
                              Text(
                                soldOut ? 'Sold out' : formatPkr(it['base_price_paisa']),
                                style: ViolaType.caption12.copyWith(
                                  color: soldOut ? ViolaColors.warning : ViolaColors.muted,
                                ),
                              ),
                            ],
                          ),
                        ),
                        _stepper(
                          n,
                          0,
                          soldOut ? n : 50,
                          (v) {
                            qty[id] = v;
                            refresh();
                          },
                          label: it['name'].toString(),
                        ),
                      ],
                    ),
                  );
                }),
            const SizedBox(height: ViolaSpace.s12),
            Text(
              picked == 0 ? 'No items chosen yet.' : '$picked item${picked == 1 ? '' : 's'} chosen.',
              style: ViolaType.body14Semi,
            ),
          ],
        );
      },
      onSubmit: () async {
        final lines = qty.entries
            .where((e) => e.value > 0)
            .map((e) => {'menu_item_id': e.key, 'quantity': e.value})
            .toList();
        if (lines.isEmpty) return 'Choose at least one item.';
        if (hasOrder) {
          await widget.state.api.post('/api/orders/${table['current_order_id']}/items', {'items': lines});
        } else {
          final g = int.tryParse(guests.text.trim());
          if (g == null || g < 1) return 'Enter how many guests are at the table.';
          await widget.state.api.post('/api/orders', {
            'branch_id': widget.state.activeBranchId,
            'order_type': 'dine_in',
            'order_source': 'counter',
            'table_id': table['id'],
            'guest_count': g,
            'items': lines,
          });
        }
        return null;
      },
    );
    guests.dispose();
    search.dispose();
    if (!ok) return null;
    await _load(silent: true);
    return hasOrder ? 'Items sent to the kitchen.' : 'Order started and sent to the kitchen.';
  }

  Future<String?> _moveTable(Map<String, dynamic> from) async {
    final options = _freeTables(except: toInt(from['id']));
    if (options.isEmpty) {
      await showViolaForm(
        context,
        title: 'Move ${_tableName(from)}',
        builder: (_, __, ___) => Text(
          'There is no free table to move this order to. Free a table first.',
          style: ViolaType.body14,
        ),
      );
      return null;
    }
    var target = toInt(options.first['id']);
    final ok = await showViolaForm(
      context,
      title: 'Move ${_tableName(from)}',
      subtitle: 'The open order moves to the table you pick.',
      confirmLabel: 'Move order',
      builder: (_, __, ___) => DropdownButtonFormField<int>(
        initialValue: target,
        isExpanded: true,
        decoration: const InputDecoration(labelText: 'Move to'),
        items: [for (final t in options) DropdownMenuItem(value: toInt(t['id']), child: Text(_tableOption(t)))],
        onChanged: (v) => target = v ?? target,
      ),
      onSubmit: () async {
        await widget.state.api.post('/api/tables/${from['id']}/move-order', {'to_table_id': target});
        return null;
      },
    );
    if (!ok) return null;
    final name = _tableById(target);
    await _load(silent: true);
    return 'Order moved to ${name == null ? 'the new table' : _tableName(name)}.';
  }

  Future<String?> _joinTables(Map<String, dynamic> primary) async {
    final options = _freeTables(except: toInt(primary['id']));
    if (options.isEmpty) {
      await showViolaForm(
        context,
        title: 'Join tables with ${_tableName(primary)}',
        builder: (_, __, ___) => Text('No other table is free to join.', style: ViolaType.body14),
      );
      return null;
    }
    final picked = <int>{};
    final ok = await showViolaForm(
      context,
      title: 'Join tables with ${_tableName(primary)}',
      subtitle: 'Choose the free tables to push together.',
      confirmLabel: 'Join tables',
      builder: (_, refresh, __) => Column(
        children: [
          for (final t in options)
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              title: Text(_tableOption(t), style: ViolaType.body14),
              value: picked.contains(toInt(t['id'])),
              onChanged: (v) {
                if (v == true) {
                  picked.add(toInt(t['id']));
                } else {
                  picked.remove(toInt(t['id']));
                }
                refresh();
              },
            ),
        ],
      ),
      onSubmit: () async {
        if (picked.isEmpty) return 'Choose at least one table to join.';
        await widget.state.api.post('/api/tables/join', {
          'primary_table_id': primary['id'],
          'secondary_table_ids': picked.toList(),
        });
        return null;
      },
    );
    if (!ok) return null;
    await _load(silent: true);
    return 'Tables joined with ${_tableName(primary)}.';
  }

  Future<void> _unjoin(Map<String, dynamic> t) async {
    await widget.state.api.post('/api/tables/${t['id']}/unjoin');
    await _load(silent: true);
  }

  /// Preview how the bill can be split (evenly or by item). Payment is taken at the till.
  Future<void> _splitBill(Map<String, dynamic> table, Map<String, dynamic> order) async {
    final orderItems = (order['items'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();
    var mode = 'even';
    var guests = toInt(order['guest_count'], 2).clamp(2, 12);
    var shares = 2;
    final assign = <int, int>{for (final i in orderItems) toInt(i['id']): 0};
    Map<String, dynamic>? preview;
    String? previewError;
    var previewLoading = false;
    var started = false;
    VoidCallback? rf;

    Future<void> run() async {
      previewLoading = true;
      previewError = null;
      rf?.call();
      try {
        final body = mode == 'even'
            ? {'mode': 'by_guest_even', 'guest_count': guests}
            : {
                'mode': 'by_items',
                'item_groups': [
                  for (var g = 0; g < shares; g++)
                    [for (final e in assign.entries) if (e.value == g) e.key],
                ],
              };
        preview = await widget.state.api.post('/api/orders/${order['id']}/split-preview', body);
      } catch (e) {
        preview = null;
        previewError = errorText(e);
      }
      previewLoading = false;
      rf?.call();
    }

    await showViolaForm(
      context,
      title: 'Split bill, ${_tableName(table)}',
      subtitle: 'Order ${order['order_number']}',
      fullScreenOnPhone: true,
      maxWidth: 560,
      builder: (ctx, refresh, _) {
        rf = refresh;
        if (!started) {
          started = true;
          WidgetsBinding.instance.addPostFrameCallback((_) => run());
        }
        final splits = (preview?['splits'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ViolaSectionSelector<String>(
              label: 'Split',
              value: mode,
              options: const [SectionOption('even', 'Evenly'), SectionOption('items', 'By item')],
              onChanged: (v) {
                mode = v;
                refresh();
                run();
              },
            ),
            const SizedBox(height: ViolaSpace.s16),
            if (mode == 'even')
              Row(
                children: [
                  const Expanded(child: Text('Number of guests', style: ViolaType.body14Semi)),
                  _stepper(guests, 2, 12, (v) {
                    guests = v;
                    refresh();
                    run();
                  }, label: 'guests'),
                ],
              )
            else ...[
              Row(
                children: [
                  const Expanded(child: Text('Number of shares', style: ViolaType.body14Semi)),
                  _stepper(shares, 2, 6, (v) {
                    shares = v;
                    for (final k in assign.keys.toList()) {
                      if ((assign[k] ?? 0) >= shares) assign[k] = 0;
                    }
                    refresh();
                    run();
                  }, label: 'shares'),
                ],
              ),
              const SizedBox(height: ViolaSpace.s8),
              for (final it in orderItems)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: ViolaSpace.s4),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          '${it['quantity']} × ${it['item_name']}',
                          style: ViolaType.body14,
                        ),
                      ),
                      const SizedBox(width: ViolaSpace.s8),
                      SizedBox(
                        width: 128,
                        child: DropdownButtonFormField<int>(
                          key: ValueKey('share-${it['id']}-$shares'),
                          initialValue: assign[toInt(it['id'])] ?? 0,
                          isExpanded: true,
                          decoration: const InputDecoration(labelText: 'Share'),
                          items: [
                            for (var g = 0; g < shares; g++) DropdownMenuItem(value: g, child: Text('Share ${g + 1}')),
                          ],
                          onChanged: (v) {
                            assign[toInt(it['id'])] = v ?? 0;
                            refresh();
                            run();
                          },
                        ),
                      ),
                    ],
                  ),
                ),
            ],
            const Divider(height: ViolaSpace.s24),
            if (previewLoading && preview == null)
              const Center(child: Padding(padding: EdgeInsets.all(ViolaSpace.s16), child: CircularProgressIndicator()))
            else if (previewError != null)
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(Icons.error_outline, size: 20, color: ViolaColors.danger),
                  const SizedBox(width: ViolaSpace.s8),
                  Expanded(child: Text(previewError!, style: ViolaType.body14Semi.copyWith(color: ViolaColors.danger))),
                  TextButton(onPressed: run, child: const Text('Retry')),
                ],
              )
            else if (preview != null) ...[
              for (var i = 0; i < splits.length; i++)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: ViolaSpace.s4),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          mode == 'even' ? 'Guest ${i + 1}' : 'Share ${i + 1}',
                          style: ViolaType.body14Semi,
                        ),
                      ),
                      Text(formatPkr(splits[i]['amount_paisa']), style: ViolaType.amount16()),
                    ],
                  ),
                ),
              const Divider(height: ViolaSpace.s16),
              Row(
                children: [
                  const Expanded(child: Text('Bill total', style: ViolaType.body16Bold)),
                  Text(formatPkr(preview!['total_paisa']), style: ViolaType.amount16(color: ViolaColors.primary)),
                ],
              ),
              if (mode == 'items' && splits.any((s) => (s['item_ids'] as List?)?.isEmpty ?? false))
                Padding(
                  padding: const EdgeInsets.only(top: ViolaSpace.s8),
                  child: Text(
                    'A share with no items pays only its part of rounding. Assign every item to a share.',
                    style: ViolaType.body14.copyWith(color: ViolaColors.warning),
                  ),
                ),
            ],
            const SizedBox(height: ViolaSpace.s12),
            Text(
              'This is a preview. Take payment for each share at the till.',
              style: ViolaType.body14.copyWith(color: ViolaColors.muted),
            ),
          ],
        );
      },
    );
  }

  Future<String?> _seatDialog({
    required String title,
    required String subtitle,
    required List<Map<String, dynamic>> options,
    int? preferred,
    required String path,
    required String confirmLabel,
  }) async {
    if (options.isEmpty) {
      await showViolaForm(
        context,
        title: title,
        builder: (_, __, ___) => Text(
          'No table is free right now. Free a table first, then seat this party.',
          style: ViolaType.body14,
        ),
      );
      return null;
    }
    var target = options.any((t) => toInt(t['id']) == preferred) ? preferred! : toInt(options.first['id']);
    final ok = await showViolaForm(
      context,
      title: title,
      subtitle: subtitle,
      confirmLabel: confirmLabel,
      builder: (_, __, ___) => DropdownButtonFormField<int>(
        initialValue: target,
        isExpanded: true,
        decoration: const InputDecoration(labelText: 'Table'),
        items: [for (final t in options) DropdownMenuItem(value: toInt(t['id']), child: Text(_tableOption(t)))],
        onChanged: (v) => target = v ?? target,
      ),
      onSubmit: () async {
        await widget.state.api.post(path, {'table_id': target});
        return null;
      },
    );
    if (!ok) return null;
    final t = _tableById(target);
    await _load(silent: true);
    return 'Seated at ${t == null ? 'the table' : _tableName(t)}.';
  }

  Future<String?> _seatReservation(Map<String, dynamic> r) {
    final own = r['table_id'] == null ? null : toInt(r['table_id']);
    final options = _tables
        .where((t) => toInt(t['id']) == own || (t['status'] == 'available' && !_hasOrder(t)))
        .toList();
    return _seatDialog(
      title: 'Seat ${r['customer_name']}',
      subtitle: 'Party of ${r['party_size']}',
      options: options,
      preferred: own,
      path: '/api/reservations/${r['id']}/seat',
      confirmLabel: 'Seat party',
    );
  }

  Future<String?> _seatWalkIn(Map<String, dynamic> w) {
    return _seatDialog(
      title: 'Seat ${w['customer_name']}',
      subtitle: 'Party of ${w['party_size']}',
      options: _freeTables(),
      path: '/api/waitlist/${w['id']}/seat',
      confirmLabel: 'Seat party',
    );
  }

  Future<void> _newReservation() async {
    final name = TextEditingController();
    final phone = TextEditingController();
    final size = TextEditingController(text: '4');
    final notes = TextEditingController();
    var day = _resDay.compareTo(todayPkt()) < 0 ? todayPkt() : _resDay;
    final soon = PktTime.nowPktWall().add(const Duration(hours: 1));
    var time = TimeOfDay(hour: soon.hour, minute: (soon.minute / 15).ceil() * 15 % 60);
    if ((soon.minute / 15).ceil() * 15 >= 60) time = TimeOfDay(hour: (soon.hour + 1) % 24, minute: 0);
    int? tableId;

    DateTime? picked(String ymd) => DateTime.tryParse(ymd);

    final ok = await showViolaForm(
      context,
      title: 'New reservation',
      subtitle: 'Times are café time (PKT).',
      confirmLabel: 'Save reservation',
      fullScreenOnPhone: true,
      builder: (ctx, refresh, submit) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: name,
            autofocus: true,
            textInputAction: TextInputAction.next,
            decoration: const InputDecoration(labelText: 'Guest name'),
          ),
          const SizedBox(height: ViolaSpace.s12),
          TextField(
            controller: phone,
            keyboardType: TextInputType.phone,
            textInputAction: TextInputAction.next,
            decoration: const InputDecoration(labelText: 'Phone (optional)'),
          ),
          const SizedBox(height: ViolaSpace.s12),
          TextField(
            controller: size,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(labelText: 'Party size'),
          ),
          const SizedBox(height: ViolaSpace.s12),
          Row(
            children: [
              Expanded(
                child: OutlinedButton.icon(
                  icon: const Icon(Icons.calendar_today_outlined, size: 18),
                  label: Text(formatDayShort(day)),
                  onPressed: () async {
                    final d = await showDatePicker(
                      context: ctx,
                      initialDate: picked(day) ?? DateTime.now(),
                      firstDate: picked(todayPkt()) ?? DateTime.now(),
                      lastDate: DateTime.now().add(const Duration(days: 365)),
                    );
                    if (d != null) {
                      day = '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
                      refresh();
                    }
                  },
                ),
              ),
              const SizedBox(width: ViolaSpace.s8),
              Expanded(
                child: OutlinedButton.icon(
                  icon: const Icon(Icons.schedule_outlined, size: 18),
                  label: Text(time.format(ctx)),
                  onPressed: () async {
                    final t = await showTimePicker(context: ctx, initialTime: time);
                    if (t != null) {
                      time = t;
                      refresh();
                    }
                  },
                ),
              ),
            ],
          ),
          const SizedBox(height: ViolaSpace.s12),
          DropdownButtonFormField<int?>(
            initialValue: tableId,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'Table'),
            items: [
              const DropdownMenuItem<int?>(value: null, child: Text('Decide when they arrive')),
              for (final t in _tables) DropdownMenuItem<int?>(value: toInt(t['id']), child: Text(_tableOption(t))),
            ],
            onChanged: (v) => tableId = v,
          ),
          const SizedBox(height: ViolaSpace.s12),
          TextField(
            controller: notes,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => submit(),
            decoration: const InputDecoration(labelText: 'Notes (optional)'),
          ),
        ],
      ),
      onSubmit: () async {
        if (name.text.trim().isEmpty) return 'Enter the guest name.';
        final n = int.tryParse(size.text.trim());
        if (n == null || n < 1) return 'Enter the party size (1 or more).';
        final parts = day.split('-').map(int.tryParse).toList();
        if (parts.length != 3 || parts.any((p) => p == null)) return 'Choose a valid date.';
        final wall = DateTime.utc(parts[0]!, parts[1]!, parts[2]!, time.hour, time.minute);
        final instant = wall.subtract(PktTime.pktOffset);
        if (instant.isBefore(DateTime.now().toUtc())) return 'Choose a time in the future.';
        await widget.state.api.post('/api/reservations', {
          'branch_id': widget.state.activeBranchId,
          'table_id': tableId,
          'customer_name': name.text.trim(),
          'customer_phone': phone.text.trim(),
          'party_size': n,
          'notes': notes.text.trim(),
          'reserved_for': instant.toIso8601String(),
        });
        return null;
      },
    );
    name.dispose();
    phone.dispose();
    size.dispose();
    notes.dispose();
    if (!ok || !mounted) return;
    setState(() {
      _section = 'reservations';
      _resDay = day;
      _sectionNotice = 'Reservation saved for ${formatDayShort(day)}.';
    });
    _load(silent: true);
  }

  Future<void> _newWalkIn() async {
    final name = TextEditingController();
    final phone = TextEditingController();
    final size = TextEditingController(text: '2');
    final ok = await showViolaForm(
      context,
      title: 'Add walk-in guest',
      subtitle: 'They join the waitlist until a table is free.',
      confirmLabel: 'Add to waitlist',
      builder: (_, __, submit) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: name,
            autofocus: true,
            textInputAction: TextInputAction.next,
            decoration: const InputDecoration(labelText: 'Guest name'),
          ),
          const SizedBox(height: ViolaSpace.s12),
          TextField(
            controller: phone,
            keyboardType: TextInputType.phone,
            textInputAction: TextInputAction.next,
            decoration: const InputDecoration(labelText: 'Phone (optional)'),
          ),
          const SizedBox(height: ViolaSpace.s12),
          TextField(
            controller: size,
            keyboardType: TextInputType.number,
            onSubmitted: (_) => submit(),
            decoration: const InputDecoration(labelText: 'Party size'),
          ),
        ],
      ),
      onSubmit: () async {
        if (name.text.trim().isEmpty) return 'Enter the guest name.';
        final n = int.tryParse(size.text.trim());
        if (n == null || n < 1) return 'Enter the party size (1 or more).';
        await widget.state.api.post('/api/waitlist', {
          'branch_id': widget.state.activeBranchId,
          'customer_name': name.text.trim(),
          'customer_phone': phone.text.trim(),
          'party_size': n,
        });
        return null;
      },
    );
    name.dispose();
    phone.dispose();
    size.dispose();
    if (!ok || !mounted) return;
    setState(() {
      _section = 'waitlist';
      _sectionNotice = 'Guest added to the waitlist.';
    });
    _load(silent: true);
  }

  Future<void> _newTable() async {
    final numCtrl = TextEditingController();
    final areaCtrl = TextEditingController(text: 'Main Hall');
    final capCtrl = TextEditingController(text: '4');
    final ok = await showViolaForm(
      context,
      title: 'Add table',
      subtitle: 'Add a table to the café floor plan.',
      confirmLabel: 'Save table',
      builder: (_, __, submit) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: numCtrl,
            autofocus: true,
            textInputAction: TextInputAction.next,
            decoration: const InputDecoration(labelText: 'Table name or number (e.g. T-9 or Patio 1)'),
          ),
          const SizedBox(height: ViolaSpace.s12),
          TextField(
            controller: areaCtrl,
            textInputAction: TextInputAction.next,
            decoration: const InputDecoration(labelText: 'Floor area (e.g. Main Hall, Patio)'),
          ),
          const SizedBox(height: ViolaSpace.s12),
          TextField(
            controller: capCtrl,
            keyboardType: TextInputType.number,
            onSubmitted: (_) => submit(),
            decoration: const InputDecoration(labelText: 'Seats'),
          ),
        ],
      ),
      onSubmit: () async {
        final name = numCtrl.text.trim();
        final cap = int.tryParse(capCtrl.text.trim());
        if (name.isEmpty) return 'Enter a table name or number.';
        if (cap == null || cap < 1 || cap > 50) return 'Seats must be between 1 and 50.';
        await widget.state.api.post('/api/tables', {
          'branch_id': widget.state.activeBranchId,
          'table_number': name,
          'floor_area': areaCtrl.text.trim().isEmpty ? 'Main Hall' : areaCtrl.text.trim(),
          'capacity': cap,
        });
        return null;
      },
    );
    numCtrl.dispose();
    areaCtrl.dispose();
    capCtrl.dispose();
    if (!ok || !mounted) return;
    setState(() => _sectionNotice = 'Table added to floor plan.');
    await _load(silent: true);
  }

  Future<String?> _editTable(Map<String, dynamic> t) async {
    final numCtrl = TextEditingController(text: t['table_number']?.toString() ?? '');
    final areaCtrl = TextEditingController(text: t['floor_area']?.toString() ?? 'Main Hall');
    final capCtrl = TextEditingController(text: '${toInt(t['capacity'], 4)}');
    final ok = await showViolaForm(
      context,
      title: 'Edit ${_tableName(t)}',
      confirmLabel: 'Save changes',
      builder: (_, __, submit) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: numCtrl,
            autofocus: true,
            textInputAction: TextInputAction.next,
            decoration: const InputDecoration(labelText: 'Table name or number'),
          ),
          const SizedBox(height: ViolaSpace.s12),
          TextField(
            controller: areaCtrl,
            textInputAction: TextInputAction.next,
            decoration: const InputDecoration(labelText: 'Floor area'),
          ),
          const SizedBox(height: ViolaSpace.s12),
          TextField(
            controller: capCtrl,
            keyboardType: TextInputType.number,
            onSubmitted: (_) => submit(),
            decoration: const InputDecoration(labelText: 'Seats'),
          ),
        ],
      ),
      onSubmit: () async {
        final name = numCtrl.text.trim();
        final cap = int.tryParse(capCtrl.text.trim());
        if (name.isEmpty) return 'Enter a table name or number.';
        if (cap == null || cap < 1 || cap > 50) return 'Seats must be between 1 and 50.';
        await widget.state.api.put('/api/tables/${t['id']}', {
          'table_number': name,
          'floor_area': areaCtrl.text.trim().isEmpty ? 'Main Hall' : areaCtrl.text.trim(),
          'capacity': cap,
        });
        return null;
      },
    );
    numCtrl.dispose();
    areaCtrl.dispose();
    capCtrl.dispose();
    if (!ok) return null;
    await _load(silent: true);
    return 'Table updated.';
  }

  Future<bool> _deleteTable(Map<String, dynamic> t) async {
    final ok = await showViolaForm(
      context,
      title: 'Remove ${_tableName(t)}?',
      subtitle: 'This removes the table from your floor plan.',
      confirmLabel: 'Remove table',
      builder: (_, __, ___) => Text(
        '${_tableName(t)} (${t['floor_area']}, ${t['capacity']} seats) will be deleted.',
        style: ViolaType.body14,
      ),
      onSubmit: () async {
        await widget.state.api.delete('/api/tables/${t['id']}');
        return null;
      },
    );
    if (!ok) return false;
    await _load(silent: true);
    if (mounted) setState(() => _sectionNotice = '${_tableName(t)} removed.');
    return true;
  }

  // ------------------------------------------------------------------ build

  @override
  Widget build(BuildContext context) {
    final gutter = pageGutter(context);
    final phone = isPhoneWidth(context);

    final counts = <_Seat, int>{for (final s in _Seat.values) s: 0};
    for (final t in _tables) {
      final s = _seatOf(t);
      counts[s] = (counts[s] ?? 0) + 1;
    }

    Widget? primary;
    if (_section == 'floor' && _canOperate) {
      primary = ElevatedButton.icon(
        onPressed: _loading ? null : _newTable,
        icon: const Icon(Icons.add_outlined, size: 20),
        label: const Text('Add table'),
      );
    } else if (_canBook && _section == 'waitlist') {
      primary = ElevatedButton.icon(
        onPressed: _loading ? null : _newWalkIn,
        icon: const Icon(Icons.person_add_outlined, size: 20),
        label: const Text('Add walk-in'),
      );
    } else if (_canBook && _section == 'reservations') {
      primary = ElevatedButton.icon(
        onPressed: _loading ? null : _newReservation,
        icon: const Icon(Icons.add_outlined, size: 20),
        label: const Text('New reservation'),
      );
    }

    final subtitle = _loading
        ? 'Loading tables'
        : _tables.isEmpty
            ? 'No tables set up yet'
            : '${counts[_Seat.free]} free, ${counts[_Seat.occupied]} occupied, ${counts[_Seat.needsBill]} need the bill';

    return Padding(
      padding: EdgeInsets.fromLTRB(gutter, gutter, gutter, phone ? ViolaSpace.s8 : gutter),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          PageHeader(
            title: 'Tables',
            subtitle: subtitle,
            actions: [
              if (_canOperate && _section == 'floor' && _tables.isNotEmpty)
                OutlinedButton.icon(
                  onPressed: _loading ? null : _newTable,
                  icon: const Icon(Icons.add_outlined, size: 18),
                  label: const Text('Add table'),
                ),
              IconButton(
                tooltip: 'Refresh tables',
                onPressed: _loading ? null : () => _load(),
                icon: const Icon(Icons.refresh_outlined),
              ),
            ],
            primaryAction: primary,
          ),
          const SizedBox(height: ViolaSpace.s16),
          Align(
            alignment: Alignment.centerLeft,
            child: ViolaSectionSelector<String>(
              label: 'View',
              value: _section,
              options: _sections,
              onChanged: (v) => setState(() {
                _section = v;
                _sectionNotice = null;
              }),
            ),
          ),
          if (_sectionNotice != null) ...[
            const SizedBox(height: ViolaSpace.s12),
            _notice(_sectionNotice!),
          ],
          const SizedBox(height: ViolaSpace.s16),
          Expanded(child: _body(counts)),
        ],
      ),
    );
  }

  Widget _notice(String text) => Container(
        padding: const EdgeInsets.all(ViolaSpace.s12),
        decoration: BoxDecoration(
          color: ViolaColors.primaryTint,
          borderRadius: BorderRadius.circular(ViolaRadius.md),
          border: Border.all(color: ViolaColors.primaryBorder),
        ),
        child: Row(
          children: [
            const Icon(Icons.check_circle_outline, size: 20, color: ViolaColors.primary),
            const SizedBox(width: ViolaSpace.s8),
            Expanded(child: Text(text, style: ViolaType.body14Semi.copyWith(color: ViolaColors.primaryDark))),
            IconButton(
              tooltip: 'Dismiss',
              onPressed: () => setState(() => _sectionNotice = null),
              icon: const Icon(Icons.close_outlined, size: 18),
            ),
          ],
        ),
      );

  Widget _body(Map<_Seat, int> counts) {
    if (_loading) return const Center(child: CircularProgressIndicator());
    if (_loadError != null) return ErrorRetryPanel(message: _loadError!, onRetry: _load);
    return switch (_section) {
      'reservations' => _reservationsView(),
      'waitlist' => _waitlistView(),
      _ => _floorView(counts),
    };
  }

  // ------------------------------------------------------------------ floor

  Widget _floorView(Map<_Seat, int> counts) {
    if (_tables.isEmpty) {
      return EmptyStatePanel(
        icon: Icons.table_restaurant_outlined,
        title: 'No tables set up',
        message: 'Add your first table to start tracking dine-in orders.',
        actionLabel: _canOperate ? 'Add table' : null,
        onAction: _canOperate ? _newTable : null,
      );
    }
    final filtered = _filter == 'all' ? _tables : _tables.where((t) => _seatOf(t).name == _filter).toList();
    final areas = <String, List<Map<String, dynamic>>>{};
    for (final t in filtered) {
      areas.putIfAbsent(t['floor_area']?.toString() ?? 'Floor', () => []).add(t);
    }
    final phone = isPhoneWidth(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Align(
          alignment: Alignment.centerLeft,
          child: ViolaSectionSelector<String>(
            label: 'Show',
            dropdownOnPhone: true,
            value: _filter,
            options: [
              SectionOption('all', 'All', count: _tables.length),
              for (final s in [_Seat.free, _Seat.occupied, _Seat.needsBill, _Seat.reserved, if ((counts[_Seat.joined] ?? 0) > 0) _Seat.joined])
                SectionOption(s.name, _seatLabel(s), count: counts[s]),
            ],
            onChanged: (v) => setState(() => _filter = v),
          ),
        ),
        const SizedBox(height: ViolaSpace.s16),
        Expanded(
          child: filtered.isEmpty
              ? EmptyStatePanel(
                  icon: Icons.table_restaurant_outlined,
                  title: 'No tables match',
                  message: 'No table is ${_filter == 'all' ? 'listed' : _seatLabel(_Seat.values.firstWhere((s) => s.name == _filter)).toLowerCase()} right now.',
                  actionLabel: 'Show all tables',
                  onAction: () => setState(() => _filter = 'all'),
                )
              : RefreshIndicator(
                  onRefresh: _load,
                  child: CustomScrollView(
                    slivers: [
                      for (final e in areas.entries) ...[
                        SliverToBoxAdapter(
                          child: Padding(
                            padding: const EdgeInsets.only(bottom: ViolaSpace.s8),
                            child: Text(e.key, style: ViolaType.body16Bold),
                          ),
                        ),
                        SliverGrid(
                          gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
                            maxCrossAxisExtent: phone ? 190 : 220,
                            mainAxisExtent: 136,
                            crossAxisSpacing: ViolaSpace.s12,
                            mainAxisSpacing: ViolaSpace.s12,
                          ),
                          delegate: SliverChildBuilderDelegate(
                            (_, i) => _tableTile(e.value[i]),
                            childCount: e.value.length,
                          ),
                        ),
                        const SliverToBoxAdapter(child: SizedBox(height: ViolaSpace.s24)),
                      ],
                    ],
                  ),
                ),
        ),
      ],
    );
  }

  Widget _tableTile(Map<String, dynamic> t) {
    final seat = _seatOf(t);
    final upcoming = _reservationsFor(toInt(t['id']));
    String detail;
    if (seat == _Seat.joined) {
      final host = _tableById(toInt(t['joined_with_table_id']));
      detail = host == null ? 'Joined' : 'With ${_tableName(host)}';
    } else if (t['order_number'] != null && _hasOrder(t)) {
      detail = '${t['order_number']}';
    } else if (seat == _Seat.reserved && upcoming.isNotEmpty) {
      detail = '${upcoming.first['customer_name']}, ${formatTimePkt(upcoming.first['reserved_for'])}';
    } else {
      detail = '${t['capacity']} seats';
    }
    final highlight = seat == _Seat.needsBill ? ViolaColors.warning : ViolaColors.border;

    return Semantics(
      button: true,
      label: '${_tableName(t)}, ${_seatLabel(seat)}',
      child: Material(
        color: ViolaColors.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(ViolaRadius.md),
          side: BorderSide(color: highlight, width: seat == _Seat.needsBill ? 2 : 1),
        ),
        child: InkWell(
          borderRadius: BorderRadius.circular(ViolaRadius.md),
          focusColor: ViolaColors.primaryTint,
          hoverColor: ViolaColors.surfaceSubtle,
          onTap: () => _openTable(toInt(t['id'])),
          child: Padding(
            padding: const EdgeInsets.all(ViolaSpace.s12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(_tableName(t), style: ViolaType.body16Bold, maxLines: 1, overflow: TextOverflow.ellipsis),
                const SizedBox(height: ViolaSpace.s4),
                _seatPill(seat),
                const Spacer(),
                Text(detail, style: ViolaType.body14.copyWith(color: ViolaColors.muted), maxLines: 1, overflow: TextOverflow.ellipsis),
                if (_hasOrder(t) && t['total_paisa'] != null)
                  Text(formatPkr(t['total_paisa']), style: ViolaType.amount14()),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // ----------------------------------------------------------- reservations

  Widget _reservationsView() {
    final today = todayPkt();
    final list = _reservations.where((r) => _dayOf(r['reserved_for']) == _resDay).toList()
      ..sort((a, b) => a['reserved_for'].toString().compareTo(b['reserved_for'].toString()));
    final others = _reservations.where((r) => _dayOf(r['reserved_for']) != _resDay && r['status'] == 'confirmed').length;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            IconButton(
              tooltip: 'Previous day',
              onPressed: () => setState(() => _resDay = shiftDay(_resDay, -1)),
              icon: const Icon(Icons.chevron_left_outlined),
            ),
            Expanded(
              child: OutlinedButton.icon(
                icon: const Icon(Icons.calendar_today_outlined, size: 18),
                label: Text(_resDay == today ? 'Today, ${formatDayShort(_resDay)}' : formatDayShort(_resDay)),
                onPressed: () async {
                  final d = await showDatePicker(
                    context: context,
                    initialDate: DateTime.tryParse(_resDay) ?? DateTime.now(),
                    firstDate: DateTime.now().subtract(const Duration(days: 365)),
                    lastDate: DateTime.now().add(const Duration(days: 365)),
                  );
                  if (d != null) {
                    setState(() => _resDay =
                        '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}');
                  }
                },
              ),
            ),
            IconButton(
              tooltip: 'Next day',
              onPressed: () => setState(() => _resDay = shiftDay(_resDay, 1)),
              icon: const Icon(Icons.chevron_right_outlined),
            ),
            if (_resDay != today) TextButton(onPressed: () => setState(() => _resDay = today), child: const Text('Today')),
          ],
        ),
        const SizedBox(height: ViolaSpace.s12),
        Expanded(
          child: list.isEmpty
              ? EmptyStatePanel(
                  icon: Icons.event_seat_outlined,
                  title: 'No reservations on ${formatDayShort(_resDay)}',
                  message: others > 0
                      ? '$others more confirmed reservation${others == 1 ? '' : 's'} on other days. Use the arrows to look.'
                      : 'Reservations you add for this day are listed here, and you can seat each party when they arrive.',
                  actionLabel: _canBook ? 'New reservation' : null,
                  onAction: _canBook ? _newReservation : null,
                )
              : ListView.separated(
                  itemCount: list.length,
                  separatorBuilder: (_, __) => const SizedBox(height: ViolaSpace.s8),
                  itemBuilder: (_, i) => _reservationRow(list[i]),
                ),
        ),
      ],
    );
  }

  Widget _reservationRow(Map<String, dynamic> r) {
    final status = r['status']?.toString() ?? '';
    final table = r['table_number'] != null ? 'Table ${r['table_number']}' : 'No table yet';
    final phone = (r['customer_phone']?.toString() ?? '').trim();
    final notes = (r['notes']?.toString() ?? '').trim();
    final canSeat = status == 'confirmed' && _canBook;
    final isPhone = isPhoneWidth(context);

    final info = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('${r['customer_name']}', style: ViolaType.body16Bold),
        Text(
          'Party of ${r['party_size']}, $table${phone.isEmpty ? '' : ', $phone'}',
          style: ViolaType.body14.copyWith(color: ViolaColors.muted),
        ),
        if (notes.isNotEmpty) Text('Note: $notes', style: ViolaType.body14),
      ],
    );

    return Container(
      padding: const EdgeInsets.all(ViolaSpace.s16),
      decoration: BoxDecoration(
        color: ViolaColors.surface,
        borderRadius: BorderRadius.circular(ViolaRadius.md),
        border: Border.all(color: ViolaColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(width: 88, child: Text(formatTimePkt(r['reserved_for']), style: ViolaType.amount16())),
              Expanded(child: info),
              const SizedBox(width: ViolaSpace.s8),
              StatusPill.fromStatus(status),
              if (canSeat && !isPhone) ...[
                const SizedBox(width: ViolaSpace.s12),
                _seatButton(r),
              ],
            ],
          ),
          if (canSeat && isPhone) ...[
            const SizedBox(height: ViolaSpace.s12),
            _seatButton(r),
          ],
        ],
      ),
    );
  }

  Widget _seatButton(Map<String, dynamic> r) => ElevatedButton(
        onPressed: () async {
          final msg = await _seatReservation(r);
          if (msg != null && mounted) setState(() => _sectionNotice = msg);
        },
        child: const Text('Seat party'),
      );

  // --------------------------------------------------------------- waitlist

  Widget _waitlistView() {
    final today = todayPkt();
    final list = _waitlist
        .where((w) => w['status'] == 'waiting' || _dayOf(w['created_at']) == today)
        .toList()
      ..sort((a, b) {
        final aw = a['status'] == 'waiting' ? 0 : 1;
        final bw = b['status'] == 'waiting' ? 0 : 1;
        return aw != bw ? aw - bw : a['created_at'].toString().compareTo(b['created_at'].toString());
      });
    if (list.isEmpty) {
      return EmptyStatePanel(
        icon: Icons.hourglass_empty_outlined,
        title: 'Nobody is waiting',
        message: 'When the floor is full, add walk-in guests here and seat them as tables open.',
        actionLabel: _canBook ? 'Add walk-in' : null,
        onAction: _canBook ? _newWalkIn : null,
      );
    }
    return ListView.separated(
      itemCount: list.length,
      separatorBuilder: (_, __) => const SizedBox(height: ViolaSpace.s8),
      itemBuilder: (_, i) {
        final w = list[i];
        final waiting = w['status'] == 'waiting';
        final since = DateTime.tryParse(w['created_at']?.toString() ?? '');
        final phone = (w['customer_phone']?.toString() ?? '').trim();
        final isPhone = isPhoneWidth(context);
        final button = ElevatedButton(
          onPressed: () async {
            final msg = await _seatWalkIn(w);
            if (msg != null && mounted) setState(() => _sectionNotice = msg);
          },
          child: const Text('Seat now'),
        );
        return Container(
          padding: const EdgeInsets.all(ViolaSpace.s16),
          decoration: BoxDecoration(
            color: ViolaColors.surface,
            borderRadius: BorderRadius.circular(ViolaRadius.md),
            border: Border.all(color: ViolaColors.border),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text('${w['customer_name']}', style: ViolaType.body16Bold),
                        Text(
                          'Party of ${w['party_size']}${phone.isEmpty ? '' : ', $phone'}'
                          '${waiting && since != null ? ', waiting ${formatWait(DateTime.now().toUtc().difference(since))}' : ''}',
                          style: ViolaType.body14.copyWith(color: ViolaColors.muted),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: ViolaSpace.s8),
                  StatusPill.fromStatus(w['status']?.toString() ?? ''),
                  if (waiting && _canBook && !isPhone) ...[const SizedBox(width: ViolaSpace.s12), button],
                ],
              ),
              if (waiting && _canBook && isPhone) ...[const SizedBox(height: ViolaSpace.s12), button],
            ],
          ),
        );
      },
    );
  }
}

// ============================================================ table record

/// Dialog (full-screen on phones) showing one table: its open order and the actions on it.
class _TableRecord extends StatefulWidget {
  final _TablesScreenState parent;
  final int tableId;
  const _TableRecord({required this.parent, required this.tableId});

  @override
  State<_TableRecord> createState() => _TableRecordState();
}

class _TableRecordState extends State<_TableRecord> {
  Map<String, dynamic>? _order;
  int? _orderId;
  bool _orderLoading = false;
  String? _orderError;
  String? _notice;
  String? _error;
  bool _busy = false;

  _TablesScreenState get p => widget.parent;
  Map<String, dynamic>? get _table => p._tableById(widget.tableId);

  @override
  void initState() {
    super.initState();
    p._dataVersion.addListener(_onData);
    _syncOrder();
  }

  @override
  void dispose() {
    p._dataVersion.removeListener(_onData);
    super.dispose();
  }

  void _onData() {
    if (!mounted) return;
    _syncOrder();
    setState(() {});
  }

  void _syncOrder() {
    final t = _table;
    final id = t == null || t['current_order_id'] == null ? null : toInt(t['current_order_id']);
    if (id != _orderId || (id != null && _order == null && !_orderLoading)) {
      _orderId = id;
      _order = null;
      if (id != null) _loadOrder(id);
    } else if (id != null) {
      _loadOrder(id, silent: true);
    }
  }

  Future<void> _loadOrder(int id, {bool silent = false}) async {
    if (!silent) {
      setState(() {
        _orderLoading = true;
        _orderError = null;
      });
    }
    try {
      final res = await p.widget.state.api.get('/api/orders/$id');
      if (!mounted || _orderId != id) return;
      setState(() {
        _order = res['order'] as Map<String, dynamic>?;
        _orderError = null;
        _orderLoading = false;
      });
    } catch (e) {
      if (!mounted || _orderId != id) return;
      setState(() {
        if (!silent || _order == null) _orderError = errorText(e);
        _orderLoading = false;
      });
    }
  }

  Future<void> _run(Future<String?> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final msg = await action();
      if (mounted && msg != null) setState(() => _notice = msg);
    } catch (e) {
      if (mounted) setState(() => _error = errorText(e));
    }
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final phone = isPhoneWidth(context);
    final t = _table;
    final content = t == null
        ? Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Padding(
                padding: EdgeInsets.all(ViolaSpace.s24),
                child: Text('This table is no longer on the floor plan.', style: ViolaType.body14),
              ),
              Padding(
                padding: const EdgeInsets.only(bottom: ViolaSpace.s16),
                child: ElevatedButton(onPressed: () => Navigator.pop(context), child: const Text('Close')),
              ),
            ],
          )
        : _content(t, phone);
    if (phone) return Dialog.fullscreen(child: SafeArea(child: content));
    return Dialog(
      insetPadding: const EdgeInsets.all(ViolaSpace.s24),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: 640, maxHeight: MediaQuery.of(context).size.height * 0.88),
        child: content,
      ),
    );
  }

  Widget _content(Map<String, dynamic> t, bool phone) {
    final seat = p._seatOf(t);
    final hasOrder = p._hasOrder(t);
    final children = p._childrenOf(t);
    final reservations = p._reservationsFor(widget.tableId);
    final canOperate = p._canOperate;
    final canBook = p._canBook;

    final buttons = <Widget>[
      if (canOperate && !hasOrder && seat != _Seat.joined)
        ElevatedButton.icon(
          onPressed: _busy
              ? null
              : () {
                  p.widget.state.openScreen('pos', args: {'start_table_id': widget.tableId});
                  Navigator.pop(context);
                },
          icon: const Icon(Icons.point_of_sale_outlined, size: 20),
          label: const Text('Take order'),
        ),
      if (hasOrder && _order != null)
        ElevatedButton.icon(
          onPressed: _busy
              ? null
              : () {
                  p.widget.state.openScreen('pos', args: {'pay_order_id': _orderId, 'table_id': widget.tableId});
                  Navigator.pop(context);
                },
          icon: const Icon(Icons.payments_outlined, size: 20),
          label: const Text('Take payment'),
        ),
      if (canOperate && seat != _Seat.joined)
        OutlinedButton.icon(
          onPressed: _busy ? null : () => _run(() => p._addItems(t)),
          icon: Icon(hasOrder ? Icons.add_outlined : Icons.soup_kitchen_outlined, size: 20),
          label: Text(hasOrder ? 'Add items' : 'Quick send to kitchen'),
        ),
      if (hasOrder && _order != null)
        OutlinedButton.icon(
          onPressed: _busy ? null : () => _run(() async {
                await p._splitBill(t, _order!);
                return null;
              }),
          icon: const Icon(Icons.call_split_outlined, size: 20),
          label: const Text('Split bill'),
        ),
      if (hasOrder && canOperate)
        OutlinedButton.icon(
          onPressed: _busy ? null : () => _run(() => p._moveTable(t)),
          icon: const Icon(Icons.swap_horiz_outlined, size: 20),
          label: const Text('Move table'),
        ),
      if (canOperate && !hasOrder && seat == _Seat.joined)
        OutlinedButton.icon(
          onPressed: _busy
              ? null
              : () => _run(() async {
                    await p._unjoin(t);
                    return 'Table separated.';
                  }),
          icon: const Icon(Icons.link_off_outlined, size: 20),
          label: const Text('Separate table'),
        ),
      if (canOperate && !hasOrder && seat != _Seat.joined && children.isNotEmpty)
        OutlinedButton.icon(
          onPressed: _busy
              ? null
              : () => _run(() async {
                    await p._unjoin(t);
                    return 'Tables separated.';
                  }),
          icon: const Icon(Icons.link_off_outlined, size: 20),
          label: const Text('Separate tables'),
        ),
      if (canOperate && !hasOrder && seat != _Seat.joined && children.isEmpty)
        OutlinedButton.icon(
          onPressed: _busy ? null : () => _run(() => p._joinTables(t)),
          icon: const Icon(Icons.link_outlined, size: 20),
          label: const Text('Join tables'),
        ),
      if (canOperate && !hasOrder && seat != _Seat.joined)
        OutlinedButton.icon(
          onPressed: _busy ? null : () => _run(() => p._editTable(t)),
          icon: const Icon(Icons.edit_outlined, size: 20),
          label: const Text('Edit table'),
        ),
      if (canOperate && !hasOrder && seat != _Seat.joined && children.isEmpty)
        OutlinedButton.icon(
          onPressed: _busy
              ? null
              : () async {
                  final deleted = await p._deleteTable(t);
                  if (deleted && mounted) Navigator.pop(context);
                },
          icon: const Icon(Icons.delete_outline, size: 20, color: ViolaColors.danger),
          label: Text('Remove', style: TextStyle(color: ViolaColors.danger)),
        ),
    ];

    return Column(
      mainAxisSize: phone ? MainAxisSize.max : MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(ViolaSpace.s24, ViolaSpace.s16, ViolaSpace.s8, ViolaSpace.s8),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.only(top: ViolaSpace.s8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Semantics(header: true, child: Text(p._tableName(t), style: ViolaType.title20)),
                      const SizedBox(height: ViolaSpace.s4),
                      Row(
                        children: [
                          p._seatPill(seat),
                          const SizedBox(width: ViolaSpace.s8),
                          Flexible(
                            child: Text(
                              '${t['floor_area']}, ${t['capacity']} seats',
                              style: ViolaType.body14.copyWith(color: ViolaColors.muted),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
              IconButton(
                tooltip: 'Close',
                onPressed: () => Navigator.pop(context),
                icon: const Icon(Icons.close_outlined),
              ),
            ],
          ),
        ),
        const Divider(),
        Flexible(
          fit: phone ? FlexFit.tight : FlexFit.loose,
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(ViolaSpace.s24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (_notice != null) ...[
                  _banner(_notice!, Icons.check_circle_outline, ViolaColors.primaryTint, ViolaColors.primaryBorder, ViolaColors.primaryDark),
                  const SizedBox(height: ViolaSpace.s12),
                ],
                if (_error != null) ...[
                  _banner(_error!, Icons.error_outline, ViolaColors.dangerBg, ViolaColors.dangerBorder, ViolaColors.danger),
                  const SizedBox(height: ViolaSpace.s12),
                ],
                if (buttons.isNotEmpty)
                  phone
                      ? Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            for (var i = 0; i < buttons.length; i++) ...[
                              if (i > 0) const SizedBox(height: ViolaSpace.s8),
                              buttons[i],
                            ],
                          ],
                        )
                      : Wrap(spacing: ViolaSpace.s8, runSpacing: ViolaSpace.s8, children: buttons),
                if (children.isNotEmpty || seat == _Seat.joined) ...[
                  const SizedBox(height: ViolaSpace.s12),
                  Text(
                    seat == _Seat.joined
                        ? 'This table is joined to ${p._tableById(toInt(t['joined_with_table_id'])) == null ? 'another table' : p._tableName(p._tableById(toInt(t['joined_with_table_id']))!)}.'
                        : 'Joined with ${children.map((c) => p._tableName(c)).join(', ')}.',
                    style: ViolaType.body14.copyWith(color: ViolaColors.muted),
                  ),
                ],
                if (reservations.isNotEmpty) ...[
                  const SizedBox(height: ViolaSpace.s16),
                  ViolaPanel(
                    title: 'Reserved for this table',
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (final r in reservations)
                          Padding(
                            padding: const EdgeInsets.symmetric(vertical: ViolaSpace.s4),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text('${r['customer_name']}, party of ${r['party_size']}', style: ViolaType.body14Semi),
                                      Text(
                                        '${formatDayShort(_dayOf(r['reserved_for']))}, ${formatTimePkt(r['reserved_for'])}',
                                        style: ViolaType.caption12,
                                      ),
                                    ],
                                  ),
                                ),
                                if (canBook)
                                  ElevatedButton(
                                    onPressed: _busy ? null : () => _run(() => p._seatReservation(r)),
                                    child: const Text('Seat party'),
                                  ),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: ViolaSpace.s16),
                _orderPanel(t, hasOrder),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _banner(String text, IconData icon, Color bg, Color border, Color fg) => Container(
        padding: const EdgeInsets.all(ViolaSpace.s12),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(ViolaRadius.md),
          border: Border.all(color: border),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(icon, size: 20, color: fg),
            const SizedBox(width: ViolaSpace.s8),
            Expanded(child: Text(text, style: ViolaType.body14Semi.copyWith(color: fg))),
          ],
        ),
      );

  Widget _orderPanel(Map<String, dynamic> t, bool hasOrder) {
    if (!hasOrder) {
      return ViolaPanel(
        title: 'Open order',
        child: Text(
          t['status'] == 'occupied'
              ? 'Guests are seated but nothing has been ordered yet.'
              : 'No open order on this table.',
          style: ViolaType.body14.copyWith(color: ViolaColors.muted),
        ),
      );
    }
    if (_orderLoading && _order == null) {
      return const ViolaPanel(
        title: 'Open order',
        child: Center(child: Padding(padding: EdgeInsets.all(ViolaSpace.s16), child: CircularProgressIndicator())),
      );
    }
    if (_orderError != null && _order == null) {
      return ViolaPanel(
        title: 'Open order',
        child: ErrorRetryPanel(message: _orderError!, onRetry: () => _loadOrder(_orderId!)),
      );
    }
    final o = _order;
    if (o == null) return const SizedBox.shrink();
    final items = (o['items'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();
    final status = o['status']?.toString() ?? '';

    Widget totalRow(String label, dynamic paisa, {bool strong = false}) => Padding(
          padding: const EdgeInsets.symmetric(vertical: ViolaSpace.s4),
          child: Row(
            children: [
              Expanded(child: Text(label, style: strong ? ViolaType.body16Bold : ViolaType.body14)),
              Text(
                formatPkr(paisa),
                style: strong ? ViolaType.amount16(color: ViolaColors.primary) : ViolaType.amount14(bold: false),
              ),
            ],
          ),
        );

    return ViolaPanel(
      title: 'Order ${o['order_number']}',
      trailing: status == 'open' ? null : StatusPill.fromStatus(status),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '${o['guest_count']} guest${toInt(o['guest_count']) == 1 ? '' : 's'}, started ${formatTimePkt(o['created_at'])}',
            style: ViolaType.body14.copyWith(color: ViolaColors.muted),
          ),
          const SizedBox(height: ViolaSpace.s8),
          if (items.isEmpty)
            Text('No items on this order yet.', style: ViolaType.body14.copyWith(color: ViolaColors.muted))
          else
            for (final it in items)
              Container(
                padding: const EdgeInsets.symmetric(vertical: ViolaSpace.s8),
                decoration: const BoxDecoration(border: Border(top: BorderSide(color: ViolaColors.border))),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${it['quantity']} × ${it['item_name']}'
                            '${(it['variant_name']?.toString() ?? '').isEmpty ? '' : ' (${it['variant_name']})'}',
                            style: ViolaType.body14Semi,
                          ),
                          if (_mods(it).isNotEmpty) Text('+ ${_mods(it)}', style: ViolaType.caption12),
                          const SizedBox(height: ViolaSpace.s4),
                          StatusPill.fromStatus((it['kitchen_status'] ?? 'pending').toString()),
                        ],
                      ),
                    ),
                    Text(formatPkr(it['line_total_paisa']), style: ViolaType.amount14()),
                  ],
                ),
              ),
          const Divider(height: ViolaSpace.s24),
          totalRow('Subtotal', o['subtotal_paisa']),
          if (toInt(o['discount_paisa']) > 0) totalRow('Discount', -toInt(o['discount_paisa'])),
          totalRow('Tax', o['tax_paisa']),
          totalRow('Total', o['total_paisa'], strong: true),
        ],
      ),
    );
  }

  String _mods(Map<String, dynamic> it) => (it['modifiers_json'] as List<dynamic>? ?? [])
      .map((m) => m is Map ? (m['name'] ?? '').toString() : m.toString())
      .where((m) => m.isNotEmpty)
      .join(', ');
}
