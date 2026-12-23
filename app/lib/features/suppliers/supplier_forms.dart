import 'package:flutter/material.dart';
import 'package:viola_shared/viola_shared.dart';
import '../../core/format/labels.dart';
import '../../core/state/app_state.dart';
import '../../core/theme/viola_theme.dart';
import '../../core/widgets/common_widgets.dart';
import 'supplier_common.dart';

/// Opens the Add supplier form. Resolves to the new supplier id, or null when cancelled.
Future<int?> showAddSupplierDialog(
  BuildContext context, {
  required ViolaAppState state,
  required SupplierStore store,
}) {
  return showSupplierDialog<int>(
    context,
    maxWidth: 560,
    dismissible: false,
    builder: (ctx, fullscreen) => _AddSupplierView(state: state, store: store, fullscreen: fullscreen),
  );
}

class _AddSupplierView extends StatefulWidget {
  final ViolaAppState state;
  final SupplierStore store;
  final bool fullscreen;
  const _AddSupplierView({required this.state, required this.store, required this.fullscreen});

  @override
  State<_AddSupplierView> createState() => _AddSupplierViewState();
}

class _AddSupplierViewState extends State<_AddSupplierView> {
  final _code = TextEditingController();
  final _name = TextEditingController();
  final _contact = TextEditingController();
  final _phone = TextEditingController();
  final _email = TextEditingController();
  final _address = TextEditingController();
  final _ntn = TextEditingController();
  final _terms = TextEditingController(text: '15');
  final _opening = TextEditingController(text: '0');
  String? _error;
  bool _saving = false;

