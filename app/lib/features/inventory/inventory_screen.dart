import 'dart:async';
import 'dart:convert';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:viola_shared/viola_shared.dart';
import '../../core/format/labels.dart';
import '../../core/state/app_state.dart';
import '../../core/theme/viola_theme.dart';
import '../../core/widgets/common_widgets.dart';
import '../tables/screen_controls.dart' show showViolaForm, errorText;
import 'section_layout.dart';

/// Screen id used by deep links (`state.openScreen('stock', ...)`).
const String kStockScreenId = 'stock';

class InventoryScreen extends StatefulWidget {
  final ViolaAppState state;
  const InventoryScreen({super.key, required this.state});

  @override
  State<InventoryScreen> createState() => _InventoryScreenState();
}

/// Movement groups shown as their own sections.
const Map<String, List<String>> _movementGroups = {
  'purchases': ['purchase_receipt', 'purchase_return'],
  'adjustments': ['adjustment', 'department_issue', 'transfer_in', 'transfer_out', 'refund_restock'],
  'waste': ['waste', 'refund_waste'],
  'counts': ['stock_count'],
};

const Map<String, String> _movementLabels = {
  'sale_deduction': 'Used in a sale',
  'purchase_receipt': 'Purchase received',
  'purchase_return': 'Returned to supplier',
  'refund_restock': 'Restocked after refund',
  'refund_waste': 'Wasted after refund',
  'transfer_in': 'Transfer in',
  'transfer_out': 'Transfer out',
  'department_issue': 'Issued to department',
  'stock_count': 'Stock count correction',
  'adjustment': 'Adjustment',
  'waste': 'Waste',
  'opening': 'Opening stock',
};

String _movementLabel(dynamic code) => _movementLabels[code?.toString() ?? ''] ?? prettyCode(code);

/// `7892.000` -> `7892`, `1.500` -> `1.5`.
String _trimNum(double v) {
  var s = v.toStringAsFixed(3);
  if (s.contains('.')) {
    s = s.replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '');
  }
  return s;
}

String _signedQty(double v) => v > 0 ? '+${_trimNum(v)}' : _trimNum(v);

enum _StockLevel { ok, low, out }

_StockLevel _levelOf(Map<String, dynamic> s) {
  final qty = toDouble(s['total_quantity_base']);
  final reorder = toDouble(s['reorder_level_base']);
  if (qty <= 0) return _StockLevel.out;
  if (qty <= reorder) return _StockLevel.low;
  return _StockLevel.ok;
}

Widget _levelPill(_StockLevel l) {
  switch (l) {
    case _StockLevel.out:
      return const StatusPill(
        label: 'Out of stock',
        fg: ViolaColors.danger,
        bg: ViolaColors.dangerBg,
        borderColor: ViolaColors.dangerBorder,
      );
    case _StockLevel.low:
      return const StatusPill(
        label: 'Low stock',
        fg: ViolaColors.warning,
        bg: ViolaColors.warningBg,
        borderColor: ViolaColors.warningBorder,
      );
    case _StockLevel.ok:
      return const StatusPill(
        label: 'OK',
        fg: ViolaColors.ink,
        bg: ViolaColors.surfaceSubtle,
        borderColor: ViolaColors.border,
      );
  }
}

const _sectionIds = ['ingredients', 'activity', 'purchases', 'adjustments', 'waste', 'counts', 'recipes', 'import'];

class _InventoryScreenState extends State<InventoryScreen> {
  Map<String, dynamic>? _overview;
  List<Map<String, dynamic>> _movements = [];
  List<Map<String, dynamic>> _recipes = [];
  List<Map<String, dynamic>> _locations = [];
  bool _loading = true;
  bool _refreshing = false;
  bool _reloadQueued = false;
  bool _importing = false;
  String? _loadError;
  DateTime? _updatedAt;

  String _section = 'ingredients';
  String _filter = 'all'; // all | low
  final TextEditingController _searchCtrl = TextEditingController();
  int? _highlightId;
  int? _pendingOpenIngredient;

  int _lastTick = 0;
  int _lastNavId = -1;
  bool _wasActive = true;
  Timer? _tickDebounce;

  // Bulk Excel recipe import (3-step wizard)
  String? _recipeFileB64;
  String? _recipeFileName;
  Map<String, dynamic>? _recipePreview;

  bool get _canAdjust => widget.state.hasPerm(Permissions.inventoryAdjust);
  bool get _canManageRecipes => widget.state.hasPerm(Permissions.recipeManage);
  bool get _hasData => _overview != null;

  @override
  void initState() {
    super.initState();
    _lastTick = widget.state.realtimeTick;
    widget.state.addListener(_onStateChanged);
    widget.state.navRequest.addListener(_onNavRequest);
    final pending = widget.state.navRequest.value;
    if (pending != null && (pending.screen == kStockScreenId || pending.screen == 'inventory')) {
      _lastNavId = pending.id;
      _applyNav(pending, inInit: true);
    }
    _load();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // When the shell brings this screen back to the front, refresh quietly.
    final active = TickerMode.valuesOf(context).enabled;
    if (active && !_wasActive && _hasData) _load(silent: true);
    _wasActive = active;
  }

  @override
  void dispose() {
    _tickDebounce?.cancel();
    widget.state.removeListener(_onStateChanged);
    widget.state.navRequest.removeListener(_onNavRequest);
    _searchCtrl.dispose();
    super.dispose();
  }

  void _onStateChanged() {
    final tick = widget.state.realtimeTick;
    if (tick == _lastTick) return;
    _lastTick = tick;
    _tickDebounce?.cancel();
    _tickDebounce = Timer(const Duration(milliseconds: 800), () {
      if (mounted) _load(silent: true);
    });
  }

  void _onNavRequest() {
    final req = widget.state.navRequest.value;
    if (req == null || (req.screen != kStockScreenId && req.screen != 'inventory') || req.id == _lastNavId) return;
    _lastNavId = req.id;
    _applyNav(req);
  }

  void _applyNav(NavRequest req, {bool inInit = false}) {
    void apply() {
      final args = req.args;
      final filter = args['filter']?.toString();
      final ingId = args['ingredient_id'] == null ? null : toInt(args['ingredient_id']);
      final sec = req.section;
      if (sec != null && _sectionIds.contains(sec)) {
        _section = sec;
      } else if (filter != null || ingId != null) {
        _section = 'ingredients';
      }
      if (filter == 'low') _filter = 'low';
      if (filter == 'all') _filter = 'all';
      if (ingId != null) {
        _highlightId = ingId;
        _pendingOpenIngredient = ingId;
      }
    }

    if (inInit) {
      apply();
    } else {
      setState(apply);
      if (_pendingOpenIngredient != null && _hasData) _openPendingIngredient();
    }
  }

