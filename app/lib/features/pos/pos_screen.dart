import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:viola_shared/viola_shared.dart';
import '../../core/api/api_client.dart';
import '../../core/format/labels.dart';
import '../../core/state/app_state.dart';
import '../../core/theme/viola_theme.dart';
import '../../core/widgets/common_widgets.dart';
import '../../core/widgets/receipt_dialog.dart';
import 'pos_dialogs.dart';
import 'pos_models.dart';
import 'pos_orders_view.dart';

enum _Section { sell, orders, shift }

/// Internal sales workspace for the Owner and Manager: build a bill, take payment,
/// hold or resume bills, review orders and run cash shifts.
class PosScreen extends StatefulWidget {
  final ViolaAppState state;
  const PosScreen({super.key, required this.state});

  @override
  State<PosScreen> createState() => _PosScreenState();
}

class _PosScreenState extends State<PosScreen> {
  final _searchCtrl = TextEditingController();
  final _searchFocus = FocusNode();
  final _cartTick = ValueNotifier<int>(0);

  _Section _section = _Section.sell;

  List<Map<String, dynamic>> _categories = [];
  List<Map<String, dynamic>> _items = [];
  List<Map<String, dynamic>> _promotions = [];
  List<Map<String, dynamic>> _tables = [];
  List<Map<String, dynamic>> _customers = [];
  List<Map<String, dynamic>> _orders = [];
  List<Map<String, dynamic>> _shifts = [];
  int? _selectedCategoryId;

  bool _menuLoading = true;
  bool _menuStale = false;
  String? _menuError;
  bool _extrasLoading = true;
  String? _ordersError;
  String? _shiftsError;
  bool _saving = false;

  final List<DraftTicket> _tickets = [DraftTicket(label: 'Order 1')];
  int _activeTicketIdx = 0;
  int _ticketSeq = 1;
  bool _cartSheetOpen = false;
  final Set<int> _checkoutTried = {};

  int _lastNavId = -1;
  int _lastTick = 0;
  int _lastBranchId = 0;
  Timer? _tickDebounce;
  bool _wasTickerEnabled = false;

  DraftTicket get _ticket => _tickets[_activeTicketIdx];
  ViolaAppState get _state => widget.state;

