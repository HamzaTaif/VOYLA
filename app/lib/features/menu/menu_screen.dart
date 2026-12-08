import 'package:flutter/material.dart';
import 'package:viola_shared/viola_shared.dart';
import '../../core/format/labels.dart';
import '../../core/state/app_state.dart';
import '../../core/theme/viola_theme.dart';
import '../../core/widgets/common_widgets.dart';
import '../tables/screen_controls.dart';

const _stationOptions = [
  ('espresso_bar', 'Espresso bar'),
  ('hot_kitchen', 'Hot kitchen'),
  ('bakery', 'Bakery'),
];

const _statusOptions = [
  ('all', 'Any status'),
  ('available', 'Available'),
  ('sold_out', 'Sold out'),
  ('hidden', 'Hidden'),
];

final _pricePattern = RegExp(r'^\d+(\.\d{1,2})?$');

/// Parses a PKR amount typed by staff into paisa; null when it is not a valid amount.
int? _paisaFrom(String text) {
  final clean = text.replaceAll(',', '').trim();
  if (!_pricePattern.hasMatch(clean)) return null;
  try {
    return Money.parse(clean).paisa;
  } catch (_) {
    return null;
  }
}

/// Paisa as the plain number typed in a price field (no currency prefix).
String _priceField(dynamic paisa) {
  final p = toInt(paisa);
  return p % 100 == 0 ? '${p ~/ 100}' : (p / 100).toStringAsFixed(2);
}

class MenuScreen extends StatefulWidget {
  final ViolaAppState state;
  const MenuScreen({super.key, required this.state});

  @override
  State<MenuScreen> createState() => _MenuScreenState();
}

class _MenuScreenState extends State<MenuScreen> {
  String _section = 'items';
  String _categoryFilter = 'all';
  String _statusFilter = 'all';
  final TextEditingController _search = TextEditingController();

  List<Map<String, dynamic>> _categories = [];
  List<Map<String, dynamic>> _items = [];
  List<Map<String, dynamic>> _modifiers = [];
  List<Map<String, dynamic>> _promotions = [];
  bool _loading = true;
  String? _loadError;
  String? _notice;
  final Set<int> _busyIds = {};
  final Map<int, String> _rowErrors = {};
  int _lastTick = 0;
  int _lastNavId = 0;
  int? _pendingEditId;