  void _openPendingIngredient() {
    final id = _pendingOpenIngredient;
    if (id == null) return;
    _pendingOpenIngredient = null;
    final found = _summary.where((s) => toInt(s['ingredient_id']) == id).toList();
    if (found.isEmpty) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _showIngredientDetail(found.first);
    });
  }

  List<Map<String, dynamic>> get _summary =>
      (_overview?['summary_by_ingredient'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();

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
      final results = await Future.wait([
        api.get('/api/inventory/overview'),
        api.get('/api/stock-movements'),
        api.get('/api/recipes'),
        api.get('/api/storage-locations'),
      ]);
      _overview = results[0];
      _movements = (results[1]['movements'] as List? ?? []).cast<Map<String, dynamic>>();
      _recipes = (results[2]['recipes'] as List? ?? []).cast<Map<String, dynamic>>();
      _locations = (results[3]['storage_locations'] as List? ?? []).cast<Map<String, dynamic>>();
      _updatedAt = DateTime.now();
      _loadError = null;
    } catch (e) {
      if (!_hasData) {
        _loadError = e.toString();
      } else if (!silent && mounted) {
        showToast(context, 'Could not refresh stock. Showing the last loaded numbers. $e', isError: true);
      }
    } finally {
      if (mounted) {
        setState(() {
          _loading = false;
          _refreshing = false;
        });
        if (_hasData) _openPendingIngredient();
        if (_reloadQueued) {
          _reloadQueued = false;
          _load(silent: true);
        }
      }
    }
  }

  Future<void> _ingredientForm([Map<String, dynamic>? existing]) async {
    final editing = existing != null;
    final skuCtrl = TextEditingController(text: existing?['sku']?.toString() ?? '');
    final nameCtrl = TextEditingController(text: existing?['name']?.toString() ?? '');
    String unit = existing?['display_unit']?.toString() ?? 'g';
    if (!['g', 'kg', 'mL', 'L', 'pcs'].contains(unit)) unit = 'g';
    final reorderRaw = existing == null
        ? 0.0
        : UnitConverter.convert(
            toDouble(existing['reorder_level_base']),
            existing['base_unit']?.toString() ?? unit,
            unit,
          );
    final reorderCtrl = TextEditingController(text: existing == null ? '500' : _trimNum(reorderRaw));
    final existingCostPkr = existing == null
        ? ''
        : (() {
            final basePaisa = toDouble(existing['avg_cost_per_base_paisa']);
            if (basePaisa <= 0) return '';
            final factor = (unit == 'kg' || unit == 'L') ? 1000.0 : 1.0;
            final pkr = (basePaisa * factor) / 100.0;
            return pkr == pkr.roundToDouble() ? '${pkr.round()}' : pkr.toStringAsFixed(2);
          })();
    final costCtrl = TextEditingController(text: existingCostPkr);
    final ok = await showViolaForm(
      context,
      title: editing ? 'Edit ${existing['name']}' : 'Add ingredient',
      subtitle: 'Used for stock tracking, recipes, and Excel imports.',
      confirmLabel: editing ? 'Save changes' : 'Add ingredient',
      fullScreenOnPhone: true,
      builder: (ctx, refresh, submit) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: nameCtrl,
            autofocus: true,
            textInputAction: TextInputAction.next,
            decoration: const InputDecoration(labelText: 'Ingredient name'),
          ),
          const SizedBox(height: ViolaSpace.s12),
          TextField(
            controller: skuCtrl,
            textCapitalization: TextCapitalization.characters,
            textInputAction: TextInputAction.next,
            decoration: const InputDecoration(
              labelText: 'Short code (SKU)',
              hintText: 'ING-MILK',
              helperText: 'Matches SKU columns in Excel imports.',
            ),
          ),
          const SizedBox(height: ViolaSpace.s12),
          DropdownButtonFormField<String>(
            initialValue: unit,
            isExpanded: true,
            decoration: InputDecoration(
              labelText: 'Tracking unit',
              helperText: editing ? 'Unit cannot be changed after the ingredient is created.' : null,
            ),
            items: const [
              DropdownMenuItem(value: 'g', child: Text('Grams (g)')),
              DropdownMenuItem(value: 'kg', child: Text('Kilograms (kg)')),
              DropdownMenuItem(value: 'mL', child: Text('Milliliters (mL)')),
              DropdownMenuItem(value: 'L', child: Text('Liters (L)')),
              DropdownMenuItem(value: 'pcs', child: Text('Pieces (pcs)')),
            ],
            onChanged: editing
                ? null
                : (v) {
                    unit = v ?? 'g';
                    refresh();
                  },
          ),
          const SizedBox(height: ViolaSpace.s12),
          TextField(
            controller: reorderCtrl,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            textInputAction: TextInputAction.next,
            decoration: InputDecoration(labelText: 'Low-stock alert below ($unit)'),
          ),
          const SizedBox(height: ViolaSpace.s12),
          TextField(
            controller: costCtrl,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => submit(),
            decoration: InputDecoration(
              labelText: 'Average cost per $unit (PKR, optional)',
              prefixText: 'PKR ',
            ),
          ),
        ],
      ),
      onSubmit: () async {
        if (nameCtrl.text.trim().isEmpty) return 'Enter the ingredient name.';
        if (skuCtrl.text.trim().isEmpty) return 'Enter a short code (SKU) for this ingredient.';
        final reorder = reorderCtrl.text.trim().isEmpty ? 0.0 : double.tryParse(reorderCtrl.text.trim());
        if (reorder == null || reorder < 0) return 'Enter a valid reorder level.';
        final costPkr = costCtrl.text.trim().isEmpty ? 0.0 : double.tryParse(costCtrl.text.trim());
        if (costPkr == null || costPkr < 0) return 'Enter a valid average cost in PKR.';
        final factor = (unit == 'kg' || unit == 'L') ? 1000.0 : 1.0;
        final costPerBasePaisa = (costPkr * 100.0) / factor;
        final body = {
          'sku': skuCtrl.text.trim().toUpperCase(),
          'name': nameCtrl.text.trim(),
          'display_unit': unit,
          'reorder_level': reorder,
          'avg_cost_per_base_paisa': costPerBasePaisa,
        };
        if (editing) {
          await widget.state.api.put('/api/ingredients/${existing['ingredient_id']}', body);
        } else {
          await widget.state.api.post('/api/ingredients', body);
        }
        return null;
      },
    );
    skuCtrl.dispose();
    nameCtrl.dispose();
    reorderCtrl.dispose();
    costCtrl.dispose();
    if (ok && mounted) {
      showToast(context, editing ? 'Ingredient updated.' : 'Ingredient added.');
      _load(silent: true);
    }
  }

  Future<void> _deleteIngredient(Map<String, dynamic> s) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Delete ${s['name']}?'),
        content: const Text('Unused ingredients can be removed permanently.'),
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
      await widget.state.api.delete('/api/ingredients/${s['ingredient_id']}');
      if (mounted) showToast(context, '${s['name']} deleted.');
      _load(silent: true);
    } catch (e) {
      if (mounted) showToast(context, errorText(e), isError: true);
    }
  }

  Future<void> _transferStock() async {
    if (_summary.isEmpty || _locations.length < 2) {
      showToast(context, 'You need at least 1 ingredient and 2 storage locations to transfer stock.', isError: true);
      return;
    }
    var ingId = toInt(_summary.first['ingredient_id']);
    var fromId = toInt(_locations.first['id']);
    var toId = toInt(_locations[1]['id']);
    var unit = _summary.first['display_unit']?.toString() ?? 'g';
    final qtyCtrl = TextEditingController();
    final notesCtrl = TextEditingController();

    final ok = await showViolaForm(
      context,
      title: 'Transfer stock between locations',
      confirmLabel: 'Transfer stock',
      fullScreenOnPhone: true,
      builder: (ctx, refresh, submit) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          DropdownButtonFormField<int>(
            initialValue: ingId,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'Ingredient'),
            items: [
              for (final s in _summary)
                DropdownMenuItem(
                  value: toInt(s['ingredient_id']),
                  child: Text('${s['name']} (${s['friendly_quantity']})', overflow: TextOverflow.ellipsis),
                ),
            ],
            onChanged: (v) {
              if (v == null) return;
              final row = _summary.firstWhere((x) => toInt(x['ingredient_id']) == v);
              ingId = v;
              unit = row['display_unit']?.toString() ?? 'g';
              refresh();
            },
          ),
          const SizedBox(height: ViolaSpace.s12),
          DropdownButtonFormField<int>(
            initialValue: fromId,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'From location'),
            items: [for (final l in _locations) DropdownMenuItem(value: toInt(l['id']), child: Text(l['name'].toString()))],
            onChanged: (v) {
              fromId = v ?? fromId;
              refresh();
            },
          ),
          const SizedBox(height: ViolaSpace.s12),
          DropdownButtonFormField<int>(
            initialValue: toId,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'To location'),
            items: [for (final l in _locations) DropdownMenuItem(value: toInt(l['id']), child: Text(l['name'].toString()))],
            onChanged: (v) {
              toId = v ?? toId;
              refresh();
            },
          ),
          const SizedBox(height: ViolaSpace.s12),
          TextField(
            controller: qtyCtrl,
            autofocus: true,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            textInputAction: TextInputAction.next,
            decoration: InputDecoration(labelText: 'Quantity ($unit)'),
          ),
          const SizedBox(height: ViolaSpace.s12),
          TextField(
            controller: notesCtrl,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => submit(),
            decoration: const InputDecoration(labelText: 'Notes (optional)'),
          ),
        ],
      ),
      onSubmit: () async {
        if (fromId == toId) return 'Choose two different storage locations.';
        final q = double.tryParse(qtyCtrl.text.trim());
        if (q == null || q <= 0) return 'Enter a quantity greater than 0.';
        final fromLoc = _locations.firstWhere((l) => toInt(l['id']) == fromId);
        final toLoc = _locations.firstWhere((l) => toInt(l['id']) == toId);
        await widget.state.api.post('/api/inventory/transfer', {
          'from_branch_id': fromLoc['branch_id'],
          'from_location_id': fromId,
          'to_branch_id': toLoc['branch_id'],
          'to_location_id': toId,
          'ingredient_id': ingId,
          'quantity': q,
          'unit': unit,
          'notes': notesCtrl.text.trim(),
        });
        return null;
      },
    );
    qtyCtrl.dispose();
    notesCtrl.dispose();
    if (ok && mounted) {
      showToast(context, 'Stock transferred.');
      _load(silent: true);
    }
  }

  Future<void> _recipeForm([Map<String, dynamic>? existing]) async {
    if (_summary.isEmpty) {
      showToast(context, 'Add ingredients first before creating a recipe.', isError: true);
      return;
    }
    final menuRes = widget.state.cachedMenu ?? await widget.state.api.get('/api/menu');
    final menuItems = (menuRes['items'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();
    if (menuItems.isEmpty) {
      if (mounted) showToast(context, 'Add menu items first.', isError: true);
      return;
    }
    if (!mounted) return;
    var menuItemId = existing != null ? toInt(existing['menu_item_id']) : toInt(menuItems.first['id']);
    int? variantId = existing?['variant_id'] == null ? null : toInt(existing?['variant_id']);
    final notesCtrl = TextEditingController(text: existing?['notes']?.toString() ?? '');
    final lines = <({int ingredientId, TextEditingController qty, String unit})>[
      if (existing != null)
        for (final ing in (existing['ingredients'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>())
          (
            ingredientId: toInt(ing['ingredient_id']),
            qty: TextEditingController(text: _trimNum(toDouble(ing['quantity_entered']))),
            unit: ing['unit_entered']?.toString() ?? 'g',
          )
      else
        (
          ingredientId: toInt(_summary.first['ingredient_id']),
          qty: TextEditingController(text: '10'),
          unit: _summary.first['display_unit']?.toString() ?? 'g',
        ),
    ];
    final disposedExtras = <TextEditingController>[];

    final ok = await showViolaForm(
      context,
      title: existing == null ? 'Add recipe' : 'Edit recipe: ${existing['menu_item_name']}',
      subtitle: 'Links a menu item to the ingredients deducted on each sale.',
      confirmLabel: 'Save recipe',
      fullScreenOnPhone: true,
      maxWidth: 540,
      builder: (ctx, refresh, submit) {
        final curItem = menuItems.where((m) => toInt(m['id']) == menuItemId).firstOrNull;
        final variants = (curItem?['variants'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();
        final compact = isPhoneWidth(ctx);
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            DropdownButtonFormField<int>(
              initialValue: menuItemId,
              isExpanded: true,
              decoration: InputDecoration(
                labelText: 'Menu item',
                helperText: existing != null ? 'Menu item is locked while editing this recipe.' : null,
              ),
              items: [for (final m in menuItems) DropdownMenuItem(value: toInt(m['id']), child: Text(m['name'].toString()))],
              onChanged: existing != null
                  ? null
                  : (v) {
                      menuItemId = v ?? menuItemId;
                      variantId = null;
                      refresh();
                    },
            ),
            if (variants.isNotEmpty) ...[
              const SizedBox(height: ViolaSpace.s12),
              DropdownButtonFormField<int?>(
                initialValue: variants.any((v) => toInt(v['id']) == variantId) ? variantId : null,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Size/Option (optional)'),
                items: [
                  const DropdownMenuItem<int?>(value: null, child: Text('All sizes / base recipe')),
                  for (final v in variants) DropdownMenuItem<int?>(value: toInt(v['id']), child: Text(v['name'].toString())),
                ],
                onChanged: existing != null
                    ? null
                    : (v) {
                        variantId = v;
                        refresh();
                      },
              ),
            ],
            const SizedBox(height: ViolaSpace.s12),
            const Text('Ingredients per serving', style: ViolaType.body14Semi),
            const SizedBox(height: ViolaSpace.s8),
            for (var i = 0; i < lines.length; i++)
              Padding(
                padding: const EdgeInsets.only(bottom: ViolaSpace.s12),
                child: compact
                    ? Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          DropdownButtonFormField<int>(
                            initialValue: lines[i].ingredientId,
                            isExpanded: true,
                            decoration: const InputDecoration(labelText: 'Ingredient'),
                            items: [
                              for (final s in _summary)
                                DropdownMenuItem(value: toInt(s['ingredient_id']), child: Text(s['name'].toString())),
                            ],
                            onChanged: (v) {
                              if (v == null) return;
                              final ing = _summary.firstWhere((x) => toInt(x['ingredient_id']) == v);
                              lines[i] = (
                                ingredientId: v,
                                qty: lines[i].qty,
                                unit: ing['display_unit']?.toString() ?? 'g',
                              );
                              refresh();
                            },
                          ),
                          const SizedBox(height: ViolaSpace.s8),
                          Row(
                            children: [
                              Expanded(
                                child: TextField(
                                  controller: lines[i].qty,
                                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                                  decoration: InputDecoration(labelText: 'Qty (${lines[i].unit})'),
                                ),
                              ),
                              IconButton(
                                tooltip: 'Remove ingredient',
                                onPressed: lines.length <= 1
                                    ? null
                                    : () {
                                        disposedExtras.add(lines[i].qty);
                                        lines.removeAt(i);
                                        refresh();
                                      },
                                icon: const Icon(Icons.delete_outline, color: ViolaColors.danger),
                              ),
                            ],
                          ),
                        ],
                      )
                    : Row(
                        children: [
                          Expanded(
                            flex: 3,
                            child: DropdownButtonFormField<int>(
                              initialValue: lines[i].ingredientId,
                              isExpanded: true,
                              decoration: const InputDecoration(labelText: 'Ingredient'),
                              items: [
                                for (final s in _summary)
                                  DropdownMenuItem(value: toInt(s['ingredient_id']), child: Text(s['name'].toString())),
                              ],
                              onChanged: (v) {
                                if (v == null) return;
                                final ing = _summary.firstWhere((x) => toInt(x['ingredient_id']) == v);
                                lines[i] = (
                                  ingredientId: v,
                                  qty: lines[i].qty,
                                  unit: ing['display_unit']?.toString() ?? 'g',
                                );
                                refresh();
                              },
                            ),
                          ),
                          const SizedBox(width: ViolaSpace.s8),
                          Expanded(
                            flex: 2,
                            child: TextField(
                              controller: lines[i].qty,
                              keyboardType: const TextInputType.numberWithOptions(decimal: true),
                              decoration: InputDecoration(labelText: 'Qty (${lines[i].unit})'),
                            ),
                          ),
                          IconButton(
                            tooltip: 'Remove ingredient',
                            onPressed: lines.length <= 1
                                ? null
                                : () {
                                    disposedExtras.add(lines[i].qty);
                                    lines.removeAt(i);
                                    refresh();
                                  },
                            icon: const Icon(Icons.delete_outline, color: ViolaColors.danger),
                          ),
                        ],
                      ),
              ),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: () {
                  lines.add((
                    ingredientId: toInt(_summary.first['ingredient_id']),
                    qty: TextEditingController(text: '10'),
                    unit: _summary.first['display_unit']?.toString() ?? 'g',
                  ));
                  refresh();
                },
                icon: const Icon(Icons.add_outlined, size: 18),
                label: const Text('Add ingredient line'),
              ),
            ),
            const SizedBox(height: ViolaSpace.s8),
            TextField(
              controller: notesCtrl,
              textInputAction: TextInputAction.done,
              onSubmitted: (_) => submit(),
              decoration: const InputDecoration(labelText: 'Notes (optional)'),
            ),
          ],
        );
      },
      onSubmit: () async {
        final payloadLines = [
          for (final l in lines)
            {
              'ingredient_id': l.ingredientId,
              'quantity': double.tryParse(l.qty.text.trim()) ?? 0,
              'unit': l.unit,
            }
        ];
        if (payloadLines.any((l) => (l['quantity'] as num) <= 0)) {
          return 'Every ingredient quantity must be greater than 0.';
        }
        await widget.state.api.post('/api/recipes', {
          'menu_item_id': menuItemId,
          'variant_id': variantId,
          'ingredients': payloadLines,
          'notes': notesCtrl.text.trim(),
        });
        return null;
      },
    );
    notesCtrl.dispose();
    for (final l in lines) {
      l.qty.dispose();
    }
    for (final c in disposedExtras) {
      c.dispose();
    }
    if (ok && mounted) {
      showToast(context, 'Recipe saved.');
      _load(silent: true);
    }
  }

  Future<void> _deleteRecipe(Map<String, dynamic> r) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Delete recipe for ${r['menu_item_name']}?'),
        content: const Text('Sales of this item will stop deducting ingredient stock.'),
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
      await widget.state.api.delete('/api/recipes/${r['id']}');
      if (mounted) showToast(context, 'Recipe deleted.');
      _load(silent: true);
    } catch (e) {
      if (mounted) showToast(context, errorText(e), isError: true);
    }
  }

  Future<void> _adjustStock({int? ingredientId, String type = 'adjustment'}) async {
    if (_summary.isEmpty) {
      showToast(context, 'Add ingredients first, then you can adjust their stock.', isError: true);
      return;
    }
    final done = await showDialog<bool>(
      context: context,
      builder: (ctx) => _AdjustStockDialog(
        state: widget.state,
        summary: _summary,
        balances: (_overview?['balances'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>(),
        locations: _locations,
        initialIngredientId: ingredientId,
        initialType: type,
      ),
    );
    if (done == true) {
      if (mounted) showToast(context, 'Stock updated.');
      _load(silent: true);
    }
  }

  Future<void> _showIngredientDetail(Map<String, dynamic> s) async {
    final id = toInt(s['ingredient_id']);
    final level = _levelOf(s);
    final balances = (_overview?['balances'] as List<dynamic>? ?? [])
        .cast<Map<String, dynamic>>()
        .where((b) => toInt(b['ingredient_id']) == id && b['storage_location_id'] != null)
        .toList();
    final recent = _movements.where((m) => toInt(m['ingredient_id']) == id).take(6).toList();
    final adjust = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(s['name'].toString()),
        content: SizedBox(
          width: 480,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Wrap(
                  spacing: ViolaSpace.s8,
                  runSpacing: ViolaSpace.s8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    _levelPill(level),
                    Text('SKU ${s['sku']}', style: ViolaType.caption12),
                  ],
                ),
                const SizedBox(height: ViolaSpace.s16),
                _detailLine('On hand', s['friendly_quantity'].toString()),
                _detailLine('Reorder level', s['friendly_reorder'].toString()),
                _detailLine('Stock value', formatPkr(s['total_value_paisa'])),
                if (balances.isNotEmpty) ...[
                  const SizedBox(height: ViolaSpace.s16),
                  const Text('By storage location', style: ViolaType.body14Semi),
                  const SizedBox(height: ViolaSpace.s4),
                  for (final b in balances)
                    _detailLine(
                      b['storage_location_name'].toString(),
                      '${_trimNum(toDouble(b['quantity_base']))} ${b['base_unit']}',
                    ),
                ],
                const SizedBox(height: ViolaSpace.s16),
                const Text('Recent activity', style: ViolaType.body14Semi),
                const SizedBox(height: ViolaSpace.s4),
                if (recent.isEmpty)
                  Text('No movements recorded yet.', style: ViolaType.body14.copyWith(color: ViolaColors.muted))
                else
                  for (final m in recent)
                    _detailLine(
                      '${_movementLabel(m['movement_type'])}, ${formatDateTimePkt(m['created_at'])}',
                      '${_signedQty(toDouble(m['quantity_entered']))} ${m['unit_entered']}',
                    ),
              ],
            ),
          ),
        ),
        actions: [
          if (_canAdjust)
            OutlinedButton.icon(
              onPressed: () {
                Navigator.pop(ctx, false);
                _deleteIngredient(s);
              },
              icon: const Icon(Icons.delete_outline, size: 18, color: ViolaColors.danger),
              label: const Text('Delete', style: TextStyle(color: ViolaColors.danger)),
            ),
          if (_canAdjust)
            OutlinedButton.icon(
              onPressed: () {
                Navigator.pop(ctx, false);
                _ingredientForm(s);
              },
              icon: const Icon(Icons.edit_outlined, size: 18),
              label: const Text('Edit'),
            ),
          OutlinedButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Close')),
          if (_canAdjust)
            ElevatedButton.icon(
              onPressed: () => Navigator.pop(ctx, true),
              icon: const Icon(Icons.tune_outlined, size: 18),
              label: const Text('Adjust stock'),
            ),
        ],
      ),
    );
    if (adjust == true && mounted) _adjustStock(ingredientId: id);
  }

  Widget _detailLine(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: ViolaSpace.s4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(child: Text(label, style: ViolaType.body14.copyWith(color: ViolaColors.muted))),
          const SizedBox(width: ViolaSpace.s12),
          Text(value, textAlign: TextAlign.right, style: ViolaType.amount14(bold: false)),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------- recipes import

  Future<void> _downloadRecipesTemplate() async {
    try {
      final bytes = await widget.state.api.getBytes('/api/templates/recipes');
      final saved = await FilePicker.platform.saveFile(
        dialogTitle: 'Save recipe template',
        fileName: 'viola_cafe_recipes_template.xlsx',
        type: FileType.custom,
        allowedExtensions: ['xlsx'],
        bytes: bytes,
      );
      if (mounted && saved != null) showToast(context, 'Template saved.');
    } catch (e) {
      if (mounted) showToast(context, 'Could not download the template. $e', isError: true);
    }
  }

  Future<void> _pickAndPreviewRecipesExcel() async {
    final res = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['xlsx'],
      withData: true,
    );
    if (res == null || res.files.single.bytes == null) return;
    setState(() => _importing = true);
    final b64 = base64Encode(res.files.single.bytes!);
    try {
      final prev = await widget.state.api.post('/api/recipes/import/preview', {'file_base64': b64});
      if (!mounted) return;
      setState(() {
        _recipeFileB64 = b64;
        _recipeFileName = res.files.single.name;
        _recipePreview = prev;
      });
    } catch (e) {
      if (mounted) showToast(context, 'Could not read that file. $e', isError: true);
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }

  Future<void> _commitRecipesExcel() async {
    if (_recipeFileB64 == null || _recipePreview == null) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Import recipes'),
        content: Text(
          'Save ${_recipePreview!['recipes_count']} recipe(s) from $_recipeFileName? '
          'Existing recipes for the same menu items will be updated.',
        ),
        actions: [
          OutlinedButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          ElevatedButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Import')),
        ],
      ),
    );
    if (confirmed != true) return;
    setState(() => _importing = true);
    try {
      final res = await widget.state.api.post('/api/recipes/import/commit', {'file_base64': _recipeFileB64});
      if (mounted) showToast(context, 'Imported ${res['saved_recipes_count']} recipe(s).');
      if (!mounted) return;
      setState(() {
        _recipeFileB64 = null;
        _recipeFileName = null;
        _recipePreview = null;
        _section = 'recipes';
      });
      _load(silent: true);
    } catch (e) {
      if (mounted) showToast(context, 'Import failed. $e', isError: true);
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }

  // ---------------------------------------------------------------- build

  List<SectionOption> get _options => [
        const SectionOption('ingredients', 'Ingredients', Icons.inventory_2_outlined),
        const SectionOption('activity', 'All activity', Icons.history_outlined),
        const SectionOption('purchases', 'Purchases received', Icons.local_shipping_outlined),
        const SectionOption('adjustments', 'Adjustments', Icons.tune_outlined),
        const SectionOption('waste', 'Waste', Icons.delete_outline),
        const SectionOption('counts', 'Counts', Icons.fact_check_outlined),
        const SectionOption('recipes', 'Recipes', Icons.menu_book_outlined),
        if (_canManageRecipes) const SectionOption('import', 'Import recipes', Icons.upload_file_outlined),
      ];

  @override
  Widget build(BuildContext context) {
    final gutter = pageGutter(context);
    final updated = _updatedAt == null ? null : 'Updated ${formatTimePkt(_updatedAt!.toUtc())}';
    final options = _options;
    final section = options.any((o) => o.id == _section) ? _section : 'ingredients';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(gutter, ViolaSpace.s16, gutter, ViolaSpace.s8),
          child: PageHeader(
            title: 'Stock',
            subtitle: updated ?? 'Ingredients, deliveries, waste and recipes',
            actions: [
              if (_canAdjust && section == 'ingredients')
                OutlinedButton.icon(
                  onPressed: _hasData ? () => _ingredientForm() : null,
                  icon: const Icon(Icons.add_outlined, size: 18),
                  label: const Text('Add ingredient'),
                ),
              if (_canAdjust && _locations.length >= 2 && section == 'ingredients')
                OutlinedButton.icon(
                  onPressed: _hasData ? _transferStock : null,
                  icon: const Icon(Icons.swap_horiz_outlined, size: 18),
                  label: const Text('Transfer'),
                ),
              if (_canManageRecipes && section == 'recipes')
                OutlinedButton.icon(
                  onPressed: _hasData ? () => _recipeForm() : null,
                  icon: const Icon(Icons.menu_book_outlined, size: 18),
                  label: const Text('Add recipe'),
                ),
              IconButton(
                tooltip: 'Refresh stock',
                onPressed: _refreshing ? null : () => _load(),
                icon: const Icon(Icons.refresh_outlined),
              ),
            ],
            primaryAction: _canAdjust
                ? ElevatedButton.icon(
                    onPressed: _hasData ? () => _adjustStock() : null,
                    icon: const Icon(Icons.tune_outlined, size: 18),
                    label: const Text('Adjust stock'),
                  )
                : null,
          ),
        ),
        if (_refreshing || _importing)
          const LinearProgressIndicator(minHeight: 2, color: ViolaColors.primary)
        else
          const SizedBox(height: 2),
        Expanded(
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : _loadError != null
                  ? ErrorRetryPanel(message: _loadError!, onRetry: () => _load())
                  : SectionLayout(
                      options: options,
                      selectedId: section,
                      label: 'Show',
                      onChanged: (id) => setState(() {
                        _section = id;
                        _highlightId = null;
                      }),
                      child: _sectionBody(section, gutter),
                    ),
        ),
      ],
    );
  }

  Widget _sectionBody(String section, double gutter) {
    switch (section) {
      case 'ingredients':
        return _buildIngredients(gutter);
      case 'recipes':
        return _buildRecipes(gutter);
      case 'import':
        return _buildImport(gutter);
      default:
        return _buildMovements(section, gutter);
    }
  }

  EdgeInsets _listPadding(double gutter) {
    // On desktop the left list already provides spacing, so keep the right gutter only.
    return EdgeInsets.fromLTRB(
      isPhoneWidth(context) ? gutter : ViolaSpace.s8,
      ViolaSpace.s8,
      gutter,
      ViolaSpace.s24,
    );
  }

  // ---------------------------------------------------------------- ingredients

  Widget _buildIngredients(double gutter) {
    final all = _summary;
    final lowCount = all.where((s) => _levelOf(s) != _StockLevel.ok).length;
    final outCount = all.where((s) => _levelOf(s) == _StockLevel.out).length;
    final q = _searchCtrl.text.trim().toLowerCase();
    final rows = all.where((s) {
      if (_filter == 'low' && _levelOf(s) == _StockLevel.ok) return false;
      if (_filter == 'out' && _levelOf(s) != _StockLevel.out) return false;
      if (q.isEmpty) return true;
      return s['name'].toString().toLowerCase().contains(q) || s['sku'].toString().toLowerCase().contains(q);
    }).toList();
    final phone = isPhoneWidth(context);
    final totalVal = _overview?['total_inventory_value_paisa'] ?? 0;

    final search = TextField(
      controller: _searchCtrl,
      decoration: InputDecoration(
        hintText: 'Search by name or SKU',
        prefixIcon: const Icon(Icons.search_outlined, size: 20),
        suffixIcon: _searchCtrl.text.isEmpty
            ? null
            : IconButton(
                tooltip: 'Clear search',
                icon: const Icon(Icons.close_outlined, size: 18),
                onPressed: () => setState(_searchCtrl.clear),
              ),
      ),
      onChanged: (_) => setState(() {}),
    );
    final chips = Wrap(
      spacing: ViolaSpace.s8,
      runSpacing: ViolaSpace.s8,
      children: [
        ChoiceChip(
          label: Text('All (${all.length})'),
          selected: _filter == 'all',
          onSelected: (_) => setState(() => _filter = 'all'),
        ),
        ChoiceChip(
          label: Text('Low stock ($lowCount)'),
          selected: _filter == 'low',
          onSelected: (_) => setState(() => _filter = 'low'),
        ),
        if (outCount > 0)
          ChoiceChip(
            label: Text('Out of stock ($outCount)'),
            selected: _filter == 'out',
            onSelected: (_) => setState(() => _filter = 'out'),
          ),
      ],
    );

    return ListView(
      key: const PageStorageKey('stock-ingredients'),
      padding: _listPadding(gutter),
      children: [
        if (phone) ...[
          search,
          const SizedBox(height: ViolaSpace.s12),
          chips,
        ] else
          Row(
            children: [
              SizedBox(width: 320, child: search),
              const SizedBox(width: ViolaSpace.s16),
              Expanded(child: chips),
            ],
          ),
        const SizedBox(height: ViolaSpace.s8),
        Text(
          'Stock value ${formatPkr(totalVal)}. Low stock includes items that are out of stock.',
          style: ViolaType.caption12,
        ),
        const SizedBox(height: ViolaSpace.s12),
        if (all.isEmpty)
          const Padding(
            padding: EdgeInsets.only(top: ViolaSpace.s24),
            child: EmptyStatePanel(
              icon: Icons.inventory_2_outlined,
              title: 'No ingredients yet',
              message: 'Ingredients appear here once they are set up and received from suppliers.',
            ),
          )
        else if (rows.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: ViolaSpace.s24),
            child: EmptyStatePanel(
              icon: Icons.check_circle_outline,
              title: _filter == 'low' && q.isEmpty ? 'Nothing is low on stock' : 'No ingredients match',
              message: _filter == 'low' && q.isEmpty
                  ? 'Every ingredient is above its reorder level.'
                  : 'Try a different name or clear the filter.',
              actionLabel: 'Show all ingredients',
              onAction: () => setState(() {
                _filter = 'all';
                _searchCtrl.clear();
              }),
            ),
          )
        else
          Container(
            decoration: BoxDecoration(
              color: ViolaColors.surface,
              borderRadius: BorderRadius.circular(ViolaRadius.md),
              border: Border.all(color: ViolaColors.border),
            ),
            clipBehavior: Clip.antiAlias,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (!phone)
                  const ViolaTableHeader(
                    children: [
                      Expanded(flex: 4, child: Text('Ingredient', style: ViolaType.caption12Semi)),
                      Expanded(flex: 2, child: Text('On hand', textAlign: TextAlign.right, style: ViolaType.caption12Semi)),
                      Expanded(flex: 2, child: Text('Reorder at', textAlign: TextAlign.right, style: ViolaType.caption12Semi)),
                      Expanded(flex: 2, child: Text('Value', textAlign: TextAlign.right, style: ViolaType.caption12Semi)),
                      SizedBox(width: 136, child: Text('Status', textAlign: TextAlign.right, style: ViolaType.caption12Semi)),
                    ],
                  ),
                for (var i = 0; i < rows.length; i++) _ingredientRow(rows[i], phone, last: i == rows.length - 1),
              ],
            ),
          ),
      ],
    );
  }

  Widget _ingredientRow(Map<String, dynamic> s, bool phone, {required bool last}) {
    final id = toInt(s['ingredient_id']);
    final level = _levelOf(s);
    final highlighted = _highlightId == id;
    final qtyColor = level == _StockLevel.ok ? ViolaColors.ink : (level == _StockLevel.out ? ViolaColors.danger : ViolaColors.warning);
    final decoration = BoxDecoration(
      color: highlighted ? ViolaColors.primaryTint : ViolaColors.surface,
      border: last ? null : const Border(bottom: BorderSide(color: ViolaColors.border)),
    );

    final Widget content;
    if (phone) {
      content = Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(s['name'].toString(), style: ViolaType.body14Bold),
                const SizedBox(height: ViolaSpace.s4),
                Text.rich(
                  TextSpan(
                    children: [
                      const TextSpan(text: 'On hand '),
                      TextSpan(text: s['friendly_quantity'].toString(), style: ViolaType.amount14(color: qtyColor)),
                    ],
                  ),
                  style: ViolaType.body14,
                ),
                Text(
                  '${s['sku']} • Reorder at ${s['friendly_reorder']} • ${formatPkr(s['total_value_paisa'])}',
                  style: ViolaType.caption12,
                ),
              ],
            ),
          ),
          const SizedBox(width: ViolaSpace.s12),
          _levelPill(level),
          const SizedBox(width: ViolaSpace.s4),
          const Icon(Icons.chevron_right_outlined, size: 18, color: ViolaColors.muted),
        ],
      );
    } else {
      content = Row(
        children: [
          Expanded(
            flex: 4,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(s['name'].toString(), style: ViolaType.body14Bold),
                Text(s['sku'].toString(), style: ViolaType.caption12),
              ],
            ),
          ),
          Expanded(
            flex: 2,
            child: Text(
              s['friendly_quantity'].toString(),
              textAlign: TextAlign.right,
              style: ViolaType.amount14(color: qtyColor),
            ),
          ),
          Expanded(
            flex: 2,
            child: Text(
              s['friendly_reorder'].toString(),
              textAlign: TextAlign.right,
              style: ViolaType.amount14(color: ViolaColors.muted, bold: false),
            ),
          ),
          Expanded(
            flex: 2,
            child: Text(
              formatPkr(s['total_value_paisa']),
              textAlign: TextAlign.right,
              style: ViolaType.amount14(bold: false),
            ),
          ),
          SizedBox(width: 136, child: Align(alignment: Alignment.centerRight, child: _levelPill(level))),
        ],
      );
    }

    return Semantics(
      button: true,
      label: '${s['name']}, ${s['friendly_quantity']} on hand, ${level == _StockLevel.ok ? 'OK' : level == _StockLevel.low ? 'Low stock' : 'Out of stock'}',
      child: InkWell(
        onTap: () => _showIngredientDetail(s),
        focusColor: ViolaColors.primaryBorder,
        hoverColor: ViolaColors.surfaceSubtle,
        child: Container(
          constraints: const BoxConstraints(minHeight: 56),
          padding: const EdgeInsets.symmetric(horizontal: ViolaSpace.s16, vertical: ViolaSpace.s12),
          decoration: decoration,
          child: content,
        ),
      ),
    );
  }

  // ---------------------------------------------------------------- movements

  Widget _buildMovements(String section, double gutter) {
    final types = _movementGroups[section];
    final rows = types == null ? _movements : _movements.where((m) => types.contains(m['movement_type'])).toList();
    final phone = isPhoneWidth(context);

    final (icon, title, message) = switch (section) {
      'purchases' => (
          Icons.local_shipping_outlined,
          'No deliveries received yet',
          'Stock received against supplier invoices is listed here.'
        ),
      'adjustments' => (
          Icons.tune_outlined,
          'No adjustments yet',
          'Manual corrections, department issues and transfers are listed here.'
        ),
      'waste' => (Icons.delete_outline, 'No waste recorded', 'Spoilage and waste you record is listed here.'),
      'counts' => (
          Icons.fact_check_outlined,
          'No stock counts yet',
          'Corrections from physical stock counts are listed here.'
        ),
      _ => (
          Icons.history_outlined,
          'No stock movements yet',
          'Sales, deliveries, waste and adjustments appear here as they happen.'
        ),
    };

    final heading = switch (section) {
      'purchases' => 'Purchases received',
      'adjustments' => 'Adjustments',
      'waste' => 'Waste',
      'counts' => 'Counts',
      _ => 'All activity',
    };

    return ListView(
      key: PageStorageKey('stock-$section'),
      padding: _listPadding(gutter),
      children: [
        Row(
          children: [
            Expanded(child: Text(heading, style: ViolaType.body16Bold)),
            if (_canAdjust && (section == 'adjustments' || section == 'waste' || section == 'counts'))
              OutlinedButton.icon(
                onPressed: () => _adjustStock(
                  type: switch (section) {
                    'waste' => 'waste',
                    'counts' => 'stock_count',
                    _ => 'adjustment',
                  },
                ),
                icon: const Icon(Icons.add_outlined, size: 18),
                label: Text(switch (section) {
                  'waste' => 'Record waste',
                  'counts' => 'Record count',
                  _ => 'Add adjustment',
                }),
              ),
          ],
        ),
        const SizedBox(height: ViolaSpace.s4),
        Text(
          rows.isEmpty
              ? 'No entries in this section (out of latest ${_movements.length} movements).'
              : 'Showing ${rows.length} ${rows.length == 1 ? 'entry' : 'entries'} (from latest ${_movements.length} movements).',
          style: ViolaType.caption12,
        ),
        const SizedBox(height: ViolaSpace.s12),
        if (rows.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: ViolaSpace.s24),
            child: EmptyStatePanel(icon: icon, title: title, message: message),
          )
        else
          Container(
            decoration: BoxDecoration(
              color: ViolaColors.surface,
              borderRadius: BorderRadius.circular(ViolaRadius.md),
              border: Border.all(color: ViolaColors.border),
            ),
            clipBehavior: Clip.antiAlias,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (!phone)
                  const ViolaTableHeader(
                    children: [
                      Expanded(flex: 2, child: Text('When', style: ViolaType.caption12Semi)),
                      Expanded(flex: 3, child: Text('Ingredient', style: ViolaType.caption12Semi)),
                      Expanded(flex: 3, child: Text('What happened', style: ViolaType.caption12Semi)),
                      Expanded(flex: 2, child: Text('Quantity', textAlign: TextAlign.right, style: ViolaType.caption12Semi)),
                      Expanded(flex: 4, child: Padding(padding: EdgeInsets.only(left: ViolaSpace.s16), child: Text('Details', style: ViolaType.caption12Semi))),
                    ],
                  ),
                for (var i = 0; i < rows.length; i++) _movementRow(rows[i], phone, last: i == rows.length - 1),
              ],
            ),
          ),
      ],
    );
  }

  Widget _movementRow(Map<String, dynamic> m, bool phone, {required bool last}) {
    final qty = toDouble(m['quantity_entered']);
    final qtyText = '${_signedQty(qty)} ${m['unit_entered']}';
    final dept = (m['department'] ?? '').toString();
    final notes = (m['notes'] ?? '').toString();
    final actor = (m['actor_name'] ?? '').toString();
    final where = [
      m['storage_location_name']?.toString() ?? '',
      if (dept.isNotEmpty) 'to $dept',
    ].where((e) => e.isNotEmpty).join(' ');
    final detail = [where, notes, if (actor.isNotEmpty) 'By $actor'].where((e) => e.isNotEmpty).join('. ');
    final decoration = BoxDecoration(
      border: last ? null : const Border(bottom: BorderSide(color: ViolaColors.border)),
    );

    if (phone) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: ViolaSpace.s16, vertical: ViolaSpace.s12),
        decoration: decoration,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(child: Text(m['ingredient_name'].toString(), style: ViolaType.body14Bold)),
                const SizedBox(width: ViolaSpace.s8),
                Text(qtyText, style: ViolaType.amount14()),
              ],
            ),
            Text(
              '${_movementLabel(m['movement_type'])}, ${formatDateTimePkt(m['created_at'])}',
              style: ViolaType.body14.copyWith(color: ViolaColors.muted),
            ),
            if (detail.isNotEmpty) Text(detail, style: ViolaType.caption12),
          ],
        ),
      );
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: ViolaSpace.s16, vertical: ViolaSpace.s12),
      decoration: decoration,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(flex: 2, child: Text(formatDateTimePkt(m['created_at']), style: ViolaType.body14)),
          Expanded(flex: 3, child: Text(m['ingredient_name'].toString(), style: ViolaType.body14Semi)),
          Expanded(flex: 3, child: Text(_movementLabel(m['movement_type']), style: ViolaType.body14)),
          Expanded(flex: 2, child: Text(qtyText, textAlign: TextAlign.right, style: ViolaType.amount14())),
          Expanded(
            flex: 4,
            child: Padding(
              padding: const EdgeInsets.only(left: ViolaSpace.s16),
              child: Text(detail, style: ViolaType.caption12),
            ),
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------- recipes

  Widget _buildRecipes(double gutter) {
    if (_recipes.isEmpty) {
      return Padding(
        padding: _listPadding(gutter),
        child: EmptyStatePanel(
          icon: Icons.menu_book_outlined,
          title: 'No recipes yet',
          message: 'Recipes tell the system which ingredients each menu item uses, so stock drops after every sale.',
          actionLabel: _canManageRecipes ? 'Add recipe' : null,
          onAction: _canManageRecipes ? () => _recipeForm() : null,
        ),
      );
    }
    return ListView.separated(
      key: const PageStorageKey('stock-recipes'),
      padding: _listPadding(gutter),
      itemCount: _recipes.length,
      separatorBuilder: (_, __) => const SizedBox(height: ViolaSpace.s8),
      itemBuilder: (_, i) {
        final r = _recipes[i];
        final ings = (r['ingredients'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();
        final variant = r['variant_name'] != null ? ' (${r['variant_name']})' : '';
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
            title: Text('${r['menu_item_name']}$variant', style: ViolaType.body16Bold),
            subtitle: Text(
              '${ings.length} ingredient${ings.length == 1 ? '' : 's'}. Cost per serving ${formatPkr(r['estimated_cost_paisa'])}',
              style: ViolaType.caption12,
            ),
            children: [
              if (ings.isEmpty)
                const Padding(
                  padding: EdgeInsets.all(ViolaSpace.s16),
                  child: Text('No ingredients listed for this recipe.', style: ViolaType.body14),
                ),
              for (final ing in ings)
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: ViolaSpace.s16, vertical: ViolaSpace.s8),
                  child: Row(
                    children: [
                      Expanded(child: Text(ing['ingredient_name'].toString(), style: ViolaType.body14)),
                      const SizedBox(width: ViolaSpace.s12),
                      Text(
                        '${_trimNum(toDouble(ing['quantity_entered']))} ${ing['unit_entered']}',
                        style: ViolaType.amount14(bold: false),
                      ),
                    ],
                  ),
                ),
              if (_canManageRecipes)
                Padding(
                  padding: const EdgeInsets.fromLTRB(ViolaSpace.s16, ViolaSpace.s4, ViolaSpace.s16, ViolaSpace.s12),
                  child: Wrap(
                    alignment: WrapAlignment.end,
                    spacing: ViolaSpace.s8,
                    runSpacing: ViolaSpace.s8,
                    children: [
                      OutlinedButton.icon(
                        onPressed: () => _recipeForm(r),
                        icon: const Icon(Icons.edit_outlined, size: 18),
                        label: const Text('Edit recipe'),
                      ),
                      OutlinedButton.icon(
                        onPressed: () => _deleteRecipe(r),
                        icon: const Icon(Icons.delete_outline, size: 18, color: ViolaColors.danger),
                        label: const Text('Delete', style: TextStyle(color: ViolaColors.danger)),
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

  // ---------------------------------------------------------------- recipe import

  Widget _buildImport(double gutter) {
    final errors = (_recipePreview?['errors'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();
    final rows = (_recipePreview?['rows'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();
    final phone = isPhoneWidth(context);

    return ListView(
      key: const PageStorageKey('stock-import'),
      padding: _listPadding(gutter),
      children: [
        ViolaPanel(
          title: 'Step 1. Choose your recipe spreadsheet',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'Use an .xlsx file with one row per ingredient. A file can hold many menu items. Units: g, kg, mL, L, pcs.',
                style: ViolaType.body14.copyWith(color: ViolaColors.muted),
              ),
              const SizedBox(height: ViolaSpace.s12),
              Wrap(
                spacing: ViolaSpace.s8,
                runSpacing: ViolaSpace.s8,
                children: [
                  OutlinedButton.icon(
                    onPressed: _importing ? null : _pickAndPreviewRecipesExcel,
                    icon: const Icon(Icons.upload_file_outlined, size: 18),
                    label: Text(_recipeFileName == null ? 'Choose file' : 'Change file'),
                  ),
                  OutlinedButton.icon(
                    onPressed: _downloadRecipesTemplate,
                    icon: const Icon(Icons.download_outlined, size: 18),
                    label: const Text('Download template'),
                  ),
                ],
              ),
              if (_recipeFileName != null) ...[
                const SizedBox(height: ViolaSpace.s12),
                Text('Selected file: $_recipeFileName', style: ViolaType.body14Semi),
              ],
            ],
          ),
        ),
        if (_recipePreview != null) ...[
          const SizedBox(height: ViolaSpace.s12),
          if (errors.isNotEmpty)
            Container(
              padding: const EdgeInsets.all(ViolaSpace.s16),
              decoration: BoxDecoration(
                color: ViolaColors.dangerBg,
                borderRadius: BorderRadius.circular(ViolaRadius.md),
                border: Border.all(color: ViolaColors.dangerBorder),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Step 2. Fix ${errors.length} problem${errors.length == 1 ? '' : 's'} in the file, then choose it again',
                    style: ViolaType.body14Bold.copyWith(color: ViolaColors.danger),
                  ),
                  const SizedBox(height: ViolaSpace.s8),
                  for (final e in errors)
                    Padding(
                      padding: const EdgeInsets.only(bottom: ViolaSpace.s4),
                      child: Text(
                        'Row ${e['row']}: ${(e['errors'] as List).join('; ')}',
                        style: ViolaType.body14,
                      ),
                    ),
                ],
              ),
            )
          else
            ViolaPanel(
              title: 'Step 2. Review ${_recipePreview!['recipes_count']} recipe(s)',
              trailing: StatusPill.fromStatus('ready'),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'No problems found. Importing updates existing recipes for the same menu items.',
                    style: ViolaType.body14.copyWith(color: ViolaColors.muted),
                  ),
                  const SizedBox(height: ViolaSpace.s12),
                  ElevatedButton.icon(
                    onPressed: _importing ? null : _commitRecipesExcel,
                    icon: const Icon(Icons.check_circle_outline, size: 18),
                    label: const Text('Import recipes'),
                  ),
                ],
              ),
            ),
        ],
        if (rows.isNotEmpty) ...[
          const SizedBox(height: ViolaSpace.s12),
          Container(
            decoration: BoxDecoration(
              color: ViolaColors.surface,
              borderRadius: BorderRadius.circular(ViolaRadius.md),
              border: Border.all(color: ViolaColors.border),
            ),
            clipBehavior: Clip.antiAlias,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (!phone)
                  const ViolaTableHeader(
                    children: [
                      SizedBox(width: 64, child: Text('Row', style: ViolaType.caption12Semi)),
                      Expanded(flex: 3, child: Text('Menu item', style: ViolaType.caption12Semi)),
                      Expanded(flex: 3, child: Text('Ingredient', style: ViolaType.caption12Semi)),
                      Expanded(flex: 2, child: Text('Quantity', textAlign: TextAlign.right, style: ViolaType.caption12Semi)),
                      SizedBox(width: 96, child: Text('Check', textAlign: TextAlign.right, style: ViolaType.caption12Semi)),
                    ],
                  ),
                for (final r in rows) _previewRow(r, phone),
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _previewRow(Map<String, dynamic> r, bool phone) {
    final rowErrs = (r['errors'] as List<dynamic>? ?? []);
    final item = '${r['menu_item_name']} ${r['variant_name'] ?? ''}'.trim();
    final qty = '${r['quantity']} ${r['unit']}';
    final pill = StatusPill.fromStatus(rowErrs.isEmpty ? 'ready' : 'failed');
    final deco = BoxDecoration(
      color: rowErrs.isNotEmpty ? ViolaColors.dangerBg : ViolaColors.surface,
      border: const Border(bottom: BorderSide(color: ViolaColors.border)),
    );
    if (phone) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: ViolaSpace.s16, vertical: ViolaSpace.s12),
        decoration: deco,
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(item, style: ViolaType.body14Bold),
                  Text('${r['ingredient_name']}, $qty', style: ViolaType.body14),
                  Text('Row ${r['row']}', style: ViolaType.caption12),
                  if (rowErrs.isNotEmpty)
                    Text(rowErrs.join('; '), style: ViolaType.caption12.copyWith(color: ViolaColors.danger)),
                ],
              ),
            ),
            const SizedBox(width: ViolaSpace.s8),
            pill,
          ],
        ),
      );
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: ViolaSpace.s16, vertical: ViolaSpace.s12),
      decoration: deco,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(width: 64, child: Text('${r['row']}', style: ViolaType.body14)),
          Expanded(flex: 3, child: Text(item, style: ViolaType.body14)),
          Expanded(
            flex: 3,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(r['ingredient_name'].toString(), style: ViolaType.body14Semi),
                if (rowErrs.isNotEmpty)
                  Text(rowErrs.join('; '), style: ViolaType.caption12.copyWith(color: ViolaColors.danger)),
              ],
            ),
          ),
          Expanded(flex: 2, child: Text(qty, textAlign: TextAlign.right, style: ViolaType.amount14(bold: false))),
          SizedBox(width: 96, child: Align(alignment: Alignment.centerRight, child: pill)),
        ],
      ),
    );
  }
}