  @override
  void initState() {
    super.initState();
    _lastTick = _state.realtimeTick;
    _lastBranchId = _state.activeBranchId;
    _loadAll();
    _state.addListener(_onAppState);
    _state.navRequest.addListener(_onNavRequest);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _onNavRequest();
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Focus the search box when this screen becomes visible (it stays alive in the shell).
    final enabled = TickerMode.valuesOf(context).enabled;
    if (enabled && !_wasTickerEnabled && !isPhoneWidth(context) && _section == _Section.sell) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && ModalRoute.of(context)?.isCurrent != false) _searchFocus.requestFocus();
      });
    }
    _wasTickerEnabled = enabled;
  }

  @override
  void dispose() {
    _tickDebounce?.cancel();
    _state.removeListener(_onAppState);
    _state.navRequest.removeListener(_onNavRequest);
    _searchCtrl.dispose();
    _searchFocus.dispose();
    _cartTick.dispose();
    super.dispose();
  }

  void _onAppState() {
    if (!mounted) return;
    if (_state.activeBranchId != _lastBranchId) {
      _lastBranchId = _state.activeBranchId;
      _lastTick = _state.realtimeTick;
      _tickDebounce?.cancel();
      _loadExtras();
      return;
    }
    if (_state.realtimeTick != _lastTick) {
      _lastTick = _state.realtimeTick;
      final ev = _state.lastRealtimeEvent;
      _tickDebounce?.cancel();
      _tickDebounce = Timer(const Duration(milliseconds: 800), () {
        if (!mounted) return;
        if (ev == 'menu.updated') {
          _loadMenu();
        } else if (ev == 'order.created' ||
            ev == 'order.updated' ||
            ev == 'order.completed' ||
            ev == 'order.refunded' ||
            ev == 'qr_order.new' ||
            ev == 'qr_order.accepted' ||
            ev == 'tables.updated' ||
            ev == 'shift.updated' ||
            ev == 'customers.updated' ||
            ev == 'kitchen.status_changed') {
          _loadExtras();
        } else {
          _loadAll();
        }
      });
    }
    setState(() {});
  }

  // ---------------------------------------------------------------------
  // Deep links
  // ---------------------------------------------------------------------

  void _onNavRequest() {
    final req = _state.navRequest.value;
    if (req == null || req.screen != 'pos' || req.id == _lastNavId) return;
    _lastNavId = req.id;
    if (req.section == 'orders') setState(() => _section = _Section.orders);
    if (req.section == 'shift') setState(() => _section = _Section.shift);

    final startTableId = req.args['start_table_id'];
    if (startTableId != null) {
      final tid = toInt(startTableId);
      setState(() {
        _section = _Section.sell;
        if (_ticket.lines.isNotEmpty) {
          _tickets.add(DraftTicket(label: 'Order ${++_ticketSeq}'));
          _activeTicketIdx = _tickets.length - 1;
        }
        _ticket.orderType = 'dine_in';
        _ticket.tableId = tid;
        _ticket.tableLabel = _tables
                .where((x) => toInt(x['id']) == tid)
                .map((x) => x['table_number'].toString())
                .firstOrNull ??
            '$tid';
        _cartTick.value++;
      });
      return;
    }

    final payOrderId = req.args['pay_order_id'];
    if (payOrderId != null) {
      final id = toInt(payOrderId);
      setState(() => _section = _Section.orders);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _openPayForOrderId(id);
      });
      return;
    }

    final orderId = req.args['order_id'];
    if (orderId != null) {
      final id = toInt(orderId);
      setState(() => _section = _Section.orders);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) ReceiptStatusDialog.showForOrder(context, _state, id);
      });
    }
  }

  Future<void> _openPayForOrderId(int orderId) async {
    var order = _orders.where((o) => toInt(o['id']) == orderId).firstOrNull;
    if (order == null || order['items'] == null) {
      try {
        final res = await _state.api.get('/api/orders/$orderId');
        order = res['order'] as Map<String, dynamic>?;
      } catch (e) {
        if (mounted) showToast(context, 'Could not load order #$orderId: ${friendlyError(e)}', isError: true);
        return;
      }
    }
    if (!mounted || order == null) return;
    if (order['status'] == 'completed') {
      await ReceiptStatusDialog.showForOrder(context, _state, orderId);
      return;
    }
    await _startPayment(existingOrder: order);
  }

  // ---------------------------------------------------------------------
  // Loading
  // ---------------------------------------------------------------------

  Future<void> _loadAll() async {
    await Future.wait([_loadMenu(), _loadExtras()]);
  }

  void _applyMenu(Map<String, dynamic> menu, {required bool stale}) {
    _categories = (menu['categories'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();
    _items = (menu['items'] as List<dynamic>? ?? [])
        .cast<Map<String, dynamic>>()
        .where((i) => i['is_active'] != false)
        .toList();
    _promotions = (menu['promotions'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();
    _menuStale = stale;
  }

  Future<void> _loadMenu() async {
    final cached = _state.cachedMenu;
    if (cached != null) {
      setState(() {
        _applyMenu(cached, stale: false);
        _menuLoading = false;
        _menuError = null;
      });
    } else {
      setState(() {
        _menuLoading = true;
        _menuError = null;
      });
    }
    try {
      Map<String, dynamic>? menu;
      var stale = false;
      try {
        menu = await _state.api.get('/api/menu');
        await _state.offline.saveMenuCache(menu);
      } catch (e) {
        menu = _state.cachedMenu;
        stale = true;
        if (menu == null) rethrow;
      }
      if (!mounted) return;
      _applyMenu(menu, stale: stale);
    } catch (e) {
      if (cached == null) _menuError = friendlyError(e);
    } finally {
      if (mounted) setState(() => _menuLoading = false);
    }
  }

  Future<void> _loadExtras() async {
    if (mounted) setState(() => _extrasLoading = true);
    Future<List<Map<String, dynamic>>> list(String path, String key) async {
      final res = await _state.api.get(path);
      return (res[key] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();
    }

    await Future.wait([
      () async {
        try {
          _tables = await list('/api/tables', 'tables');
        } catch (_) {
          // Tables are only needed for dine-in; the till still works without them.
        }
      }(),
      () async {
        try {
          _customers = await list('/api/customers', 'customers');
        } catch (_) {
          // Customers are optional on a bill.
        }
      }(),
      () async {
        try {
          _orders = await list('/api/orders', 'orders');
          _ordersError = null;
        } catch (e) {
          _ordersError = friendlyError(e);
        }
      }(),
      () async {
        try {
          _shifts = await list('/api/shifts', 'shifts');
          _shiftsError = null;
        } catch (e) {
          _shiftsError = friendlyError(e);
        }
      }(),
    ]);
    if (mounted) setState(() => _extrasLoading = false);
  }

  // ---------------------------------------------------------------------
  // Cart maths
  // ---------------------------------------------------------------------

  int get _subtotalPaisa => _ticket.lines.fold<int>(0, (s, l) => s + l.lineTotalPaisa);

  double get _taxRate {
    final br = _state.branches.where((b) => b['id'] == _state.activeBranchId).firstOrNull;
    return toDouble(br?['tax_rate'], 16.0);
  }

  int get _promoDiscountPaisa {
    final code = _ticket.promoCode.trim().toUpperCase();
    if (code.isEmpty) return 0;
    final promo = _promotions
        .where((p) => (p['code'] ?? '').toString().toUpperCase() == code && p['is_active'] != false)
        .firstOrNull;
    if (promo == null || _subtotalPaisa < toInt(promo['min_order_paisa'])) return 0;
    if (promo['discount_type'] == 'percent') {
      final pct = toInt(promo['discount_value']) / 100.0;
      return Money(_subtotalPaisa).percent(pct).paisa;
    }
    return toInt(promo['discount_value']);
  }

  int get _loyaltyDiscountPaisa => _ticket.redeemLoyaltyPoints * 100;
  int get _effectiveDiscount =>
      (_ticket.discountPaisa + _promoDiscountPaisa + _loyaltyDiscountPaisa).clamp(0, _subtotalPaisa);
  int get _taxPaisa => Money(_subtotalPaisa - _effectiveDiscount).percent(_taxRate).paisa;
  int get _totalPaisa => (_subtotalPaisa - _effectiveDiscount) + _taxPaisa;

  void _mutate(VoidCallback fn) {
    setState(fn);
    _cartTick.value++;
  }

  void _addLine(CartLine line) {
    _mutate(() {
      final idx = _ticket.lines.indexWhere((l) =>
          l.menuItemId == line.menuItemId &&
          l.variantId == line.variantId &&
          l.notes == line.notes &&
          l.guestLabel == line.guestLabel &&
          l.modifiers.map((m) => m['id']).join(',') == line.modifiers.map((m) => m['id']).join(','));
      if (idx >= 0) {
        _ticket.lines[idx].quantity += 1;
      } else {
        _ticket.lines.add(line);
      }
    });
  }

  Future<bool> _onTapMenuItem(Map<String, dynamic> item) async {
    if (item['is_sold_out'] == true) {
      showToast(context, '${item['name']} is sold out.', isError: true);
      return false;
    }
    final variants = (item['variants'] as List<dynamic>? ?? []);
    final modifiers = (item['modifiers'] as List<dynamic>? ?? []);
    if (variants.isEmpty && modifiers.isEmpty) {
      _addLine(CartLine(
        menuItemId: toInt(item['id']),
        itemName: item['name'].toString(),
        unitPricePaisa: toInt(item['base_price_paisa']),
      ));
      return true;
    }
    final line = await showItemOptionsDialog(context, item);
    if (line != null) _addLine(line);
    if (mounted && !isPhoneWidth(context)) _searchFocus.requestFocus();
    return line != null;
  }

  List<Map<String, dynamic>> get _filteredItems {
    final q = _searchCtrl.text.trim().toLowerCase();
    return _items.where((it) {
      if (_selectedCategoryId != null && toInt(it['category_id']) != _selectedCategoryId) return false;
      if (q.isEmpty) return true;
      return it['name'].toString().toLowerCase().contains(q) ||
          (it['sku'] ?? '').toString().toLowerCase().contains(q) ||
          (it['description'] ?? '').toString().toLowerCase().contains(q);
    }).toList();
  }

  Future<void> _addTopMatch() async {
    final list = _filteredItems;
    if (list.isEmpty) {
      showToast(context, 'No menu item matches "${_searchCtrl.text.trim()}".', isError: true);
      return;
    }
    final top = list.where((i) => i['is_sold_out'] != true).firstOrNull ?? list.first;
    final added = await _onTapMenuItem(top);
    if (!mounted) return;
    if (added) {
      _searchCtrl.clear();
      setState(() {});
    }
    _searchFocus.requestFocus();
  }

  void _newOrder() {
    setState(() {
      _ticketSeq++;
      _tickets.add(DraftTicket(label: 'Order $_ticketSeq'));
      _activeTicketIdx = _tickets.length - 1;
    });
    _cartTick.value++;
  }

  void _resetTicket(DraftTicket t) {
    final idx = _tickets.indexOf(t);
    if (idx < 0) return;
    _mutate(() => _tickets[idx] = DraftTicket(label: t.label));
  }

  void _discardTicket() {
    if (_tickets.length < 2) {
      _resetTicket(_ticket);
      return;
    }
    _mutate(() {
      _tickets.removeAt(_activeTicketIdx);
      _activeTicketIdx = (_activeTicketIdx - 1).clamp(0, _tickets.length - 1);
    });
  }

  Future<void> _confirmClearOrDiscard(DraftTicket t, {required bool discard}) async {
    if (t.lines.isNotEmpty || t.customerName.isNotEmpty || t.promoCode.isNotEmpty || t.discountPaisa > 0) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(discard ? 'Discard ${t.label}?' : 'Clear cart?'),
          content: Text(
            discard
                ? 'This closes ${t.label} and removes all ${t.itemCount} item(s) in it.'
                : 'Remove all ${t.itemCount} item(s) and reset this order?',
          ),
          actions: [
            OutlinedButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Keep order')),
            ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: ViolaColors.danger, foregroundColor: Colors.white),
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(discard ? 'Discard' : 'Clear cart'),
            ),
          ],
        ),
      );
      if (ok != true || !mounted) return;
    }
    if (discard) {
      _discardTicket();
    } else {
      _resetTicket(t);
    }
  }

  String _orderSummary(DraftTicket t) {
    final parts = <String>[
      kOrderTypeLabels[t.orderType] ?? prettyCode(t.orderType),
      if (t.orderSource != 'counter') kOrderSourceLabels[t.orderSource] ?? prettyCode(t.orderSource),
      if (t.orderType == 'dine_in') (t.tableLabel.isNotEmpty ? 'Table ${t.tableLabel}' : 'Choose table'),
      if (t.customerName.isNotEmpty) t.customerName,
      if (t.promoCode.isNotEmpty) 'Promo ${t.promoCode}',
      if (t.discountPaisa > 0) 'Discount ${formatPkr(t.discountPaisa)}',
      if (t.redeemLoyaltyPoints > 0) '${t.redeemLoyaltyPoints} pts redeemed',
    ];
    return parts.join(' • ');
  }

  Future<void> _openQuickCustomerPhoneDialog() async {
    final t = _ticket;
    final phoneCtrl = TextEditingController(text: t.customerPhone);
    final nameCtrl = TextEditingController(text: t.customerName);
    Map<String, dynamic>? found;
    var lookingUp = false;
    var applyWinback = false;

    Future<void> lookupPhone(StateSetter setModal) async {
      final ph = phoneCtrl.text.trim();
      if (ph.length < 4) {
        setModal(() => found = null);
        return;
      }
      setModal(() => lookingUp = true);
      try {
        final res = await _state.api.get('/api/customers/lookup?phone=${Uri.encodeQueryComponent(ph)}');
        final c = res['customer'] as Map<String, dynamic>?;
        setModal(() {
          found = c;
          lookingUp = false;
          if (c != null && nameCtrl.text.trim().isEmpty) {
            nameCtrl.text = (c['full_name'] ?? '').toString();
          }
          if (c != null && c['has_active_winback_discount'] == true) {
            applyWinback = true;
          }
        });
      } catch (_) {
        setModal(() => lookingUp = false);
      }
    }

    final saved = await showDialog<bool>(
      context: context,
      builder: (dCtx) => StatefulBuilder(
        builder: (dCtx, setModal) {
          final hasWinback = found != null && found!['has_active_winback_discount'] == true;
          final wbType = (found?['winback_discount_type'] ?? '').toString();
          final wbVal = toInt(found?['winback_discount_value']);
          final wbLabel = wbType == 'percent' ? '$wbVal% OFF' : '${formatPkr(wbVal)} OFF';
          final daysSince = found?['days_since_last_order'];

          return AlertDialog(
            title: const Text('Customer Phone & Name (Takeaway / Regulars)'),
            content: SizedBox(
              width: 440,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(
                      'Enter phone & name — new takeaway customers are saved automatically so you can track inactive regulars & send win-back discounts.',
                      style: ViolaType.caption12.copyWith(color: ViolaColors.muted),
                    ),
                    const SizedBox(height: ViolaSpace.s12),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: phoneCtrl,
                            autofocus: true,
                            keyboardType: TextInputType.phone,
                            decoration: const InputDecoration(
                              labelText: 'Phone Number',
                              hintText: '03xx-xxxxxxx',
                              prefixIcon: Icon(Icons.phone_outlined),
                            ),
                            onSubmitted: (_) => lookupPhone(setModal),
                          ),
                        ),
                        const SizedBox(width: ViolaSpace.s8),
                        OutlinedButton.icon(
                          onPressed: lookingUp ? null : () => lookupPhone(setModal),
                          icon: lookingUp
                              ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                              : const Icon(Icons.search, size: 18),
                          label: const Text('Check'),
                        ),
                      ],
                    ),
                    const SizedBox(height: ViolaSpace.s12),
                    TextField(
                      controller: nameCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Customer Name',
                        hintText: 'e.g. Ali Khan',
                        prefixIcon: Icon(Icons.person_outline),
                      ),
                    ),
                    if (found != null) ...[
                      const SizedBox(height: ViolaSpace.s12),
                      Container(
                        padding: const EdgeInsets.all(ViolaSpace.s12),
                        decoration: BoxDecoration(
                          color: hasWinback ? ViolaColors.successBg : ViolaColors.primaryTint,
                          borderRadius: BorderRadius.circular(ViolaRadius.md),
                          border: Border.all(
                            color: hasWinback ? ViolaColors.successBorder : ViolaColors.primaryBorder,
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Returning Customer: ${found!['full_name']}',
                              style: ViolaType.body14Bold.copyWith(
                                color: hasWinback ? ViolaColors.success : ViolaColors.primary,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              '${toInt(found!['order_count'])} orders'
                              '${daysSince != null ? ' • Last ordered $daysSince ${toInt(daysSince) == 1 ? 'day' : 'days'} ago' : ''}'
                              ' • Usually eats: ${found!['favorite_dish'] ?? '—'}',
                              style: ViolaType.caption12,
                            ),
                            if (hasWinback) ...[
                              const SizedBox(height: ViolaSpace.s8),
                              CheckboxListTile(
                                contentPadding: EdgeInsets.zero,
                                dense: true,
                                value: applyWinback,
                                onChanged: (v) => setModal(() => applyWinback = v ?? false),
                                title: Text(
                                  'Apply Win-Back Discount ($wbLabel) to this bill',
                                  style: ViolaType.body14Semi.copyWith(color: ViolaColors.success),
                                ),
                                subtitle: Text(
                                  (found!['winback_discount_reason'] ?? 'Win-back offer').toString(),
                                  style: ViolaType.caption12,
                                ),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            actions: [
              if (t.customerPhone.isNotEmpty || t.customerId != null)
                TextButton(
                  onPressed: () {
                    _mutate(() {
                      t.customerId = null;
                      t.customerPhone = '';
                      t.customerName = '';
                    });
                    Navigator.pop(dCtx, false);
                  },
                  child: const Text('Clear'),
                ),
              TextButton(onPressed: () => Navigator.pop(dCtx, false), child: const Text('Cancel')),
              ElevatedButton(
                onPressed: () => Navigator.pop(dCtx, true),
                child: const Text('Save to Order'),
              ),
            ],
          );
        },
      ),
    );

    if (saved == true) {
      final ph = phoneCtrl.text.trim();
      final nm = nameCtrl.text.trim();
      _mutate(() {
        t.customerPhone = ph;
        t.customerName = nm;
        t.customerId = found != null ? toInt(found!['id']) : null;
        if (applyWinback && found != null && found!['has_active_winback_discount'] == true) {
          final wbType = (found!['winback_discount_type'] ?? '').toString();
          final wbVal = toInt(found!['winback_discount_value']);
          final sub = _subtotalPaisa;
          final calcDiscount = wbType == 'percent'
              ? Money(sub).percent(wbVal.toDouble()).paisa
              : wbVal;
          t.discountPaisa = calcDiscount.clamp(0, sub);
          t.discountReason = 'Win-back discount (${wbType == 'percent' ? '$wbVal%' : formatPkr(wbVal)})';
        }
      });
      if (applyWinback && found != null && mounted) {
        showToast(context, 'Win-back discount applied to ${nm.isNotEmpty ? nm : ph}!');
      }
    }
    phoneCtrl.dispose();
    nameCtrl.dispose();
  }

  Future<void> _editOrderDetails() async {
    final ok = await showOrderDetailsDialog(
      context,
      ticket: _ticket,
      tables: _tables,
      customers: _customers,
      canDiscount: _state.hasPerm(Permissions.posApplyDiscount),
      subtotalPaisa: _subtotalPaisa,
    );
    if (ok == true) _mutate(() {});
  }

  // ---------------------------------------------------------------------
  // Creating orders and taking payment
  // ---------------------------------------------------------------------

  Map<String, dynamic> _orderBody(DraftTicket t) => {
        'branch_id': _state.activeBranchId,
        'register_id': _state.activeRegisterId,
        'order_type': t.orderType,
        'order_source': t.orderSource,
        'table_id': t.tableId,
        'guest_count': t.guestCount,
        'server_no': t.serverNo,
        'punch_comment': t.punchComment,
        'customer_id': t.customerId,
        'customer_name': t.customerName,
        'customer_phone': t.customerPhone,
        'delivery_address': t.deliveryAddress,
        'notes': t.notes,
        if (t.promoCode.isNotEmpty) 'promo_code': t.promoCode,
        'discount_paisa': t.discountPaisa,
        'discount_reason': t.discountReason,
        'items': t.lines.map((l) => l.toOrderItem()).toList(),
      };

  /// Creates the order once per cart state. Retrying the same cart reuses the key
  /// (and the order), so a retry can never produce a second bill.
  Future<int> _ensureOrderCreated(DraftTicket t) async {
    final sig = t.signature;
    if (t.attemptKey == null || t.attemptSignature != sig) {
      t.attemptKey = 'pos-${_state.activeRegisterId}-${DateTime.now().microsecondsSinceEpoch}';
      t.attemptSignature = sig;
      t.attemptOrderId = null;
    }
    if (t.attemptOrderId == null) {
      final created = await _state.api.post('/api/orders', {..._orderBody(t), 'idempotency_key': t.attemptKey});
      t.attemptOrderId = toInt((created['order'] as Map<String, dynamic>)['id']);
    }
    return t.attemptOrderId!;
  }

  Future<void> _startPunchMore(Map<String, dynamic> order) async {
    final oid = toInt(order['id']);
    final ono = (order['order_number'] ?? '#$oid').toString();
    setState(() {
      _section = _Section.sell;
      if (_ticket.lines.isNotEmpty || _ticket.isAppending) {
        _ticketSeq++;
        _tickets.add(DraftTicket(label: 'Add $ono'));
        _activeTicketIdx = _tickets.length - 1;
      }
      _ticket.appendToOrderId = oid;
      _ticket.appendToOrderNumber = ono;
      _ticket.orderType = (order['order_type'] ?? 'dine_in').toString();
      _ticket.tableId = order['table_id'] == null ? null : toInt(order['table_id']);
      _ticket.tableLabel = (order['table_number'] ?? '').toString();
      _ticket.serverNo = (order['server_no'] ?? '').toString();
      _ticket.guestCount = toInt(order['guest_count'], 1);
      _cartTick.value++;
    });
    if (!isPhoneWidth(context)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _searchFocus.requestFocus();
      });
    }
    showToast(context, 'Punching extra items for $ono. Tap items then "Punch & KOT".');
  }

  Future<bool> _pickTableInline() async {
    final t = _ticket;
    if (_tables.isEmpty) {
      showToast(context, 'No tables configured yet. Add tables on the Tables screen.', isError: true);
      return false;
    }
    final picked = await showDialog<Map<String, dynamic>>(
      context: context,
      builder: (dCtx) => AlertDialog(
        title: const Text('Select Dine-In Table'),
        content: SizedBox(
          width: 460,
          child: SingleChildScrollView(
            child: Wrap(
              spacing: ViolaSpace.s8,
              runSpacing: ViolaSpace.s8,
              children: [
                for (final tbl in _tables)
                  Builder(builder: (_) {
                    final tid = toInt(tbl['id']);
                    final occupied = tbl['status'] == 'occupied' && tbl['current_order_id'] != null;
                    final selected = t.tableId == tid;
                    return InkWell(
                      borderRadius: BorderRadius.circular(ViolaRadius.md),
                      onTap: () => Navigator.pop(dCtx, tbl),
                      child: Container(
                        width: 136,
                        padding: const EdgeInsets.all(ViolaSpace.s12),
                        decoration: BoxDecoration(
                          color: selected
                              ? ViolaColors.primaryTint
                              : (occupied ? ViolaColors.warningBg : ViolaColors.surface),
                          borderRadius: BorderRadius.circular(ViolaRadius.md),
                          border: Border.all(
                            color: selected
                                ? ViolaColors.primary
                                : (occupied ? ViolaColors.warningBorder : ViolaColors.border),
                            width: selected ? 2 : 1,
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text('Table ${tbl['table_number']}', style: ViolaType.body14Bold),
                            Text(
                              occupied ? 'Occupied (Tap to add)' : '${tbl['capacity'] ?? 4} seats • Free',
                              style: ViolaType.caption12.copyWith(
                                color: occupied ? ViolaColors.warning : ViolaColors.muted,
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  }),
              ],
            ),
          ),
        ),
        actions: [
          if (t.tableId != null)
            TextButton(
              onPressed: () {
                _mutate(() {
                  t.tableId = null;
                  t.tableLabel = '';
                });
                Navigator.pop(dCtx);
              },
              child: const Text('Clear table'),
            ),
          TextButton(onPressed: () => Navigator.pop(dCtx), child: const Text('Cancel')),
        ],
      ),
    );
    if (picked == null || !mounted) return false;
    final occupiedOrderId = picked['status'] == 'occupied' && picked['current_order_id'] != null
        ? toInt(picked['current_order_id'])
        : null;
    if (occupiedOrderId != null && !t.isAppending) {
      final existing = _orders.where((o) => toInt(o['id']) == occupiedOrderId).firstOrNull;
      final ono = (existing?['order_number'] ?? 'Order #$occupiedOrderId').toString();
      final append = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: Text('Table ${picked['table_number']} already has $ono'),
          content: const Text(
            'Do you want to punch these items onto that existing open bill (recommended), or start a separate bill?',
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Separate bill')),
            ElevatedButton(onPressed: () => Navigator.pop(c, true), child: const Text('Punch onto open bill')),
          ],
        ),
      );
      if (append == true) {
        _mutate(() {
          t.orderType = 'dine_in';
          t.tableId = toInt(picked['id']);
          t.tableLabel = picked['table_number'].toString();
          t.appendToOrderId = occupiedOrderId;
          t.appendToOrderNumber = ono;
        });
        return true;
      }
    }
    _mutate(() {
      t.orderType = 'dine_in';
      t.tableId = toInt(picked['id']);
      t.tableLabel = picked['table_number'].toString();
    });
    return true;
  }

  Future<void> _holdOrSendToKitchen({required bool hold}) async {
    final t = _ticket;
    if (t.lines.isEmpty) {
      showToast(context, 'Add at least one item first.', isError: true);
      return;
    }
    if (_saving) return;

    // For dine-in new orders without a table chosen, offer quick table pick once
    if (!t.isAppending && t.orderType == 'dine_in' && t.tableId == null && _tables.isNotEmpty) {
      await _pickTableInline();
      if (!mounted) return;
    }

    setState(() => _saving = true);
    try {
      int orderId;
      if (t.isAppending) {
        orderId = t.appendToOrderId!;
        await _state.api.post('/api/orders/$orderId/items', {
          'items': t.lines.map((l) => l.toOrderItem()).toList(),
          'punch_comment': t.punchComment,
        });
      } else {
        orderId = await _ensureOrderCreated(t);
      }

      if (hold && !t.isAppending) {
        await _state.api.post('/api/orders/$orderId/hold');
        if (mounted) {
          showToast(context, 'Order held. Find it under Orders.');
        }
      } else {
        // Auto-print KOT for all newly punched items so kitchen receives ticket & post-KOT guard is active!
        String kotNo = '';
        try {
          final kotRes = await _state.api.post('/api/orders/$orderId/kot', {});
          kotNo = (kotRes['kot_number'] ?? '').toString();
        } catch (_) {
          // Even if printer is offline, the order is saved & visible on Kitchen Display.
        }
        if (mounted) {
          final target = t.isAppending ? ' to ${t.appendToOrderNumber}' : '';
          showToast(
            context,
            kotNo.isNotEmpty
                ? 'Punched$target & $kotNo sent to kitchen!'
                : 'Punched$target & sent to kitchen!',
          );
        }
      }
      if (_cartSheetOpen && mounted) Navigator.of(context).pop();
      _resetTicket(t);
      await _loadExtras();
    } catch (e) {
      if (mounted) showToast(context, 'Order not saved. The cart is unchanged. ${friendlyError(e)}', isError: true);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _startPayment({Map<String, dynamic>? existingOrder}) async {
    if (_saving) return;
    final t = _ticket;
    if (existingOrder == null && t.lines.isEmpty) {
      showToast(context, 'Add items to the cart first.', isError: true);
      return;
    }

    // If appending items onto an existing open order and clicking Pay, append first then open Pay on full bill!
    if (existingOrder == null && t.isAppending) {
      setState(() => _saving = true);
      try {
        final orderId = t.appendToOrderId!;
        final res = await _state.api.post('/api/orders/$orderId/items', {
          'items': t.lines.map((l) => l.toOrderItem()).toList(),
          'punch_comment': t.punchComment,
        });
        try {
          await _state.api.post('/api/orders/$orderId/kot', {});
        } catch (_) {}
        final updatedOrder = (res['order'] as Map<String, dynamic>?);
        _resetTicket(t);
        if (mounted) setState(() => _saving = false);
        await _loadExtras();
        if (updatedOrder != null && mounted) {
          await _startPayment(existingOrder: updatedOrder);
        }
        return;
      } catch (e) {
        if (mounted) {
          setState(() => _saving = false);
          showToast(context, 'Could not add items to ${t.appendToOrderNumber}: ${friendlyError(e)}', isError: true);
        }
        return;
      }
    }

    final total = existingOrder != null ? toInt(existingOrder['total_paisa']) : _totalPaisa;
    final summary = existingOrder != null
        ? 'Bill ${existingOrder['order_number']}'
        : '${t.itemCount} ${t.itemCount == 1 ? 'item' : 'items'} • ${_orderSummary(t)}';

    final outcome = await showDialog<PayOutcome>(
      context: context,
      barrierDismissible: false,
      builder: (_) => PaymentDialog(
        totalPaisa: total,
        summary: summary,
        onSubmit: (payments) => _runCheckout(t, payments, existingOrder: existingOrder),
      ),
    );
    if (outcome == null || !mounted) return;

    if (existingOrder == null && _cartSheetOpen) Navigator.of(context).pop();
    if (outcome.savedOffline) {
      showToast(context, 'Saved on this device - waiting to sync.');
      return;
    }
    final chk = outcome.checkout ?? const {};
    final order = chk['order'] as Map<String, dynamic>?;
    final printJob = chk['print_job'] as Map<String, dynamic>?;
    _loadExtras();
    await showDialog<void>(
      context: context,
      builder: (_) => ReceiptStatusDialog(
        state: _state,
        orderId: order == null ? null : toInt(order['id']),
        order: order,
        printJob: printJob,
        kpraInvoice: chk['kpra_invoice'] as Map<String, dynamic>?,
        receiptText: printJob?['payload_text']?.toString() ?? '',
        justSaved: true,
      ),
    );
    if (mounted && !isPhoneWidth(context)) _searchFocus.requestFocus();
  }

  Future<Map<String, dynamic>?> _completedOrder(int orderId) async {
    try {
      final res = await _state.api.get('/api/orders/$orderId');
      final o = res['order'] as Map<String, dynamic>?;
      return o != null && o['status'] == 'completed' ? o : null;
    } catch (_) {
      return null;
    }
  }

  /// Saves the sale and takes payment. Throws (so the payment dialog shows an
  /// inline error with Retry) on any failure; the cart is only cleared after the
  /// sale is saved on the server or safely queued on this device.
  Future<PayOutcome> _runCheckout(
    DraftTicket t,
    List<Map<String, dynamic>> payments, {
    Map<String, dynamic>? existingOrder,
  }) async {
    if (mounted) setState(() => _saving = true);
    try {
      int orderId;
      if (existingOrder != null) {
        orderId = toInt(existingOrder['id']);
      } else {
        try {
          orderId = await _ensureOrderCreated(t);
        } on ApiError {
          rethrow;
        } catch (_) {
          return await _queueOffline(t, payments);
        }
      }

      // A previous attempt may have saved the sale even though its answer was lost.
      Map<String, dynamic> chk;
      final done = _checkoutTried.contains(orderId) ? await _completedOrder(orderId) : null;
      if (done != null) {
        chk = {'order': done, 'kpra_invoice': done['kpra_invoice'], 'print_job': null};
      } else {
        try {
          chk = await _state.api.post('/api/orders/$orderId/checkout', {
            'register_id': _state.activeRegisterId,
            'customer_id': existingOrder != null ? existingOrder['customer_id'] : t.customerId,
            'redeem_loyalty_points': existingOrder != null ? 0 : t.redeemLoyaltyPoints,
            'payments': payments,
            'print_receipt': true,
          });
        } on ApiError {
          _checkoutTried.add(orderId);
          rethrow;
        } catch (_) {
          _checkoutTried.add(orderId);
          if (existingOrder == null) return await _queueOffline(t, payments);
          throw const ApiError(0, 'Could not reach the server. The bill is still open, so you can retry.');
        }
      }
      if (existingOrder == null) _resetTicket(t);
      return PayOutcome(checkout: chk);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<PayOutcome> _queueOffline(DraftTicket t, List<Map<String, dynamic>> payments) async {
    if (t.redeemLoyaltyPoints > 0) {
      throw const ApiError(
        0,
        'Cannot reach the server, and loyalty points cannot be redeemed offline. Remove the redemption in Order details, or retry when the connection is back.',
      );
    }
    await _state.recordOfflineSale({
      'idempotency_key': t.attemptKey,
      'branch_id': _state.activeBranchId,
      'register_id': _state.activeRegisterId,
      'order_type': t.orderType,
      'order_source': t.orderSource,
      'table_id': t.tableId,
      'customer_id': t.customerId,
      'customer_name': t.customerName,
      'customer_phone': t.customerPhone,
      'delivery_address': t.deliveryAddress,
      'notes': t.notes,
      if (t.promoCode.isNotEmpty) 'promo_code': t.promoCode,
      'discount_paisa': t.discountPaisa,
      'discount_reason': t.discountReason,
      'created_at': DateTime.now().toUtc().toIso8601String(),
      'items': t.lines
          .map((l) => {...l.toOrderItem(), 'expected_unit_price_paisa': l.unitPricePaisa})
          .toList(),
      'payments': payments,
    });
    _resetTicket(t);
    return const PayOutcome(savedOffline: true);
  }

  // ---------------------------------------------------------------------
  // Order list actions
  // ---------------------------------------------------------------------

  Future<void> _resume(Map<String, dynamic> o) async {
    try {
      await _state.api.post('/api/orders/${o['id']}/resume');
      if (mounted) showToast(context, '${o['order_number']} is open again.');
      await _loadExtras();
    } catch (e) {
      if (mounted) showToast(context, 'Could not resume ${o['order_number']}: ${friendlyError(e)}', isError: true);
    }
  }

  Future<void> _refundOrVoid(Map<String, dynamic> o) async {
    final ok = await showRefundDialog(context, _state, o);
    if (ok == true) {
      if (mounted) showToast(context, 'Done. Sales, accounts, stock and the KPRA credit note are updated.');
      await _loadExtras();
    }
  }

  // ---------------------------------------------------------------------
  // Keyboard
  // ---------------------------------------------------------------------

  bool get _typingInField {
    final ctx = FocusManager.instance.primaryFocus?.context;
    if (ctx == null) return false;
    return ctx.widget is EditableText || ctx.findAncestorWidgetOfExactType<EditableText>() != null;
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent e) {
    if (e is! KeyDownEvent || _section != _Section.sell) return KeyEventResult.ignored;
    final k = e.logicalKey;
    final ctrl = HardwareKeyboard.instance.isControlPressed || HardwareKeyboard.instance.isMetaPressed;
    if ((ctrl && k == LogicalKeyboardKey.keyK) || k == LogicalKeyboardKey.f2) {
      _searchFocus.requestFocus();
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.slash && !ctrl && !_typingInField) {
      _searchFocus.requestFocus();
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.f9 || (ctrl && (k == LogicalKeyboardKey.enter || k == LogicalKeyboardKey.numpadEnter))) {
      _startPayment();
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.f8) {
      _holdOrSendToKitchen(hold: true);
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.f10) {
      _holdOrSendToKitchen(hold: false);
      return KeyEventResult.handled;
    }
    if (ctrl && k == LogicalKeyboardKey.keyN) {
      _newOrder();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  // ---------------------------------------------------------------------
  // Build
  // ---------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _state,
      builder: (context, _) {
        final phone = isPhoneWidth(context);
        final gutter = pageGutter(context);
        final openShift = _shifts.where((s) => s['status'] == 'open').firstOrNull;
        final pending = _state.pendingOfflineSales.length;
        final subtitle = openShift != null
            ? 'Cash shift open since ${formatTimePkt(openShift['opened_at'])}'
            : (_extrasLoading ? 'Checking cash shift' : 'No cash shift is open');

        final selector = SegmentedButton<_Section>(
          showSelectedIcon: false,
          style: SegmentedButton.styleFrom(
            minimumSize: const Size(48, 48),
            textStyle: ViolaType.body14Semi,
            selectedBackgroundColor: ViolaColors.primaryTint,
            selectedForegroundColor: ViolaColors.primary,
            foregroundColor: ViolaColors.ink,
          ),
          segments: [
            ButtonSegment(
              value: _Section.sell,
              label: const FittedBox(fit: BoxFit.scaleDown, child: Text('Sell', maxLines: 1)),
              icon: phone ? null : const Icon(Icons.point_of_sale_outlined),
            ),
            ButtonSegment(
              value: _Section.orders,
              label: FittedBox(fit: BoxFit.scaleDown, child: Text(_orders.isEmpty ? 'Orders' : 'Orders (${_orders.length})', maxLines: 1)),
              icon: phone ? null : const Icon(Icons.receipt_long_outlined),
            ),
            ButtonSegment(
              value: _Section.shift,
              label: const FittedBox(fit: BoxFit.scaleDown, child: Text('Shift', maxLines: 1)),
              icon: phone ? null : const Icon(Icons.lock_clock_outlined),
            ),
          ],
          selected: {_section},
          onSelectionChanged: (s) {
            setState(() => _section = s.first);
            if (_section == _Section.sell && !phone) {
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted) _searchFocus.requestFocus();
              });
            }
          },
        );

        return Focus(
          onKeyEvent: _onKey,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: EdgeInsets.fromLTRB(gutter, phone ? ViolaSpace.s12 : ViolaSpace.s16, gutter, ViolaSpace.s8),
                child: PageHeader(
                  title: 'Sales',
                  subtitle: subtitle,
                  actions: phone ? const [] : [selector],
                  primaryAction: phone
                      ? null
                      : ElevatedButton.icon(
                          onPressed: _newOrder,
                          icon: const Icon(Icons.add_outlined, size: 18),
                          label: const Text('New order'),
                        ),
                ),
              ),
              if (phone)
                Padding(
                  padding: EdgeInsets.fromLTRB(gutter, 0, gutter, ViolaSpace.s8),
                  child: SizedBox(width: double.infinity, child: selector),
                ),
              if (pending > 0)
                Padding(
                  padding: EdgeInsets.fromLTRB(gutter, 0, gutter, ViolaSpace.s8),
                  child: _offlineBanner(pending),
                ),
              SizedBox(
                height: 2,
                child: (_saving || ((_menuLoading || _extrasLoading) && _items.isNotEmpty))
                    ? const LinearProgressIndicator(minHeight: 2, color: ViolaColors.primary)
                    : null,
              ),
              Expanded(
                child: IndexedStack(
                  index: _section.index,
                  sizing: StackFit.expand,
                  children: [
                    _buildSell(),
                    PosOrdersView(
                      state: _state,
                      orders: _orders,
                      loading: _extrasLoading,
                      error: _ordersError,
                      onRefresh: _loadExtras,
                      onPay: (o) => _startPayment(existingOrder: o),
                      onPunchMore: _startPunchMore,
                      onResume: _resume,
                      onSplit: (o) => showSplitBillDialog(context, _state, o),
                      onReceipt: (o) => ReceiptStatusDialog.showForOrder(context, _state, toInt(o['id'])),
                      onRefund: _refundOrVoid,
                    ),
                    PosShiftView(
                      state: _state,
                      shifts: _shifts,
                      loading: _extrasLoading,
                      error: _shiftsError,
                      onRefresh: _loadExtras,
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _offlineBanner(int pending) {
    return Container(
      padding: const EdgeInsets.all(ViolaSpace.s12),
      decoration: BoxDecoration(
        color: ViolaColors.warningBg,
        borderRadius: BorderRadius.circular(ViolaRadius.md),
        border: Border.all(color: ViolaColors.warningBorder),
      ),
      child: Row(
        children: [
          const Icon(Icons.cloud_off_outlined, size: 20, color: ViolaColors.warning),
          const SizedBox(width: ViolaSpace.s8),
          Expanded(
            child: Text(
              'Saved on this device - waiting to sync. $pending ${pending == 1 ? 'sale' : 'sales'} will upload when the connection is back.',
              style: ViolaType.body14Semi.copyWith(color: ViolaColors.warning),
            ),
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------------
  // Sell section
  // ---------------------------------------------------------------------

  Widget _buildSell() {
    if (_menuLoading && _items.isEmpty) return const Center(child: CircularProgressIndicator());
    if (_menuError != null && _items.isEmpty) {
      return ErrorRetryPanel(message: _menuError!, onRetry: _loadMenu);
    }
    return LayoutBuilder(builder: (context, c) {
      final wide = c.maxWidth >= 840;
      final gutter = pageGutter(context);
      if (wide) {
        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: Padding(
                padding: EdgeInsets.only(left: gutter, right: ViolaSpace.s16),
                child: _buildMenuPanel(wide: true),
              ),
            ),
            SizedBox(
              width: 400,
              child: Container(
                decoration: const BoxDecoration(
                  color: ViolaColors.surface,
                  border: Border(left: BorderSide(color: ViolaColors.border)),
                ),
                child: _buildCart(),
              ),
            ),
          ],
        );
      }
      return Column(
        children: [
          Expanded(
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: gutter),
              child: _buildMenuPanel(wide: false),
            ),
          ),
          _buildCartBar(),
        ],
      );
    });
  }

  Widget _buildMenuPanel({required bool wide}) {
    final filtered = _filteredItems;
    final selectedCat = _selectedCategoryId;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _searchCtrl,
                focusNode: _searchFocus,
                textInputAction: TextInputAction.done,
                onChanged: (_) => setState(() {}),
                onSubmitted: (_) => _addTopMatch(),
                decoration: InputDecoration(
                  hintText: wide ? 'Search menu (Enter adds top match)' : 'Search menu',
                  prefixIcon: const Icon(Icons.search_outlined),
                  suffixIcon: _searchCtrl.text.isEmpty
                      ? null
                      : IconButton(
                          tooltip: 'Clear search',
                          onPressed: () {
                            _searchCtrl.clear();
                            setState(() {});
                            _searchFocus.requestFocus();
                          },
                          icon: const Icon(Icons.close_outlined),
                        ),
                ),
              ),
            ),
            const SizedBox(width: ViolaSpace.s8),
            IconButton(
              tooltip: 'Refresh menu',
              onPressed: _menuLoading ? null : _loadMenu,
              icon: const Icon(Icons.refresh_outlined),
            ),
          ],
        ),
        const SizedBox(height: ViolaSpace.s8),
        if (wide)
          Wrap(
            spacing: ViolaSpace.s8,
            runSpacing: ViolaSpace.s8,
            children: [
              OptionChip(label: 'All', selected: selectedCat == null, onTap: () => setState(() => _selectedCategoryId = null)),
              for (final c in _categories)
                OptionChip(
                  label: c['name'].toString(),
                  selected: selectedCat == toInt(c['id']),
                  onTap: () => setState(() => _selectedCategoryId = toInt(c['id'])),
                ),
            ],
          )
        else
          DropdownButtonFormField<int?>(
            initialValue: selectedCat,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'Category'),
            items: [
              const DropdownMenuItem<int?>(value: null, child: Text('All items')),
              for (final c in _categories) DropdownMenuItem<int?>(value: toInt(c['id']), child: Text(c['name'].toString())),
            ],
            onChanged: (v) => setState(() => _selectedCategoryId = v),
          ),
        if (_menuStale) ...[
          const SizedBox(height: ViolaSpace.s8),
          const InlineError('Could not reach the server. Showing the menu saved on this device; prices may be out of date.'),
        ],
        const SizedBox(height: ViolaSpace.s12),
        Expanded(
          child: _items.isEmpty
              ? const EmptyStatePanel(
                  icon: Icons.restaurant_menu_outlined,
                  title: 'The menu is empty',
                  message: 'Add items on the Menu screen, then come back to sell them.',
                )
              : filtered.isEmpty
                  ? EmptyStatePanel(
                      icon: Icons.search_off_outlined,
                      title: 'No menu items found',
                      message: 'Try a different search or category.',
                      actionLabel: 'Show all items',
                      onAction: () {
                        _searchCtrl.clear();
                        setState(() => _selectedCategoryId = null);
                      },
                    )
                  : wide
                      ? GridView.builder(
                          padding: const EdgeInsets.only(bottom: ViolaSpace.s16),
                          gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                            maxCrossAxisExtent: 280,
                            mainAxisExtent: 92,
                            crossAxisSpacing: ViolaSpace.s8,
                            mainAxisSpacing: ViolaSpace.s8,
                          ),
                          itemCount: filtered.length,
                          itemBuilder: (_, i) => _menuTile(filtered[i], highlight: i == 0 && _searchCtrl.text.isNotEmpty),
                        )
                      : ListView.separated(
                          padding: const EdgeInsets.only(bottom: ViolaSpace.s12),
                          itemCount: filtered.length,
                          separatorBuilder: (_, __) => const SizedBox(height: ViolaSpace.s8),
                          itemBuilder: (_, i) => SizedBox(height: 84, child: _menuTile(filtered[i])),
                        ),
        ),
      ],
    );
  }

  Widget _menuTile(Map<String, dynamic> item, {bool highlight = false}) {
    final soldOut = item['is_sold_out'] == true;
    final variants = (item['variants'] as List<dynamic>? ?? []);
    final hasOptions = variants.isNotEmpty || (item['modifiers'] as List<dynamic>? ?? []).isNotEmpty;
    final desc = (item['description'] ?? '').toString().trim();
    final caption = soldOut
        ? 'Sold out'
        : desc.isNotEmpty
            ? desc
            : (hasOptions ? 'Choose size or extras' : '');
    final price = variants.length > 1 ? 'From ${formatPkr(item['base_price_paisa'])}' : formatPkr(item['base_price_paisa']);
    return Tooltip(
      message: desc.isNotEmpty ? '${item['name']}\n$desc' : item['name'].toString(),
      waitDuration: const Duration(milliseconds: 500),
      child: Semantics(
        button: true,
        label: '${item['name']}, $price${soldOut ? ', sold out' : ''}',
        child: Material(
          color: soldOut ? ViolaColors.surfaceSubtle : ViolaColors.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(ViolaRadius.md),
            side: BorderSide(color: highlight ? ViolaColors.primary : ViolaColors.border, width: highlight ? 2 : 1),
          ),
          child: InkWell(
            onTap: () => _onTapMenuItem(item),
            borderRadius: BorderRadius.circular(ViolaRadius.md),
            focusColor: ViolaColors.primaryTint,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: ViolaSpace.s12, vertical: ViolaSpace.s4),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          item['name'].toString(),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: ViolaType.body14Semi.copyWith(color: soldOut ? ViolaColors.muted : ViolaColors.ink),
                        ),
                        if (caption.isNotEmpty)
                          Text(
                            caption,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: soldOut
                                ? ViolaType.caption12Semi.copyWith(color: ViolaColors.danger)
                                : ViolaType.caption12.copyWith(color: ViolaColors.muted),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(width: ViolaSpace.s8),
                  Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Text(price, style: ViolaType.amount14(color: soldOut ? ViolaColors.muted : ViolaColors.primary)),
                      if (hasOptions && !soldOut)
                        Text(
                          variants.length > 1 ? '${variants.length} sizes' : 'Extras',
                          style: ViolaType.caption12.copyWith(color: ViolaColors.subtle, fontSize: 10),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------
  // Cart
  // ---------------------------------------------------------------------

  Widget _buildCartBar() {
    final t = _ticket;
    final empty = t.lines.isEmpty;
    return Container(
      padding: const EdgeInsets.fromLTRB(ViolaSpace.s16, ViolaSpace.s8, ViolaSpace.s16, ViolaSpace.s8),
      decoration: const BoxDecoration(
        color: ViolaColors.surface,
        border: Border(top: BorderSide(color: ViolaColors.border)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  empty ? '${t.label} • Empty cart' : '${t.label} • ${t.itemCount} ${t.itemCount == 1 ? 'item' : 'items'}',
                  style: ViolaType.caption12Semi,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                Text(empty ? 'Tap items or set details' : formatPkr(_totalPaisa),
                    style: empty ? ViolaType.body14.copyWith(color: ViolaColors.muted) : ViolaType.amount16()),
              ],
            ),
          ),
          const SizedBox(width: ViolaSpace.s8),
          OutlinedButton.icon(
            style: OutlinedButton.styleFrom(minimumSize: const Size(48, 48), padding: const EdgeInsets.symmetric(horizontal: ViolaSpace.s12)),
            onPressed: _newOrder,
            icon: const Icon(Icons.add_outlined, size: 18),
            label: const Text('New'),
          ),
          const SizedBox(width: ViolaSpace.s8),
          ElevatedButton.icon(
            style: ElevatedButton.styleFrom(minimumSize: const Size(48, 48)),
            onPressed: _openCartSheet,
            icon: const Icon(Icons.shopping_bag_outlined, size: 18),
            label: Text(empty ? 'Cart' : 'View cart'),
          ),
        ],
      ),
    );
  }

  Future<void> _openCartSheet() async {
    _cartSheetOpen = true;
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        fullscreenDialog: true,
        builder: (ctx) => ValueListenableBuilder<int>(
          valueListenable: _cartTick,
          builder: (ctx, _, __) => Scaffold(
            backgroundColor: ViolaColors.surface,
            body: SafeArea(
              child: Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(ViolaSpace.s4, ViolaSpace.s4, ViolaSpace.s16, 0),
                    child: Row(
                      children: [
                        IconButton(
                          tooltip: 'Back to menu',
                          icon: const Icon(Icons.arrow_back_outlined),
                          onPressed: () => Navigator.of(ctx).pop(),
                        ),
                        const Text('Cart', style: ViolaType.title20),
                      ],
                    ),
                  ),
                  Expanded(child: _buildCart(inSheet: true)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    _cartSheetOpen = false;
  }

  Widget _buildCart({bool inSheet = false}) {
    final t = _ticket;
    final empty = t.lines.isEmpty;
    final phone = isPhoneWidth(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(ViolaSpace.s16, ViolaSpace.s12, ViolaSpace.s8, 0),
          child: Row(
            children: [
              Expanded(
                child: inSheet
                    ? Text('${t.label} • ${t.itemCount} ${t.itemCount == 1 ? 'item' : 'items'}', style: ViolaType.body14Semi)
                    : Text('Cart • ${t.label}', style: ViolaType.body16Bold),
              ),
              PopupMenuButton<String>(
                tooltip: 'More order actions',
                icon: const Icon(Icons.more_vert_outlined),
                onSelected: (v) {
                  switch (v) {
                    case 'hold':
                      _holdOrSendToKitchen(hold: true);
                    case 'kitchen':
                      _holdOrSendToKitchen(hold: false);
                    case 'new':
                      _newOrder();
                    case 'clear':
                      _confirmClearOrDiscard(t, discard: false);
                    case 'discard':
                      _confirmClearOrDiscard(t, discard: true);
                  }
                },
                itemBuilder: (_) => [
                  PopupMenuItem(value: 'hold', enabled: !empty && !_saving, child: Text(phone ? 'Hold order for later' : 'Hold order for later (F8)')),
                  PopupMenuItem(value: 'kitchen', enabled: !empty && !_saving, child: const Text('Send to kitchen, pay later')),
                  PopupMenuItem(value: 'new', child: Text(phone ? 'Start another order' : 'Start another order (Ctrl+N)')),
                  PopupMenuItem(value: 'clear', enabled: !empty, child: const Text('Clear cart')),
                  if (_tickets.length > 1) const PopupMenuItem(value: 'discard', child: Text('Discard this order')),
                ],
              ),
            ],
          ),
        ),
        if (_tickets.length > 1)
          Padding(
            padding: const EdgeInsets.fromLTRB(ViolaSpace.s16, 0, ViolaSpace.s16, ViolaSpace.s8),
            child: Wrap(
              spacing: ViolaSpace.s8,
              runSpacing: ViolaSpace.s8,
              children: [
                for (var i = 0; i < _tickets.length; i++)
                  OptionChip(
                    label: '${_tickets[i].label} (${_tickets[i].itemCount})',
                    selected: i == _activeTicketIdx,
                    onTap: () => _mutate(() => _activeTicketIdx = i),
                  ),
              ],
            ),
          ),
        if (t.isAppending)
          Container(
            margin: const EdgeInsets.fromLTRB(ViolaSpace.s16, ViolaSpace.s4, ViolaSpace.s16, ViolaSpace.s8),
            padding: const EdgeInsets.symmetric(horizontal: ViolaSpace.s12, vertical: ViolaSpace.s8),
            decoration: BoxDecoration(
              color: ViolaColors.primaryTint,
              borderRadius: BorderRadius.circular(ViolaRadius.md),
              border: Border.all(color: ViolaColors.primaryBorder),
            ),
            child: Row(
              children: [
                const Icon(Icons.add_shopping_cart_outlined, size: 18, color: ViolaColors.primary),
                const SizedBox(width: ViolaSpace.s8),
                Expanded(
                  child: Text(
                    'Adding items to ${t.appendToOrderNumber}${t.tableLabel.isNotEmpty ? ' • Table ${t.tableLabel}' : ''}',
                    style: ViolaType.caption12Semi.copyWith(color: ViolaColors.primary),
                  ),
                ),
                InkWell(
                  onTap: () => _mutate(() {
                    t.appendToOrderId = null;
                    t.appendToOrderNumber = '';
                  }),
                  child: const Padding(
                    padding: EdgeInsets.all(4),
                    child: Icon(Icons.close, size: 16, color: ViolaColors.primary),
                  ),
                ),
              ],
            ),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(ViolaSpace.s16, ViolaSpace.s4, ViolaSpace.s16, ViolaSpace.s8),
          child: Wrap(
            spacing: ViolaSpace.s8,
            runSpacing: ViolaSpace.s8,
            children: [
              for (final ot in OrderType.values)
                ChoiceChip(
                  label: Text(ot.label),
                  selected: t.orderType == ot.code,
                  onSelected: t.isAppending
                      ? null
                      : (_) => _mutate(() {
                            t.orderType = ot.code;
                            if (ot != OrderType.dineIn) {
                              t.tableId = null;
                              t.tableLabel = '';
                            }
                          }),
                ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(ViolaSpace.s16, 0, ViolaSpace.s16, ViolaSpace.s8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(_orderSummary(t), maxLines: 2, overflow: TextOverflow.ellipsis, style: ViolaType.body14.copyWith(color: ViolaColors.muted)),
                  ),
                  const SizedBox(width: ViolaSpace.s8),
                  OutlinedButton.icon(
                    onPressed: _editOrderDetails,
                    icon: const Icon(Icons.tune_outlined, size: 18),
                    label: const Text('Details'),
                  ),
                ],
              ),
              const SizedBox(height: ViolaSpace.s8),
              // Fast inline Table / Customer Phone+Name / Server / Guests / Comment strip
              Wrap(
                spacing: ViolaSpace.s8,
                runSpacing: ViolaSpace.s4,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  if (t.orderType == 'dine_in')
                    ActionChip(
                      avatar: Icon(
                        Icons.table_restaurant_outlined,
                        size: 16,
                        color: t.tableId != null ? ViolaColors.primary : ViolaColors.warning,
                      ),
                      backgroundColor: t.tableId != null ? ViolaColors.primaryTint : ViolaColors.warningBg,
                      label: Text(
                        t.tableLabel.isNotEmpty ? 'Table ${t.tableLabel}' : '+ Pick Table',
                        style: ViolaType.caption12Semi.copyWith(
                          color: t.tableId != null ? ViolaColors.primary : ViolaColors.warning,
                        ),
                      ),
                      onPressed: _pickTableInline,
                    ),
                  ActionChip(
                    avatar: Icon(
                      Icons.phone_outlined,
                      size: 16,
                      color: t.customerPhone.isNotEmpty ? ViolaColors.primary : null,
                    ),
                    backgroundColor: t.customerPhone.isNotEmpty
                        ? ViolaColors.primaryTint
                        : (t.orderType == 'takeaway' ? ViolaColors.warningBg : null),
                    label: Text(
                      t.customerPhone.isNotEmpty
                          ? '${t.customerName.isNotEmpty ? '${t.customerName} • ' : ''}${t.customerPhone}'
                          : (t.orderType == 'takeaway' ? '+ Takeaway Phone & Name' : '+ Customer Phone'),
                      style: t.customerPhone.isNotEmpty
                          ? ViolaType.caption12Semi.copyWith(color: ViolaColors.primary)
                          : null,
                    ),
                    onPressed: _openQuickCustomerPhoneDialog,
                  ),
                  ActionChip(
                    avatar: const Icon(Icons.badge_outlined, size: 16),
                    label: Text(t.serverNo.isEmpty ? 'Server #' : 'Server: ${t.serverNo}'),
                    onPressed: () async {
                      final ctrl = TextEditingController(text: t.serverNo);
                      final v = await showDialog<String>(
                        context: context,
                        builder: (dCtx) => AlertDialog(
                          title: const Text('Server / Waiter Number'),
                          content: TextField(
                            controller: ctrl,
                            autofocus: true,
                            decoration: const InputDecoration(labelText: 'Server No or Name (e.g. S-01)'),
                          ),
                          actions: [
                            TextButton(onPressed: () => Navigator.pop(dCtx), child: const Text('Cancel')),
                            ElevatedButton(onPressed: () => Navigator.pop(dCtx, ctrl.text.trim()), child: const Text('Set')),
                          ],
                        ),
                      );
                      ctrl.dispose();
                      if (v != null) _mutate(() => t.serverNo = v);
                    },
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: ViolaColors.surfaceSubtle,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: ViolaColors.border),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.people_outline, size: 15, color: ViolaColors.muted),
                        const SizedBox(width: 4),
                        InkWell(
                          onTap: t.guestCount > 1 ? () => _mutate(() => t.guestCount--) : null,
                          child: const Padding(
                            padding: EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                            child: Icon(Icons.remove, size: 15),
                          ),
                        ),
                        Text('${t.guestCount} pax', style: ViolaType.caption12Semi),
                        InkWell(
                          onTap: () => _mutate(() => t.guestCount++),
                          child: const Padding(
                            padding: EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                            child: Icon(Icons.add, size: 15),
                          ),
                        ),
                      ],
                    ),
                  ),
                  ActionChip(
                    avatar: const Icon(Icons.comment_outlined, size: 16),
                    label: Text(t.punchComment.isEmpty ? 'Punch comment' : t.punchComment),
                    onPressed: () async {
                      final ctrl = TextEditingController(text: t.punchComment);
                      final v = await showDialog<String>(
                        context: context,
                        builder: (dCtx) => AlertDialog(
                          title: const Text('Punching Comment (Kitchen & Audit)'),
                          content: TextField(
                            controller: ctrl,
                            autofocus: true,
                            maxLines: 2,
                            decoration: const InputDecoration(labelText: 'Special instruction / comment'),
                          ),
                          actions: [
                            TextButton(onPressed: () => Navigator.pop(dCtx), child: const Text('Cancel')),
                            ElevatedButton(onPressed: () => Navigator.pop(dCtx, ctrl.text.trim()), child: const Text('Save')),
                          ],
                        ),
                      );
                      ctrl.dispose();
                      if (v != null) _mutate(() => t.punchComment = v);
                    },
                  ),
                  if (!empty)
                    ActionChip(
                      avatar: const Icon(Icons.science_outlined, size: 16, color: ViolaColors.primary),
                      label: const Text('Recipe Usage'),
                      onPressed: () async {
                        try {
                          final res = await _state.api.post('/api/orders/preview-recipe', {
                            'items': t.lines.map((l) => l.toOrderItem()).toList(),
                          });
                          final ings = (res['ingredients'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();
                          if (!mounted) return;
                          showDialog(
                            context: context,
                            builder: (dCtx) => AlertDialog(
                              title: const Text('Kitchen Recipe Ingredient Breakdown'),
                              content: SizedBox(
                                width: 400,
                                child: ings.isEmpty
                                    ? const Text('No recipes configured yet for the items in this cart.')
                                    : Column(
                                        mainAxisSize: MainAxisSize.min,
                                        children: [
                                          for (final i in ings)
                                            ListTile(
                                              dense: true,
                                              contentPadding: EdgeInsets.zero,
                                              title: Text((i['ingredient_name'] ?? '').toString(), style: ViolaType.body14Semi),
                                              subtitle: Text('Est. cost: ${formatPkr(toInt(i['estimated_cost_paisa']))}'),
                                              trailing: Text((i['friendly_quantity'] ?? '').toString(), style: ViolaType.amount14()),
                                            ),
                                        ],
                                      ),
                              ),
                              actions: [
                                ElevatedButton(onPressed: () => Navigator.pop(dCtx), child: const Text('Close')),
                              ],
                            ),
                          );
                        } catch (e) {
                          if (mounted) showToast(context, friendlyError(e), isError: true);
                        }
                      },
                    ),
                ],
              ),
            ],
          ),
        ),
        const Divider(),
        Expanded(
          child: empty
              ? const Center(
                  child: Padding(
                    padding: EdgeInsets.all(ViolaSpace.s24),
                    child: Text(
                      'The cart is empty. Tap a menu item to add it.',
                      textAlign: TextAlign.center,
                      style: ViolaType.body14,
                    ),
                  ),
                )
              : ListView.separated(
                  padding: const EdgeInsets.symmetric(horizontal: ViolaSpace.s16, vertical: ViolaSpace.s4),
                  itemCount: t.lines.length,
                  separatorBuilder: (_, __) => const Divider(),
                  itemBuilder: (_, i) => _cartLine(t.lines[i]),
                ),
        ),
        Container(
          padding: const EdgeInsets.all(ViolaSpace.s16),
          decoration: const BoxDecoration(
            color: ViolaColors.surface,
            border: Border(top: BorderSide(color: ViolaColors.border)),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _totalRow('Subtotal (${t.itemCount} ${t.itemCount == 1 ? 'item' : 'items'})', formatPkr(_subtotalPaisa)),
              if (_effectiveDiscount > 0) _totalRow('Discount', '-${formatPkr(_effectiveDiscount)}'),
              _totalRow('Sales tax (${_taxRate.toStringAsFixed(_taxRate % 1 == 0 ? 0 : 1)}%)', formatPkr(_taxPaisa)),
              const SizedBox(height: ViolaSpace.s4),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(t.isAppending ? 'Added total' : 'Total', style: ViolaType.title20),
                  Flexible(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerRight,
                      child: Text(formatPkr(_totalPaisa), style: ViolaType.amount24()),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: ViolaSpace.s12),
              Row(
                children: [
                  if (!t.isAppending) ...[
                    Expanded(
                      child: Tooltip(
                        message: phone ? 'Hold order' : 'Hold order (F8)',
                        child: OutlinedButton.icon(
                          onPressed: empty || _saving ? null : () => _holdOrSendToKitchen(hold: true),
                          icon: const Icon(Icons.pause_circle_outline, size: 18),
                          label: const Text('Hold'),
                        ),
                      ),
                    ),
                    const SizedBox(width: ViolaSpace.s8),
                  ],
                  Expanded(
                    child: Tooltip(
                      message: phone ? 'Punch order & print KOT' : 'Punch & Print KOT (F10)',
                      child: OutlinedButton.icon(
                        onPressed: empty || _saving ? null : () => _holdOrSendToKitchen(hold: false),
                        icon: const Icon(Icons.print_outlined, size: 18),
                        label: Text(t.isAppending ? 'Add & KOT' : 'Punch & KOT'),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: ViolaSpace.s8),
              Tooltip(
                message: phone ? 'Take payment' : 'Pay (F9)',
                child: ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(minimumSize: const Size.fromHeight(56), textStyle: ViolaType.body16Bold),
                  onPressed: empty || _saving ? null : () => _startPayment(),
                  icon: const Icon(Icons.payments_outlined, size: 20),
                  label: Text(
                    empty
                        ? 'Pay'
                        : (t.isAppending ? 'Add & Pay Bill' : 'Pay ${formatPkr(_totalPaisa)}'),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Future<void> _editQuantityDirect(CartLine l) async {
    final ctrl = TextEditingController(text: '${l.quantity}');
    final res = await showDialog<int>(
      context: context,
      builder: (dCtx) => AlertDialog(
        title: Text('Quantity — ${l.displayName}'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          keyboardType: TextInputType.number,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          decoration: const InputDecoration(
            labelText: 'Quantity (0 removes item)',
            hintText: 'e.g. 5',
          ),
          onSubmitted: (_) => Navigator.pop(dCtx, int.tryParse(ctrl.text.trim())),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dCtx), child: const Text('Cancel')),
          ElevatedButton(
            onPressed: () => Navigator.pop(dCtx, int.tryParse(ctrl.text.trim())),
            child: const Text('Set'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (res == null || !mounted) return;
    _mutate(() {
      if (res <= 0) {
        _ticket.lines.remove(l);
      } else {
        l.quantity = res.clamp(1, 999);
      }
    });
  }

  Widget _cartLine(CartLine l) {
    final unitEach = l.unitPricePaisa + l.modPrice;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: ViolaSpace.s4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(ViolaRadius.sm),
            onTap: () async {
              final ok = await showLineEditDialog(context, l);
              if (ok == true) _mutate(() {});
            },
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: ViolaSpace.s4),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(l.displayName, style: ViolaType.body14Bold),
                        Text(
                          '${formatPkr(unitEach)} each${l.detailLine.isNotEmpty ? ' • ${l.detailLine}' : ''}',
                          style: ViolaType.caption12,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: ViolaSpace.s8),
                  ConstrainedBox(
                    constraints: const BoxConstraints(minWidth: 84, maxWidth: 140),
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerRight,
                      child: Text(formatPkr(l.lineTotalPaisa), textAlign: TextAlign.right, maxLines: 1, style: ViolaType.amount14()),
                    ),
                  ),
                ],
              ),
            ),
          ),
          Row(
            children: [
              // Pressing '-' at quantity 1 smoothly decrements to 0 and removes the item ("tea idea")
              IconButton(
                tooltip: l.quantity > 1 ? 'One less ${l.itemName}' : 'Set ${l.itemName} to 0 (remove)',
                icon: const Icon(Icons.remove_circle_outline),
                onPressed: () => _mutate(() {
                  if (l.quantity > 1) {
                    l.quantity--;
                  } else {
                    _ticket.lines.remove(l);
                  }
                }),
              ),
              InkWell(
                borderRadius: BorderRadius.circular(ViolaRadius.sm),
                onTap: () => _editQuantityDirect(l),
                child: Container(
                  constraints: const BoxConstraints(minWidth: 38),
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(
                    color: ViolaColors.surfaceSubtle,
                    borderRadius: BorderRadius.circular(ViolaRadius.sm),
                    border: Border.all(color: ViolaColors.border),
                  ),
                  child: Text('${l.quantity}', textAlign: TextAlign.center, style: ViolaType.amount16()),
                ),
              ),
              IconButton(
                tooltip: 'One more ${l.itemName}',
                icon: const Icon(Icons.add_circle_outline),
                onPressed: () => _mutate(() => l.quantity++),
              ),
              const Spacer(),
              IconButton(
                tooltip: 'Remove ${l.itemName}',
                icon: const Icon(Icons.delete_outline),
                onPressed: () => _mutate(() => _ticket.lines.remove(l)),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _totalRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(bottom: ViolaSpace.s4),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(label, style: ViolaType.body14.copyWith(color: ViolaColors.muted)),
          Text(value, style: ViolaType.amount14(bold: false)),
        ],
      ),
    );
  }
}