  @override
  void dispose() {
    for (final c in [_code, _name, _contact, _phone, _email, _address, _ntn, _terms, _opening]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving) return;
    final code = _code.text.trim();
    final name = _name.text.trim();
    if (name.isEmpty) {
      setState(() => _error = 'Enter the supplier name.');
      return;
    }
    if (code.isEmpty) {
      setState(() => _error = 'Enter a short supplier code, for example SUP-DAIRY.');
      return;
    }
    final terms = int.tryParse(_terms.text.trim());
    if (terms == null || terms < 0) {
      setState(() => _error = 'Payment terms must be a number of days, for example 15.');
      return;
    }
    int opening;
    try {
      opening = Money.parse(_opening.text.trim().isEmpty ? '0' : _opening.text).paisa;
    } catch (_) {
      setState(() => _error = 'Opening balance must be a number, for example 45000.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final res = await widget.state.api.post('/api/suppliers', {
        'code': code,
        'name': name,
        'contact_person': _contact.text.trim(),
        'phone': _phone.text.trim(),
        'email': _email.text.trim(),
        'address': _address.text.trim(),
        'ntn': _ntn.text.trim(),
        'payment_terms_days': terms,
        'opening_balance_paisa': opening,
      });
      await widget.store.load();
      final id = toInt((res['supplier'] as Map?)?['id']);
      if (mounted) Navigator.of(context).pop(id == 0 ? null : id);
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = e.toString();
        });
      }
    }
  }

  Widget _field(TextEditingController c, String label,
      {bool autofocus = false, TextInputType? type, String? helper, bool last = false}) {
    return Padding(
      padding: const EdgeInsets.only(bottom: ViolaSpace.s12),
      child: TextField(
        controller: c,
        autofocus: autofocus,
        enabled: !_saving,
        keyboardType: type,
        textInputAction: last ? TextInputAction.done : TextInputAction.next,
        onSubmitted: last ? (_) => _save() : null,
        decoration: InputDecoration(labelText: label, helperText: helper),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return SupplierDialogFrame(
      title: 'Add supplier',
      closeLabel: 'Cancel',
      fullscreen: widget.fullscreen,
      message: _error == null ? null : InlineMessage(_error!, isError: true),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _field(_name, 'Supplier name', autofocus: true),
          _field(_code, 'Supplier code', helper: 'Short and unique. Excel imports use it to find this supplier.'),
          _field(_contact, 'Contact person (optional)'),
          _field(_phone, 'Phone (optional)', type: TextInputType.phone),
          _field(_email, 'Email (optional)', type: TextInputType.emailAddress),
          _field(_address, 'Address (optional)'),
          _field(_ntn, 'NTN (optional)'),
          _field(_terms, 'Payment terms (days)', type: TextInputType.number, helper: 'Invoices become due after this many days.'),
          _field(_opening, 'Opening balance (PKR)',
              type: const TextInputType.numberWithOptions(decimal: true),
              helper: 'What we already owed this supplier before using Voila. Leave 0 if nothing.',
              last: true),
        ],
      ),
      actions: [
        OutlinedButton(onPressed: _saving ? null : () => Navigator.of(context).pop(), child: const Text('Cancel')),
        ElevatedButton.icon(
          onPressed: _saving ? null : _save,
          icon: _saving
              ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: ViolaColors.muted))
              : const Icon(Icons.check_outlined, size: 18),
          label: Text(_saving ? 'Saving supplier' : 'Save supplier'),
        ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Record a supplier invoice by hand
// ---------------------------------------------------------------------------

/// Opens the Record invoice form. Resolves to true when an invoice was saved.
Future<bool?> showRecordInvoiceDialog(
  BuildContext context, {
  required ViolaAppState state,
  required SupplierStore store,
  int? supplierId,
}) {
  return showSupplierDialog<bool>(
    context,
    maxWidth: 680,
    dismissible: false,
    builder: (ctx, fullscreen) => _RecordInvoiceView(
      state: state,
      store: store,
      supplierId: supplierId,
      fullscreen: fullscreen,
    ),
  );
}

class _LineDraft {
  int? ingredientId;
  String? unit;
  final qty = TextEditingController();
  final price = TextEditingController();
  void dispose() {
    qty.dispose();
    price.dispose();
  }
}

class _RecordInvoiceView extends StatefulWidget {
  final ViolaAppState state;
  final SupplierStore store;
  final int? supplierId;
  final bool fullscreen;
  const _RecordInvoiceView({
    required this.state,
    required this.store,
    required this.supplierId,
    required this.fullscreen,
  });

  @override
  State<_RecordInvoiceView> createState() => _RecordInvoiceViewState();
}

class _RecordInvoiceViewState extends State<_RecordInvoiceView> {
  int? _supplierId;
  final _invoiceNo = TextEditingController();
  String _date = todayPkt();
  String? _due;
  bool _receiveNow = true;
  final List<_LineDraft> _lines = [_LineDraft()];
  String? _error;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _supplierId = widget.supplierId;
    widget.store.addListener(_onStore);
    if (widget.store.ingredients.isEmpty) widget.store.loadIngredients();
  }

  @override
  void dispose() {
    widget.store.removeListener(_onStore);
    _invoiceNo.dispose();
    for (final l in _lines) {
      l.dispose();
    }
    super.dispose();
  }

  void _onStore() {
    if (mounted) setState(() {});
  }

  Map<String, dynamic>? _ingredient(int? id) {
    for (final i in widget.store.ingredients) {
      if (toInt(i['id']) == id) return i;
    }
    return null;
  }

  List<String> _unitsFor(Map<String, dynamic>? ing) {
    if (ing == null) return UnitConverter.supportedUnits;
    final cat = UnitConverter.tryParse((ing['base_unit'] ?? '').toString())?.category;
    return UnitConverter.supportedUnits.where((u) => UnitConverter.tryParse(u)?.category == cat).toList();
  }

  void _pickIngredient(_LineDraft line, int? id) {
    setState(() {
      line.ingredientId = id;
      final ing = _ingredient(id);
      final units = _unitsFor(ing);
      final display = UnitConverter.tryParse((ing?['display_unit'] ?? '').toString())?.canonicalCode;
      line.unit = units.contains(display) ? display : (units.isNotEmpty ? units.first : null);
    });
  }

  int _lineTotal(_LineDraft l) {
    try {
      final qty = double.tryParse(l.qty.text.replaceAll(',', '').trim());
      if (qty == null || l.price.text.trim().isEmpty) return 0;
      return (qty * Money.parse(l.price.text).paisa).round();
    } catch (_) {
      return 0;
    }
  }

  int get _total => _lines.fold<int>(0, (s, l) => s + _lineTotal(l));

  Future<void> _save() async {
    if (_saving) return;
    if (_supplierId == null) {
      setState(() => _error = 'Choose the supplier.');
      return;
    }
    if (_invoiceNo.text.trim().isEmpty) {
      setState(() => _error = 'Enter the invoice number printed on the supplier bill.');
      return;
    }
    final payload = <Map<String, dynamic>>[];
    for (var i = 0; i < _lines.length; i++) {
      final l = _lines[i];
      final n = i + 1;
      if (l.ingredientId == null) {
        setState(() => _error = 'Item $n: choose the ingredient.');
        return;
      }
      final qty = double.tryParse(l.qty.text.replaceAll(',', '').trim());
      if (qty == null || qty <= 0) {
        setState(() => _error = 'Item $n: enter a quantity greater than 0.');
        return;
      }
      int paisa;
      try {
        paisa = Money.parse(l.price.text.trim().isEmpty ? 'x' : l.price.text).paisa;
      } catch (_) {
        setState(() => _error = 'Item $n: enter the price per unit as a number.');
        return;
      }
      if (paisa < 0) {
        setState(() => _error = 'Item $n: the price cannot be negative.');
        return;
      }
      payload.add({
        'ingredient_id': l.ingredientId,
        'quantity': qty,
        'unit': l.unit ?? 'pcs',
        'unit_price_paisa': paisa,
      });
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await widget.state.api.post('/api/supplier-invoices', {
        'branch_id': widget.state.activeBranchId,
        'supplier_id': _supplierId,
        'invoice_number': _invoiceNo.text.trim(),
        'invoice_date': _date,
        if (_due != null) 'due_date': _due,
        'receive_stock_now': _receiveNow,
        'lines': payload,
      });
      await widget.store.load();
      if (mounted) Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = e.toString();
        });
      }
    }
  }

  Widget _lineCard(int index) {
    final l = _lines[index];
    final ing = _ingredient(l.ingredientId);
    final units = _unitsFor(ing);
    return Container(
      margin: const EdgeInsets.only(bottom: ViolaSpace.s12),
      padding: const EdgeInsets.all(ViolaSpace.s12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(ViolaRadius.md),
        border: Border.all(color: ViolaColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(child: Text('Item ${index + 1}', style: ViolaType.body14Bold)),
              if (_lines.length > 1)
                TextButton.icon(
                  onPressed: _saving
                      ? null
                      : () => setState(() {
                            _lines.removeAt(index).dispose();
                          }),
                  icon: const Icon(Icons.delete_outline, size: 18),
                  label: const Text('Remove'),
                ),
            ],
          ),
          DropdownButtonFormField<int>(
            key: ValueKey('ing-$index-${l.ingredientId}'),
            initialValue: l.ingredientId,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'Ingredient'),
            items: [
              for (final i in widget.store.ingredients)
                DropdownMenuItem(
                  value: toInt(i['id']),
                  child: Text('${i['name']} (${i['sku']})', overflow: TextOverflow.ellipsis),
                ),
            ],
            onChanged: _saving ? null : (v) => _pickIngredient(l, v),
          ),
          const SizedBox(height: ViolaSpace.s12),
          LayoutBuilder(
            builder: (ctx, c) {
              final narrow = c.maxWidth < 430;
              final qtyField = TextField(
                controller: l.qty,
                enabled: !_saving,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                textInputAction: TextInputAction.next,
                onChanged: (_) => setState(() {}),
                decoration: const InputDecoration(labelText: 'Quantity'),
              );
              final unitField = DropdownButtonFormField<String>(
                key: ValueKey('unit-$index-${l.ingredientId}-${l.unit}'),
                initialValue: units.contains(l.unit) ? l.unit : null,
                decoration: const InputDecoration(labelText: 'Unit'),
                items: [for (final u in units) DropdownMenuItem(value: u, child: Text(u))],
                onChanged: _saving || l.ingredientId == null ? null : (v) => setState(() => l.unit = v),
              );
              final priceField = TextField(
                controller: l.price,
                enabled: !_saving,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                textInputAction: TextInputAction.next,
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(labelText: 'Price per ${l.unit ?? 'unit'} (PKR)'),
              );
              if (narrow) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(flex: 3, child: qtyField),
                        const SizedBox(width: ViolaSpace.s8),
                        Expanded(flex: 2, child: unitField),
                      ],
                    ),
                    const SizedBox(height: ViolaSpace.s12),
                    priceField,
                  ],
                );
              }
              return Row(
                children: [
                  SizedBox(width: 128, child: qtyField),
                  const SizedBox(width: ViolaSpace.s12),
                  SizedBox(width: 112, child: unitField),
                  const SizedBox(width: ViolaSpace.s12),
                  Expanded(child: priceField),
                ],
              );
            },
          ),
          const SizedBox(height: ViolaSpace.s8),
          Align(
            alignment: Alignment.centerRight,
            child: Text('Item total ${formatPkr(_lineTotal(l), showDecimals: _lineTotal(l) % 100 != 0)}', style: ViolaType.amount14()),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final store = widget.store;
    final supplier = store.supplierById(_supplierId);
    Widget lines;
    if (store.ingredientsLoading && store.ingredients.isEmpty) {
      lines = const Padding(padding: EdgeInsets.all(ViolaSpace.s16), child: Center(child: CircularProgressIndicator()));
    } else if (store.ingredientsError != null && store.ingredients.isEmpty) {
      lines = SizedBox(height: 240, child: ErrorRetryPanel(message: store.ingredientsError!, onRetry: store.loadIngredients));
    } else {
      lines = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < _lines.length; i++) _lineCard(i),
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              onPressed: _saving ? null : () => setState(() => _lines.add(_LineDraft())),
              icon: const Icon(Icons.add_outlined, size: 18),
              label: const Text('Add another item'),
            ),
          ),
        ],
      );
    }

    return SupplierDialogFrame(
      title: 'Record invoice',
      subtitle: 'Enter a supplier bill by hand. For many bills at once, use Excel imports.',
      closeLabel: 'Cancel',
      fullscreen: widget.fullscreen,
      message: _error == null ? null : InlineMessage(_error!, isError: true),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          DropdownButtonFormField<int>(
            initialValue: _supplierId,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'Supplier'),
            items: [
              for (final s in store.suppliers)
                DropdownMenuItem(value: toInt(s['id']), child: Text('${s['name']} (${s['code']})', overflow: TextOverflow.ellipsis)),
            ],
            onChanged: _saving ? null : (v) => setState(() => _supplierId = v),
          ),
          const SizedBox(height: ViolaSpace.s12),
          TextField(
            controller: _invoiceNo,
            enabled: !_saving,
            textInputAction: TextInputAction.next,
            decoration: const InputDecoration(labelText: 'Supplier invoice number'),
          ),
          const SizedBox(height: ViolaSpace.s12),
          Wrap(
            spacing: ViolaSpace.s12,
            runSpacing: ViolaSpace.s12,
            children: [
              SizedBox(
                width: 224,
                child: DateField(
                  label: 'Invoice date',
                  value: _date,
                  onPick: () async {
                    final d = await pickDay(context, current: _date, helpText: 'Invoice date');
                    if (d != null) setState(() => _date = d);
                  },
                ),
              ),
              SizedBox(
                width: 224,
                child: DateField(
                  label: 'Due date (optional)',
                  value: _due,
                  emptyText: supplier == null ? 'Supplier terms' : '${toInt(supplier['payment_terms_days'])} days after invoice',
                  onPick: () async {
                    final d = await pickDay(context, current: _due ?? _date, helpText: 'Due date');
                    if (d != null) setState(() => _due = d);
                  },
                  onClear: () => setState(() => _due = null),
                ),
              ),
            ],
          ),
          const SizedBox(height: ViolaSpace.s16),
          const Text('Items on the bill', style: ViolaType.body16Bold),
          const SizedBox(height: ViolaSpace.s8),
          lines,
          const SizedBox(height: ViolaSpace.s8),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: _receiveNow,
            onChanged: _saving ? null : (v) => setState(() => _receiveNow = v),
            title: const Text('Receive stock into inventory now', style: ViolaType.body14Semi),
            subtitle: const Text('Turn off if the goods have not arrived yet.', style: ViolaType.caption12),
          ),
          const Divider(),
          KeyValueRow(label: 'Invoice total', value: formatPkr(_total, showDecimals: _total % 100 != 0), strong: true),
        ],
      ),
      actions: [
        OutlinedButton(onPressed: _saving ? null : () => Navigator.of(context).pop(false), child: const Text('Cancel')),
        ElevatedButton.icon(
          onPressed: _saving ? null : _save,
          icon: _saving
              ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: ViolaColors.muted))
              : const Icon(Icons.check_outlined, size: 18),
          label: Text(_saving ? 'Saving invoice' : 'Save invoice'),
        ),
      ],
    );
  }
}