// -------------------------------------------------------------------- adjust stock dialog

class _AdjustStockDialog extends StatefulWidget {
  final ViolaAppState state;
  final List<Map<String, dynamic>> summary;
  final List<Map<String, dynamic>> balances;
  final List<Map<String, dynamic>> locations;
  final int? initialIngredientId;
  final String initialType;

  const _AdjustStockDialog({
    required this.state,
    required this.summary,
    required this.balances,
    required this.locations,
    required this.initialIngredientId,
    required this.initialType,
  });

  @override
  State<_AdjustStockDialog> createState() => _AdjustStockDialogState();
}

class _AdjustStockDialogState extends State<_AdjustStockDialog> {
  late int _ingId;
  late int _locId;
  late String _type;
  late String _unit;
  bool _inbound = false;
  bool _saving = false;
  String? _error;
  final _qty = TextEditingController();
  final _dept = TextEditingController();
  final _notes = TextEditingController();

  late final List<Map<String, dynamic>> _locs;

  @override
  void initState() {
    super.initState();
    final branch = widget.state.activeBranchId;
    final inBranch = widget.locations.where((l) => toInt(l['branch_id']) == branch).toList();
    _locs = inBranch.isNotEmpty ? inBranch : widget.locations;
    _locId = _locs.isNotEmpty ? toInt(_locs.first['id']) : 1;
    final start = widget.summary.firstWhere(
      (s) => toInt(s['ingredient_id']) == widget.initialIngredientId,
      orElse: () => widget.summary.first,
    );
    _ingId = toInt(start['ingredient_id']);
    _unit = start['display_unit'].toString();
    _type = widget.initialType;
    if (_type == 'department_issue') _dept.text = 'Espresso Bar';
  }