  bool get _canManage => widget.state.hasPerm(Permissions.menuManage);
  bool get _canToggle => widget.state.hasPerm(Permissions.menuToggleAvailability);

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
    _search.dispose();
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
    if (req == null || req.screen != 'menu' || req.id == _lastNavId) return;
    _lastNavId = req.id;
    const sections = ['items', 'combos', 'extras', 'promos'];
    if (req.section != null && sections.contains(req.section)) {
      setState(() => _section = req.section!);
    }
    final q = req.args['query']?.toString();
    if (q != null && q.isNotEmpty) {
      setState(() {
        _section = 'items';
        _search.text = q;
      });
    }
    if (req.args['item_id'] != null) {
      _pendingEditId = toInt(req.args['item_id']);
      if (!_loading) _runPendingEdit();
    }
  }

  void _runPendingEdit() {
    final id = _pendingEditId;
    if (id == null || !mounted) return;
    _pendingEditId = null;
    final item = _items.where((i) => toInt(i['id']) == id).firstOrNull;
    if (item == null) {
      setState(() => _notice = 'That menu item no longer exists.');
      return;
    }
    if (_canManage) {
      _editItem(item);
    } else {
      setState(() {
        _section = 'items';
        _search.text = item['name'].toString();
      });
    }
  }

  Future<void> _load({bool silent = false}) async {
    if (!silent) {
      setState(() {
        _loading = true;
        _loadError = null;
      });
    }
    try {
      final res = await widget.state.api.get('/api/menu');
      List<Map<String, dynamic>> rows(String k) => (res[k] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();
      if (!mounted) return;
      setState(() {
        _categories = rows('categories');
        _items = rows('items');
        _modifiers = rows('modifiers');
        _promotions = rows('promotions');
        _loadError = null;
        _loading = false;
      });
      _runPendingEdit();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        if (!silent || _items.isEmpty) _loadError = errorText(e);
        _loading = false;
      });
    }
  }

  String _categoryName(dynamic id) {
    final c = _categories.where((c) => toInt(c['id']) == toInt(id)).firstOrNull;
    return c?['name']?.toString() ?? 'No category';
  }

  String _stationName(dynamic code) => prettyCode(code);

  // ---------------------------------------------------------------- actions

  Future<void> _toggleSoldOut(Map<String, dynamic> item, bool soldOut) async {
    final id = toInt(item['id']);
    setState(() {
      _busyIds.add(id);
      _rowErrors.remove(id);
    });
    try {
      await widget.state.api.patch('/api/menu/items/$id/sold-out', {'is_sold_out': soldOut});
      if (!mounted) return;
      setState(() {
        item['is_sold_out'] = soldOut;
        _notice = '${item['name']} is now ${soldOut ? 'sold out' : 'available'}. The till shows this immediately.';
      });
    } catch (e) {
      if (mounted) setState(() => _rowErrors[id] = errorText(e));
    }
    if (mounted) setState(() => _busyIds.remove(id));
  }

  Widget _stationDropdown(String value, ValueChanged<String> onChanged) => DropdownButtonFormField<String>(
        initialValue: value,
        isExpanded: true,
        decoration: const InputDecoration(labelText: 'Kitchen station'),
        items: [for (final s in _stationOptions) DropdownMenuItem(value: s.$1, child: Text(s.$2))],
        onChanged: (v) => onChanged(v ?? value),
      );

  Future<void> _addCategory() async {
    final name = TextEditingController();
    var station = 'espresso_bar';
    final ok = await showViolaForm(
      context,
      title: 'Add category',
      subtitle: 'Categories group items on the till.',
      confirmLabel: 'Save category',
      builder: (_, __, submit) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: name,
            autofocus: true,
            onSubmitted: (_) => submit(),
            decoration: const InputDecoration(labelText: 'Category name'),
          ),
          const SizedBox(height: ViolaSpace.s12),
          _stationDropdown(station, (v) => station = v),
        ],
      ),
      onSubmit: () async {
        if (name.text.trim().isEmpty) return 'Enter the category name.';
        final next = _categories.fold<int>(0, (m, c) => toInt(c['sort_order']) > m ? toInt(c['sort_order']) : m) + 1;
        await widget.state.api.post('/api/menu/categories', {
          'name': name.text.trim(),
          'sort_order': next,
          'kitchen_station': station,
        });
        return null;
      },
    );
    if (!ok || !mounted) return;
    setState(() => _notice = 'Category added.');
    _load(silent: true);
  }

  Future<void> _addItem() async {
    if (_categories.isEmpty) {
      await showViolaForm(
        context,
        title: 'Add a category first',
        builder: (_, __, ___) => Text(
          'Every item belongs to a category. Add a category such as Coffee or Bakery, then add the item.',
          style: ViolaType.body14,
        ),
      );
      return;
    }
    var catId = toInt(_categories.first['id']);
    var station = _categories.first['kitchen_station']?.toString() ?? 'espresso_bar';
    if (!_stationOptions.any((s) => s.$1 == station)) station = 'espresso_bar';
    final sku = TextEditingController();
    final name = TextEditingController();
    final price = TextEditingController();
    final desc = TextEditingController();
    var combo = false;
    final variants = <({TextEditingController name, TextEditingController delta})>[];
    var defaultVariant = 0;

    final ok = await showViolaForm(
      context,
      title: 'Add item',
      subtitle: 'Prices and availability update the till immediately.',
      confirmLabel: 'Save item',
      fullScreenOnPhone: true,
      maxWidth: 560,
      builder: (ctx, refresh, submit) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          DropdownButtonFormField<int>(
            initialValue: catId,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'Category'),
            items: [for (final c in _categories) DropdownMenuItem(value: toInt(c['id']), child: Text(c['name'].toString()))],
            onChanged: (v) => catId = v ?? catId,
          ),
          const SizedBox(height: ViolaSpace.s12),
          TextField(controller: name, decoration: const InputDecoration(labelText: 'Item name')),
          const SizedBox(height: ViolaSpace.s12),
          TextField(
            controller: sku,
            textCapitalization: TextCapitalization.characters,
            decoration: const InputDecoration(labelText: 'Short code (SKU)', hintText: 'COF-ESP'),
          ),
          const SizedBox(height: ViolaSpace.s12),
          TextField(
            controller: price,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(labelText: 'Price (PKR)'),
          ),
          const SizedBox(height: ViolaSpace.s12),
          _stationDropdown(station, (v) => station = v),
          const SizedBox(height: ViolaSpace.s12),
          TextField(controller: desc, decoration: const InputDecoration(labelText: 'Description (optional)')),
          const SizedBox(height: ViolaSpace.s8),
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            title: const Text('This item is a combo', style: ViolaType.body14),
            value: combo,
            onChanged: (v) {
              combo = v == true;
              refresh();
            },
          ),
          const Divider(),
          const SizedBox(height: ViolaSpace.s8),
          const Text('Sizes and options', style: ViolaType.body14Semi),
          Text(
            'Optional. The price above is the base price; each option adds its own extra amount.',
            style: ViolaType.caption12,
          ),
          const SizedBox(height: ViolaSpace.s8),
          for (var i = 0; i < variants.length; i++)
            Padding(
              padding: const EdgeInsets.only(bottom: ViolaSpace.s8),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    flex: 3,
                    child: TextField(controller: variants[i].name, decoration: const InputDecoration(labelText: 'Option name')),
                  ),
                  const SizedBox(width: ViolaSpace.s8),
                  Expanded(
                    flex: 2,
                    child: TextField(
                      controller: variants[i].delta,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      decoration: const InputDecoration(labelText: 'Extra PKR'),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Remove option ${i + 1}',
                    onPressed: () {
                      variants.removeAt(i);
                      if (defaultVariant >= variants.length) defaultVariant = 0;
                      refresh();
                    },
                    icon: const Icon(Icons.delete_outline),
                  ),
                ],
              ),
            ),
          if (variants.length > 1)
            DropdownButtonFormField<int>(
              key: ValueKey('default-${variants.length}'),
              initialValue: defaultVariant,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Preselected option'),
              items: [
                for (var i = 0; i < variants.length; i++)
                  DropdownMenuItem(
                    value: i,
                    child: Text(variants[i].name.text.trim().isEmpty ? 'Option ${i + 1}' : variants[i].name.text.trim()),
                  ),
              ],
              onChanged: (v) => defaultVariant = v ?? 0,
            ),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: () {
                variants.add((name: TextEditingController(), delta: TextEditingController(text: '0')));
                refresh();
              },
              icon: const Icon(Icons.add_outlined, size: 20),
              label: const Text('Add size or option'),
            ),
          ),
        ],
      ),
      onSubmit: () async {
        if (name.text.trim().isEmpty) return 'Enter the item name.';
        if (sku.text.trim().isEmpty) return 'Enter a short code (SKU) for this item.';
        final base = _paisaFrom(price.text);
        if (base == null || base <= 0) return 'Enter a price in PKR, for example 450 or 450.50.';
        final vs = <Map<String, dynamic>>[];
        final seen = <String>{};
        for (var i = 0; i < variants.length; i++) {
          final vn = variants[i].name.text.trim();
          if (vn.isEmpty) return 'Give every size or option a name, or remove it.';
          if (!seen.add(vn.toLowerCase())) return 'Two options are named "$vn". Names must be different.';
          final delta = variants[i].delta.text.trim().isEmpty ? 0 : _paisaFrom(variants[i].delta.text);
          if (delta == null) return 'Check the extra amount for "$vn".';
          vs.add({'name': vn, 'price_delta_paisa': delta, 'is_default': i == defaultVariant});
        }
        await widget.state.api.post('/api/menu/items', {
          'category_id': catId,
          'sku': sku.text.trim(),
          'name': name.text.trim(),
          'description': desc.text.trim(),
          'base_price_paisa': base,
          'kitchen_station': station,
          'is_combo': combo,
          'variants': vs,
        });
        return null;
      },
    );
    if (!ok || !mounted) return;
    setState(() => _notice = '${name.text.trim()} added to the menu. It is on the till now.');
    _load(silent: true);
  }

  Future<void> _editItem(Map<String, dynamic> item) async {
    final name = TextEditingController(text: item['name']?.toString() ?? '');
    final desc = TextEditingController(text: item['description']?.toString() ?? '');
    final price = TextEditingController(text: _priceField(item['base_price_paisa']));
    var station = item['kitchen_station']?.toString() ?? 'espresso_bar';
    final stationChoices = [..._stationOptions];
    if (!stationChoices.any((s) => s.$1 == station)) stationChoices.add((station, prettyCode(station)));
    var soldOut = item['is_sold_out'] == true;
    var active = item['is_active'] != false;
    final variants = (item['variants'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();
    final mods = (item['modifiers'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();

    final ok = await showViolaForm(
      context,
      title: 'Edit ${item['name']}',
      subtitle: '${_categoryName(item['category_id'])}, code ${item['sku']}',
      confirmLabel: 'Save changes',
      fullScreenOnPhone: true,
      maxWidth: 560,
      builder: (ctx, refresh, submit) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(controller: name, decoration: const InputDecoration(labelText: 'Item name')),
          const SizedBox(height: ViolaSpace.s12),
          TextField(
            controller: price,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(labelText: 'Price (PKR)'),
          ),
          const SizedBox(height: ViolaSpace.s12),
          DropdownButtonFormField<String>(
            initialValue: station,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'Kitchen station'),
            items: [for (final s in stationChoices) DropdownMenuItem(value: s.$1, child: Text(s.$2))],
            onChanged: (v) => station = v ?? station,
          ),
          const SizedBox(height: ViolaSpace.s12),
          TextField(controller: desc, decoration: const InputDecoration(labelText: 'Description')),
          const SizedBox(height: ViolaSpace.s8),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Sold out', style: ViolaType.body14Semi),
            subtitle: const Text('Staff cannot add it to an order while it is sold out.', style: ViolaType.caption12),
            value: soldOut,
            onChanged: (v) {
              soldOut = v;
              refresh();
            },
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Shown on the till', style: ViolaType.body14Semi),
            subtitle: const Text('Turn off to hide the item without deleting it.', style: ViolaType.caption12),
            value: active,
            onChanged: (v) {
              active = v;
              refresh();
            },
          ),
          if (variants.isNotEmpty) ...[
            const Divider(),
            const SizedBox(height: ViolaSpace.s8),
            const Text('Sizes and options', style: ViolaType.body14Semi),
            for (final v in variants)
              Padding(
                padding: const EdgeInsets.only(top: ViolaSpace.s4),
                child: Text(
                  '${v['name']}${toInt(v['price_delta_paisa']) == 0 ? '' : ', ${toInt(v['price_delta_paisa']) > 0 ? '+' : ''}${formatPkr(v['price_delta_paisa'])}'}'
                  '${v['is_default'] == true ? ' (preselected)' : ''}',
                  style: ViolaType.body14,
                ),
              ),
          ],
          if (mods.isNotEmpty) ...[
            const SizedBox(height: ViolaSpace.s12),
            const Text('Extras offered', style: ViolaType.body14Semi),
            const SizedBox(height: ViolaSpace.s4),
            Text(mods.map((m) => m['name'].toString()).join(', '), style: ViolaType.body14),
          ],
        ],
      ),
      onSubmit: () async {
        if (name.text.trim().isEmpty) return 'Enter the item name.';
        final base = _paisaFrom(price.text);
        if (base == null || base <= 0) return 'Enter a price in PKR, for example 450 or 450.50.';
        await widget.state.api.put('/api/menu/items/${item['id']}', {
          'name': name.text.trim(),
          'description': desc.text.trim(),
          'base_price_paisa': base,
          'kitchen_station': station,
          'is_sold_out': soldOut,
          'is_active': active,
        });
        return null;
      },
    );
    if (!ok || !mounted) return;
    setState(() => _notice = '${name.text.trim()} saved. The till shows the new details immediately.');
    _load(silent: true);
  }

  Future<void> _addPromotion() async {
    final code = TextEditingController();
    final name = TextEditingController();
    final value = TextEditingController();
    final min = TextEditingController();
    var type = 'percent';
    final ok = await showViolaForm(
      context,
      title: 'Add promotion',
      subtitle: 'Staff type the code at the till to apply the discount.',
      confirmLabel: 'Save promotion',
      builder: (_, refresh, submit) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: code,
            textCapitalization: TextCapitalization.characters,
            decoration: const InputDecoration(labelText: 'Code', hintText: 'WELCOME10'),
          ),
          const SizedBox(height: ViolaSpace.s12),
          TextField(controller: name, decoration: const InputDecoration(labelText: 'Name')),
          const SizedBox(height: ViolaSpace.s12),
          DropdownButtonFormField<String>(
            initialValue: type,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'Discount type'),
            items: const [
              DropdownMenuItem(value: 'percent', child: Text('Percent off the order')),
              DropdownMenuItem(value: 'fixed_paisa', child: Text('Fixed amount off')),
            ],
            onChanged: (v) {
              type = v ?? type;
              refresh();
            },
          ),
          const SizedBox(height: ViolaSpace.s12),
          TextField(
            controller: value,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: InputDecoration(labelText: type == 'percent' ? 'Percent off (for example 10)' : 'Amount off (PKR)'),
          ),
          const SizedBox(height: ViolaSpace.s12),
          TextField(
            controller: min,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            onSubmitted: (_) => submit(),
            decoration: const InputDecoration(labelText: 'Minimum order (PKR, optional)'),
          ),
        ],
      ),
      onSubmit: () async {
        if (code.text.trim().isEmpty) return 'Enter the promotion code.';
        if (name.text.trim().isEmpty) return 'Enter a name for the promotion.';
        int? amount;
        if (type == 'percent') {
          final pct = double.tryParse(value.text.trim());
          if (pct == null || pct <= 0 || pct > 100) return 'Enter a percent between 1 and 100.';
          amount = (pct * 100).round(); // stored as basis points
        } else {
          amount = _paisaFrom(value.text);
          if (amount == null || amount <= 0) return 'Enter the amount off in PKR.';
        }
        final minPaisa = min.text.trim().isEmpty ? 0 : _paisaFrom(min.text);
        if (minPaisa == null) return 'Check the minimum order amount.';
        await widget.state.api.post('/api/menu/promotions', {
          'code': code.text.trim(),
          'name': name.text.trim(),
          'discount_type': type,
          'discount_value': amount,
          'min_order_paisa': minPaisa,
        });
        return null;
      },
    );
    if (!ok || !mounted) return;
    setState(() => _notice = 'Promotion ${code.text.trim().toUpperCase()} added.');
    _load(silent: true);
  }

  // ------------------------------------------------------------------ build

  List<Map<String, dynamic>> get _combos => _items.where((i) => i['is_combo'] == true).toList();

  List<Map<String, dynamic>> _filtered(List<Map<String, dynamic>> source) {
    final q = _search.text.trim().toLowerCase();
    return source.where((i) {
      if (_categoryFilter != 'all' && toInt(i['category_id']).toString() != _categoryFilter) return false;
      final hidden = i['is_active'] == false;
      final sold = i['is_sold_out'] == true;
      switch (_statusFilter) {
        case 'available':
          if (hidden || sold) return false;
        case 'sold_out':
          if (!sold) return false;
        case 'hidden':
          if (!hidden) return false;
      }
      if (q.isEmpty) return true;
      return i['name'].toString().toLowerCase().contains(q) || i['sku'].toString().toLowerCase().contains(q);
    }).toList();
  }

  @override
  Widget build(BuildContext context) {
    final gutter = pageGutter(context);
    final phone = isPhoneWidth(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(gutter, gutter, gutter, phone ? ViolaSpace.s8 : gutter),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          PageHeader(
            title: 'Menu & prices',
            subtitle: 'Prices and availability update the till immediately.',
            actions: [
              if (_canManage && !_loading && _loadError == null)
                OutlinedButton.icon(
                  onPressed: _addCategory,
                  icon: const Icon(Icons.create_new_folder_outlined, size: 20),
                  label: const Text('Add category'),
                ),
            ],
            primaryAction: _canManage
                ? ElevatedButton.icon(
                    onPressed: _loading || _loadError != null ? null : _addItem,
                    icon: const Icon(Icons.add_outlined, size: 20),
                    label: const Text('Add item'),
                  )
                : null,
          ),
          const SizedBox(height: ViolaSpace.s16),
          if (_loading)
            const Expanded(child: Center(child: CircularProgressIndicator()))
          else if (_loadError != null)
            Expanded(child: ErrorRetryPanel(message: _loadError!, onRetry: _load))
          else ...[
            Align(
              alignment: Alignment.centerLeft,
              child: ViolaSectionSelector<String>(
                label: 'Show',
                dropdownOnPhone: true,
                value: _section,
                options: [
                  SectionOption('items', 'Items', count: _items.length),
                  SectionOption('combos', 'Combos', count: _combos.length),
                  SectionOption('extras', 'Extras', count: _modifiers.length),
                  SectionOption('promos', 'Promotions', count: _promotions.length),
                ],
                onChanged: (v) => setState(() => _section = v),
              ),
            ),
            if (_notice != null) ...[
              const SizedBox(height: ViolaSpace.s12),
              _noticeBar(_notice!),
            ],
            const SizedBox(height: ViolaSpace.s16),
            Expanded(
              child: switch (_section) {
                'extras' => _extrasView(),
                'promos' => _promosView(),
                'combos' => _itemsView(combos: true),
                _ => _itemsView(combos: false),
              },
            ),
          ],
        ],
      ),
    );
  }

  Widget _noticeBar(String text) => Container(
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
              onPressed: () => setState(() => _notice = null),
              icon: const Icon(Icons.close_outlined, size: 18),
            ),
          ],
        ),
      );

  Widget _itemsView({required bool combos}) {
    final source = combos ? _combos : _items;
    final shown = _filtered(source);
    final phone = isPhoneWidth(context);

    final searchField = TextField(
      controller: _search,
      onChanged: (_) => setState(() {}),
      decoration: InputDecoration(
        labelText: 'Search by name or code',
        prefixIcon: const Icon(Icons.search_outlined),
        suffixIcon: _search.text.isEmpty
            ? null
            : IconButton(
                tooltip: 'Clear search',
                onPressed: () => setState(_search.clear),
                icon: const Icon(Icons.close_outlined),
              ),
      ),
    );
    final categoryField = DropdownButtonFormField<String>(
      key: ValueKey('cat-$_categoryFilter'),
      initialValue: _categoryFilter,
      isExpanded: true,
      decoration: const InputDecoration(labelText: 'Category'),
      items: [
        const DropdownMenuItem(value: 'all', child: Text('All categories')),
        for (final c in _categories) DropdownMenuItem(value: toInt(c['id']).toString(), child: Text(c['name'].toString())),
      ],
      onChanged: (v) => setState(() => _categoryFilter = v ?? 'all'),
    );
    final statusField = DropdownButtonFormField<String>(
      key: ValueKey('status-$_statusFilter'),
      initialValue: _statusFilter,
      isExpanded: true,
      decoration: const InputDecoration(labelText: 'Status'),
      items: [for (final s in _statusOptions) DropdownMenuItem(value: s.$1, child: Text(s.$2))],
      onChanged: (v) => setState(() => _statusFilter = v ?? 'all'),
    );

    final toolbar = phone
        ? Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              searchField,
              const SizedBox(height: ViolaSpace.s12),
              Row(
                children: [
                  Expanded(child: categoryField),
                  const SizedBox(width: ViolaSpace.s8),
                  Expanded(child: statusField),
                ],
              ),
            ],
          )
        : Row(
            children: [
              Expanded(flex: 3, child: searchField),
              const SizedBox(width: ViolaSpace.s12),
              Expanded(flex: 2, child: categoryField),
              const SizedBox(width: ViolaSpace.s12),
              Expanded(flex: 2, child: statusField),
            ],
          );

    Widget list;
    if (source.isEmpty) {
      list = EmptyStatePanel(
        icon: combos ? Icons.lunch_dining_outlined : Icons.restaurant_menu_outlined,
        title: combos ? 'No combos yet' : 'No menu items yet',
        message: combos
            ? 'Add an item and tick "This item is a combo" to list it here.'
            : 'Add your first item to start selling from the till.',
        actionLabel: _canManage ? 'Add item' : null,
        onAction: _canManage ? _addItem : null,
      );
    } else if (shown.isEmpty) {
      list = EmptyStatePanel(
        icon: Icons.search_off_outlined,
        title: 'Nothing matches',
        message: 'No ${combos ? 'combo' : 'item'} fits the search and filters you chose.',
        actionLabel: 'Clear filters',
        onAction: () => setState(() {
          _search.clear();
          _categoryFilter = 'all';
          _statusFilter = 'all';
        }),
      );
    } else if (phone) {
      list = ListView.separated(
        itemCount: shown.length,
        separatorBuilder: (_, __) => const SizedBox(height: ViolaSpace.s8),
        itemBuilder: (_, i) => _phoneRow(shown[i]),
      );
    } else {
      list = Container(
        decoration: BoxDecoration(
          color: ViolaColors.surface,
          borderRadius: BorderRadius.circular(ViolaRadius.md),
          border: Border.all(color: ViolaColors.border),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          children: [
            const ViolaTableHeader(
              children: [
                Expanded(flex: 5, child: Text('Item', style: ViolaType.caption12Semi)),
                Expanded(flex: 2, child: Text('Station', style: ViolaType.caption12Semi)),
                Expanded(flex: 2, child: Text('Price', textAlign: TextAlign.right, style: ViolaType.caption12Semi)),
                SizedBox(width: 24),
                SizedBox(width: 200, child: Text('Availability', style: ViolaType.caption12Semi)),
                SizedBox(width: 48),
              ],
            ),
            Expanded(
              child: ListView.builder(
                itemCount: shown.length,
                itemBuilder: (_, i) => _deskRow(shown[i]),
              ),
            ),
          ],
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        toolbar,
        const SizedBox(height: ViolaSpace.s12),
        Expanded(child: list),
      ],
    );
  }

  Widget _availability(Map<String, dynamic> it) {
    final id = toInt(it['id']);
    final soldOut = it['is_sold_out'] == true;
    final hidden = it['is_active'] == false;
    final busy = _busyIds.contains(id);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (hidden)
          const StatusPill(
            label: 'Hidden',
            fg: ViolaColors.muted,
            bg: ViolaColors.surfaceSubtle,
            borderColor: ViolaColors.borderStrong,
          )
        else
          StatusPill.fromStatus(soldOut ? 'sold_out' : 'available'),
        if (_canToggle && !hidden)
          busy
              ? const SizedBox(
                  width: 48,
                  height: 48,
                  child: Center(child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))),
                )
              : Semantics(
                  label: '${it['name']} available',
                  child: Switch(
                    value: !soldOut,
                    onChanged: (available) => _toggleSoldOut(it, !available),
                  ),
                ),
      ],
    );
  }

  Widget _rowError(Map<String, dynamic> it) {
    final err = _rowErrors[toInt(it['id'])];
    if (err == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: ViolaSpace.s4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.error_outline, size: 16, color: ViolaColors.danger),
          const SizedBox(width: ViolaSpace.s4),
          Expanded(child: Text(err, style: ViolaType.caption12Semi.copyWith(color: ViolaColors.danger))),
        ],
      ),
    );
  }

  String _priceLabel(Map<String, dynamic> it) {
    final base = formatPkr(it['base_price_paisa']);
    final n = (it['variants'] as List<dynamic>? ?? []).length;
    return n > 1 ? 'From $base' : base;
  }

  Widget _deskRow(Map<String, dynamic> it) {
    final hidden = it['is_active'] == false;
    return InkWell(
      onTap: _canManage ? () => _editItem(it) : null,
      focusColor: ViolaColors.primaryTint,
      hoverColor: ViolaColors.surfaceSubtle,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: ViolaSpace.s16, vertical: ViolaSpace.s8),
        decoration: const BoxDecoration(border: Border(bottom: BorderSide(color: ViolaColors.border))),
        constraints: const BoxConstraints(minHeight: 64),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  flex: 5,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        it['name'].toString(),
                        style: ViolaType.body14Bold.copyWith(color: hidden ? ViolaColors.muted : ViolaColors.ink),
                      ),
                      Text('${_categoryName(it['category_id'])}, ${it['sku']}', style: ViolaType.caption12),
                    ],
                  ),
                ),
                Expanded(flex: 2, child: Text(_stationName(it['kitchen_station']), style: ViolaType.body14)),
                Expanded(
                  flex: 2,
                  child: Text(_priceLabel(it), textAlign: TextAlign.right, style: ViolaType.amount14()),
                ),
                const SizedBox(width: ViolaSpace.s24),
                SizedBox(width: 200, child: Align(alignment: Alignment.centerLeft, child: _availability(it))),
                SizedBox(
                  width: 48,
                  child: _canManage
                      ? IconButton(
                          tooltip: 'Edit ${it['name']}',
                          onPressed: () => _editItem(it),
                          icon: const Icon(Icons.edit_outlined),
                        )
                      : null,
                ),
              ],
            ),
            _rowError(it),
          ],
        ),
      ),
    );
  }

  Widget _phoneRow(Map<String, dynamic> it) {
    final hidden = it['is_active'] == false;
    return Material(
      color: ViolaColors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(ViolaRadius.md),
        side: const BorderSide(color: ViolaColors.border),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(ViolaRadius.md),
        onTap: _canManage ? () => _editItem(it) : null,
        child: Padding(
          padding: const EdgeInsets.all(ViolaSpace.s12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Text(
                      it['name'].toString(),
                      style: ViolaType.body16Semi.copyWith(color: hidden ? ViolaColors.muted : ViolaColors.ink),
                    ),
                  ),
                  const SizedBox(width: ViolaSpace.s8),
                  Text(_priceLabel(it), style: ViolaType.amount16()),
                ],
              ),
              Text(
                '${_categoryName(it['category_id'])}, ${_stationName(it['kitchen_station'])}',
                style: ViolaType.caption12,
              ),
              const SizedBox(height: ViolaSpace.s8),
              Row(
                children: [
                  Expanded(child: Align(alignment: Alignment.centerLeft, child: _availability(it))),
                  if (_canManage) const Icon(Icons.chevron_right_outlined, color: ViolaColors.subtle),
                ],
              ),
              _rowError(it),
            ],
          ),
        ),
      ),
    );
  }

  Widget _extrasView() {
    if (_modifiers.isEmpty) {
      return const EmptyStatePanel(
        icon: Icons.tune_outlined,
        title: 'No extras set up',
        message: 'Extras such as oat milk or an extra shot appear here once they are added to the menu.',
      );
    }
    final groups = <String, List<Map<String, dynamic>>>{};
    for (final m in _modifiers) {
      groups.putIfAbsent(m['group_name']?.toString() ?? 'Extras', () => []).add(m);
    }
    return ListView(
      children: [
        Text(
          'Extras are shown for reference. Each extra is offered on the items it is linked to.',
          style: ViolaType.body14.copyWith(color: ViolaColors.muted),
        ),
        const SizedBox(height: ViolaSpace.s12),
        for (final g in groups.entries) ...[
          ViolaPanel(
            title: g.key,
            child: Column(
              children: [
                for (var i = 0; i < g.value.length; i++)
                  Container(
                    padding: const EdgeInsets.symmetric(vertical: ViolaSpace.s8),
                    decoration: BoxDecoration(
                      border: i == 0 ? null : const Border(top: BorderSide(color: ViolaColors.border)),
                    ),
                    child: Row(
                      children: [
                        Expanded(child: Text(g.value[i]['name'].toString(), style: ViolaType.body14Semi)),
                        Text(
                          toInt(g.value[i]['price_paisa']) == 0 ? 'Free' : '+ ${formatPkr(g.value[i]['price_paisa'])}',
                          style: ViolaType.amount14(bold: false),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: ViolaSpace.s12),
        ],
      ],
    );
  }

  String _discountLabel(Map<String, dynamic> p) {
    final v = toInt(p['discount_value']);
    if (p['discount_type'] == 'percent') {
      final pct = v / 100;
      return '${pct == pct.roundToDouble() ? pct.round() : pct.toStringAsFixed(1)}% off';
    }
    return '${formatPkr(v)} off';
  }

  Widget _promosView() {
    final header = _canManage
        ? Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              onPressed: _addPromotion,
              icon: const Icon(Icons.add_outlined, size: 20),
              label: const Text('Add promotion'),
            ),
          )
        : null;
    if (_promotions.isEmpty) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (header != null) ...[header, const SizedBox(height: ViolaSpace.s16)],
          const Expanded(
            child: EmptyStatePanel(
              icon: Icons.sell_outlined,
              title: 'No promotions',
              message: 'Add a promotion code that staff can apply at the till.',
            ),
          ),
        ],
      );
    }
    return ListView(
      children: [
        if (header != null) ...[header, const SizedBox(height: ViolaSpace.s12)],
        for (final p in _promotions)
          Padding(
            padding: const EdgeInsets.only(bottom: ViolaSpace.s8),
            child: Container(
              padding: const EdgeInsets.all(ViolaSpace.s16),
              decoration: BoxDecoration(
                color: ViolaColors.surface,
                borderRadius: BorderRadius.circular(ViolaRadius.md),
                border: Border.all(color: ViolaColors.border),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(p['code'].toString(), style: ViolaType.body16Bold),
                        Text(p['name'].toString(), style: ViolaType.body14),
                        if (toInt(p['min_order_paisa']) > 0)
                          Text('Minimum order ${formatPkr(p['min_order_paisa'])}', style: ViolaType.caption12),
                      ],
                    ),
                  ),
                  const SizedBox(width: ViolaSpace.s8),
                  Text(_discountLabel(p), style: ViolaType.body16Bold.copyWith(color: ViolaColors.primary)),
                ],
              ),
            ),
          ),
      ],
    );
  }
}