  @override
  void dispose() {
    _qty.dispose();
    _dept.dispose();
    _notes.dispose();
    super.dispose();
  }

  Map<String, dynamic> get _ingredient => widget.summary.firstWhere((s) => toInt(s['ingredient_id']) == _ingId);

  List<String> get _unitChoices {
    switch (_ingredient['base_unit'].toString()) {
      case 'g':
        return ['g', 'kg'];
      case 'mL':
        return ['mL', 'L'];
      default:
        return [_ingredient['base_unit'].toString()];
    }
  }

  double _onHandAtLocation() {
    var total = 0.0;
    for (final b in widget.balances) {
      if (toInt(b['ingredient_id']) == _ingId && toInt(b['storage_location_id']) == _locId) {
        total += toDouble(b['quantity_base']);
      }
    }
    return total;
  }

  bool get _directionChosen => _type == 'adjustment' || _type == 'stock_count';

  String get _title => switch (_type) {
        'department_issue' => 'Issue stock to a department',
        'waste' => 'Record waste',
        'stock_count' => 'Record a stock count correction',
        _ => 'Adjust stock',
      };

  Future<void> _save() async {
    final q = double.tryParse(_qty.text.trim());
    if (q == null || q <= 0) {
      setState(() => _error = 'Enter a quantity greater than 0.');
      return;
    }
    final needsReason = _type != 'department_issue';
    if (needsReason && _notes.text.trim().isEmpty) {
      setState(() => _error = 'Add a short reason so this change can be traced later.');
      return;
    }
    final inbound = _directionChosen && _inbound;
    if (!inbound) {
      final factor = (_unit == 'kg' || _unit == 'L') ? 1000.0 : 1.0;
      final have = _onHandAtLocation();
      if (q * factor > have + 0.0005) {
        final base = _ingredient['base_unit'];
        setState(() => _error = 'Only ${_trimNum(have)} $base is in this storage location. Lower the quantity or choose another location.');
        return;
      }
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.state.api.post('/api/inventory/movement', {
        'branch_id': widget.state.activeBranchId,
        'storage_location_id': _locId,
        'ingredient_id': _ingId,
        'movement_type': _type,
        'quantity': q,
        'unit': _unit,
        'is_inbound': inbound,
        'department': _type == 'department_issue' ? _dept.text.trim() : '',
        'notes': _notes.text.trim(),
      });
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = 'Could not save. $e';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(_title),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              DropdownButtonFormField<String>(
                initialValue: _type,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'What are you recording?'),
                items: const [
                  DropdownMenuItem(value: 'adjustment', child: Text('Add or remove stock')),
                  DropdownMenuItem(value: 'waste', child: Text('Waste or spoilage')),
                  DropdownMenuItem(value: 'stock_count', child: Text('Stock count correction')),
                  DropdownMenuItem(value: 'department_issue', child: Text('Issue to a department')),
                ],
                onChanged: _saving
                    ? null
                    : (v) => setState(() {
                          _type = v ?? _type;
                          if (_type == 'department_issue' && _dept.text.isEmpty) _dept.text = 'Espresso Bar';
                        }),
              ),
              const SizedBox(height: ViolaSpace.s12),
              DropdownButtonFormField<int>(
                initialValue: _ingId,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Ingredient'),
                items: [
                  for (final i in widget.summary)
                    DropdownMenuItem(
                      value: toInt(i['ingredient_id']),
                      child: Text('${i['name']} (${i['friendly_quantity']})', overflow: TextOverflow.ellipsis),
                    ),
                ],
                onChanged: _saving
                    ? null
                    : (v) => setState(() {
                          _ingId = v ?? _ingId;
                          _unit = _ingredient['display_unit'].toString();
                          if (!_unitChoices.contains(_unit)) _unit = _unitChoices.first;
                        }),
              ),
              if (_locs.length > 1) ...[
                const SizedBox(height: ViolaSpace.s12),
                DropdownButtonFormField<int>(
                  initialValue: _locId,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'Storage location'),
                  items: [
                    for (final l in _locs)
                      DropdownMenuItem(value: toInt(l['id']), child: Text(l['name'].toString(), overflow: TextOverflow.ellipsis)),
                  ],
                  onChanged: _saving ? null : (v) => setState(() => _locId = v ?? _locId),
                ),
              ],
              if (_directionChosen) ...[
                const SizedBox(height: ViolaSpace.s12),
                Wrap(
                  spacing: ViolaSpace.s8,
                  runSpacing: ViolaSpace.s8,
                  children: [
                    ChoiceChip(
                      label: const Text('Remove from stock'),
                      selected: !_inbound,
                      onSelected: _saving ? null : (_) => setState(() => _inbound = false),
                    ),
                    ChoiceChip(
                      label: const Text('Add to stock'),
                      selected: _inbound,
                      onSelected: _saving ? null : (_) => setState(() => _inbound = true),
                    ),
                  ],
                ),
              ],
              const SizedBox(height: ViolaSpace.s12),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: TextField(
                      controller: _qty,
                      autofocus: true,
                      enabled: !_saving,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      decoration: const InputDecoration(labelText: 'Quantity'),
                    ),
                  ),
                  const SizedBox(width: ViolaSpace.s8),
                  SizedBox(
                    width: 112,
                    child: DropdownButtonFormField<String>(
                      key: ValueKey('unit-$_ingId'),
                      initialValue: _unitChoices.contains(_unit) ? _unit : _unitChoices.first,
                      decoration: const InputDecoration(labelText: 'Unit'),
                      items: [for (final u in _unitChoices) DropdownMenuItem(value: u, child: Text(u))],
                      onChanged: _saving ? null : (v) => setState(() => _unit = v ?? _unit),
                    ),
                  ),
                ],
              ),
              if (_type == 'department_issue') ...[
                const SizedBox(height: ViolaSpace.s12),
                TextField(
                  controller: _dept,
                  enabled: !_saving,
                  decoration: const InputDecoration(labelText: 'Department', hintText: 'Espresso Bar, Hot Kitchen'),
                ),
              ],
              const SizedBox(height: ViolaSpace.s12),
              TextField(
                controller: _notes,
                enabled: !_saving,
                textInputAction: TextInputAction.done,
                onSubmitted: (_) => _save(),
                decoration: InputDecoration(
                  labelText: _type == 'department_issue' ? 'Note (optional)' : 'Reason',
                ),
              ),
              if (_error != null) ...[
                const SizedBox(height: ViolaSpace.s12),
                Container(
                  padding: const EdgeInsets.all(ViolaSpace.s12),
                  decoration: BoxDecoration(
                    color: ViolaColors.dangerBg,
                    borderRadius: BorderRadius.circular(ViolaRadius.md),
                    border: Border.all(color: ViolaColors.dangerBorder),
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.error_outline, size: 18, color: ViolaColors.danger),
                      const SizedBox(width: ViolaSpace.s8),
                      Expanded(child: Text(_error!, style: ViolaType.body14Semi.copyWith(color: ViolaColors.danger))),
                    ],
                  ),
                ),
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
              : const Text('Save'),
        ),
      ],
    );
  }
}
