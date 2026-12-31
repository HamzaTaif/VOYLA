import 'package:flutter/material.dart';
import 'package:viola_shared/viola_shared.dart';
import '../../core/format/labels.dart';
import '../../core/state/app_state.dart';
import '../../core/theme/viola_theme.dart';
import '../../core/widgets/common_widgets.dart';
import 'pos_models.dart';

/// Parses what a person typed as rupees ("1,250", "99.50") into paisa. Null when invalid.
int? parsePkr(String input) {
  final cleaned = input.replaceAll(',', '').replaceAll('PKR', '').trim();
  if (cleaned.isEmpty) return null;
  if (!RegExp(r'^\d+(\.\d{1,2})?$').hasMatch(cleaned)) return null;
  try {
    return Money.parse(cleaned).paisa;
  } catch (_) {
    return null;
  }
}

String pkrInput(int paisa) => paisa % 100 == 0 ? (paisa ~/ 100).toString() : (paisa / 100).toStringAsFixed(2);

/// Shared dialog frame: title row, scrollable body, actions pinned at the bottom.
/// Fits 1366x768 and 390x844 without overflow.
class PosDialogShell extends StatelessWidget {
  final String title;
  final Widget? titleTrailing;
  final Widget child;
  final List<Widget> actions;
  final double maxWidth;
  final bool showCloseButton;

  const PosDialogShell({
    super.key,
    required this.title,
    this.titleTrailing,
    required this.child,
    required this.actions,
    this.maxWidth = 480,
    this.showCloseButton = true,
  });

  @override
  Widget build(BuildContext context) {
    final phone = isPhoneWidth(context);
    return Dialog(
      insetPadding: EdgeInsets.symmetric(
        horizontal: phone ? ViolaSpace.s16 : ViolaSpace.s24,
        vertical: phone ? ViolaSpace.s24 : ViolaSpace.s16,
      ),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: maxWidth),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(ViolaSpace.s24, ViolaSpace.s16, ViolaSpace.s8, ViolaSpace.s12),
              child: Row(
                children: [
                  Expanded(child: Text(title, style: ViolaType.title20, maxLines: 2, overflow: TextOverflow.ellipsis)),
                  if (titleTrailing != null) ...[const SizedBox(width: ViolaSpace.s8), titleTrailing!],
                  if (showCloseButton) ...[
                    const SizedBox(width: ViolaSpace.s4),
                    IconButton(
                      tooltip: 'Close',
                      onPressed: () => Navigator.of(context).maybePop(),
                      icon: const Icon(Icons.close_outlined),
                    ),
                  ],
                ],
              ),
            ),
            const Divider(),
            Flexible(
              child: SingleChildScrollView(
                padding: EdgeInsets.all(phone ? ViolaSpace.s16 : ViolaSpace.s24),
                child: child,
              ),
            ),
            const Divider(),
            Padding(
              padding: const EdgeInsets.all(ViolaSpace.s12),
              child: Wrap(
                alignment: WrapAlignment.end,
                spacing: ViolaSpace.s8,
                runSpacing: ViolaSpace.s8,
                children: actions,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Inline error box used inside dialogs. Red only for real failures.
class InlineError extends StatelessWidget {
  final String message;
  const InlineError(this.message, {super.key});

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(ViolaSpace.s12),
      decoration: BoxDecoration(
        color: ViolaColors.dangerBg,
        borderRadius: BorderRadius.circular(ViolaRadius.md),
        border: Border.all(color: ViolaColors.dangerBorder),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.error_outline, size: 20, color: ViolaColors.danger),
          const SizedBox(width: ViolaSpace.s8),
          Expanded(child: Text(message, style: ViolaType.body14Semi.copyWith(color: ViolaColors.danger))),
        ],
      ),
    );
  }
}

/// Selectable option with a 48 px touch target and a visible focus ring.
class OptionChip extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback? onTap;
  const OptionChip({super.key, required this.label, required this.selected, this.onTap});

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: selected,
      label: label,
      child: Material(
        color: selected ? ViolaColors.primaryTint : ViolaColors.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(ViolaRadius.md),
          side: BorderSide(
            color: selected ? ViolaColors.primary : ViolaColors.borderStrong,
            width: selected ? 2 : 1,
          ),
        ),
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(ViolaRadius.md),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48, minWidth: 48),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: ViolaSpace.s16),
              child: Center(
                widthFactor: 1,
                child: Text(
                  label,
                  style: ViolaType.body14Semi.copyWith(color: selected ? ViolaColors.primary : ViolaColors.ink),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Item options (size, extras, kitchen note)
// ---------------------------------------------------------------------------

Future<CartLine?> showItemOptionsDialog(BuildContext context, Map<String, dynamic> item) {
  final variants = (item['variants'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();
  final modifiers = (item['modifiers'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();
  return showDialog<CartLine>(
    context: context,
    builder: (_) => _ItemOptionsDialog(item: item, variants: variants, modifiers: modifiers),
  );
}

class _ItemOptionsDialog extends StatefulWidget {
  final Map<String, dynamic> item;
  final List<Map<String, dynamic>> variants;
  final List<Map<String, dynamic>> modifiers;
  const _ItemOptionsDialog({required this.item, required this.variants, required this.modifiers});

  @override
  State<_ItemOptionsDialog> createState() => _ItemOptionsDialogState();
}

class _ItemOptionsDialogState extends State<_ItemOptionsDialog> {
  late Map<String, dynamic>? _variant;
  final Map<int, Map<String, dynamic>> _mods = {};
  final _notes = TextEditingController();
  final _guest = TextEditingController();

  @override
  void initState() {
    super.initState();
    _variant = widget.variants.where((v) => v['is_default'] == true).firstOrNull ??
        (widget.variants.isNotEmpty ? widget.variants.first : null);
  }

  @override
  void dispose() {
    _notes.dispose();
    _guest.dispose();
    super.dispose();
  }

  int get _unit => toInt(widget.item['base_price_paisa']) + toInt(_variant?['price_delta_paisa']);
  int get _price => _unit + _mods.values.fold<int>(0, (s, m) => s + toInt(m['price_paisa']));

  void _add() {
    final guest = _guest.text.trim();
    Navigator.pop(
      context,
      CartLine(
        menuItemId: toInt(widget.item['id']),
        variantId: _variant == null ? null : toInt(_variant!['id']),
        itemName: widget.item['name'].toString(),
        variantName: _variant?['name']?.toString() ?? '',
        unitPricePaisa: _unit,
        modifiers: _mods.values.toList(),
        notes: _notes.text.trim(),
        guestLabel: guest.isEmpty ? 'Guest 1' : guest,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return PosDialogShell(
      title: widget.item['name'].toString(),
      titleTrailing: Text(formatPkr(_price), style: ViolaType.amount16(color: ViolaColors.primary)),
      actions: [
        OutlinedButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        ElevatedButton.icon(
          autofocus: true,
          onPressed: _add,
          icon: const Icon(Icons.add_outlined, size: 18),
          label: const Text('Add to cart'),
        ),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if ((widget.item['description'] ?? '').toString().trim().isNotEmpty) ...[
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(ViolaSpace.s12),
              decoration: BoxDecoration(
                color: ViolaColors.surfaceSubtle,
                borderRadius: BorderRadius.circular(ViolaRadius.sm),
                border: Border.all(color: ViolaColors.border),
              ),
              child: Text(
                widget.item['description'].toString().trim(),
                style: ViolaType.caption12.copyWith(color: ViolaColors.ink),
              ),
            ),
            const SizedBox(height: ViolaSpace.s12),
          ],
          if (widget.variants.isNotEmpty) ...[
            const Text('Size or option', style: ViolaType.body14Bold),
            const SizedBox(height: ViolaSpace.s8),
            Wrap(
              spacing: ViolaSpace.s8,
              runSpacing: ViolaSpace.s8,
              children: [
                for (final v in widget.variants)
                  OptionChip(
                    label:
                        '${v['name']}  ${formatPkr(toInt(widget.item['base_price_paisa']) + toInt(v['price_delta_paisa']))}',
                    selected: _variant?['id'] == v['id'],
                    onTap: () => setState(() => _variant = v),
                  ),
              ],
            ),
            const SizedBox(height: ViolaSpace.s16),
          ],
          if (widget.modifiers.isNotEmpty) ...[
            const Text('Extras', style: ViolaType.body14Bold),
            const SizedBox(height: ViolaSpace.s4),
            for (final m in widget.modifiers)
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                title: Text(m['name'].toString(), style: ViolaType.body14),
                secondary: Text('+${formatPkr(m['price_paisa'])}', style: ViolaType.amount14(bold: false)),
                value: _mods.containsKey(toInt(m['id'])),
                onChanged: (v) => setState(() {
                  final id = toInt(m['id']);
                  if (v == true) {
                    _mods[id] = m;
                  } else {
                    _mods.remove(id);
                  }
                }),
              ),
            const SizedBox(height: ViolaSpace.s12),
          ],
          TextField(
            controller: _notes,
            textInputAction: TextInputAction.next,
            decoration: const InputDecoration(labelText: 'Kitchen note (optional)', hintText: 'For example: extra hot'),
          ),
          const SizedBox(height: ViolaSpace.s12),
          TextField(
            controller: _guest,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => _add(),
            decoration: const InputDecoration(labelText: 'Guest (for bill split, optional)', hintText: 'Guest 1'),
          ),
        ],
      ),
    );
  }
}

/// Edit the note and guest of a line already in the cart.
Future<bool?> showLineEditDialog(BuildContext context, CartLine line) {
  final notes = TextEditingController(text: line.notes);
  final guest = TextEditingController(text: line.guestLabel);
  return showDialog<bool>(
    context: context,
    builder: (ctx) {
      void save() {
        line.notes = notes.text.trim();
        line.guestLabel = guest.text.trim().isEmpty ? 'Guest 1' : guest.text.trim();
        Navigator.pop(ctx, true);
      }

      return PosDialogShell(
        title: line.displayName,
        actions: [
          OutlinedButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          ElevatedButton(onPressed: save, child: const Text('Save')),
        ],
        child: Column(
          children: [
            TextField(
              controller: notes,
              autofocus: true,
              textInputAction: TextInputAction.next,
              decoration: const InputDecoration(labelText: 'Kitchen note'),
            ),
            const SizedBox(height: ViolaSpace.s12),
            TextField(
              controller: guest,
              textInputAction: TextInputAction.done,
              onSubmitted: (_) => save(),
              decoration: const InputDecoration(labelText: 'Guest (used for splitting the bill)'),
            ),
          ],
        ),
      );
    },
  ).whenComplete(() {
    notes.dispose();
    guest.dispose();
  });
}

// ---------------------------------------------------------------------------
// Order details (type, table, customer, notes, discount)
// ---------------------------------------------------------------------------

Future<bool?> showOrderDetailsDialog(
  BuildContext context, {
  required DraftTicket ticket,
  required List<Map<String, dynamic>> tables,
  required List<Map<String, dynamic>> customers,
  required bool canDiscount,
  required int subtotalPaisa,
}) {
  return showDialog<bool>(
    context: context,
    builder: (_) => _OrderDetailsDialog(
      ticket: ticket,
      tables: tables,
      customers: customers,
      canDiscount: canDiscount,
      subtotalPaisa: subtotalPaisa,
    ),
  );
}

class _OrderDetailsDialog extends StatefulWidget {
  final DraftTicket ticket;
  final List<Map<String, dynamic>> tables;
  final List<Map<String, dynamic>> customers;
  final bool canDiscount;
  final int subtotalPaisa;
  const _OrderDetailsDialog({
    required this.ticket,
    required this.tables,
    required this.customers,
    required this.canDiscount,
    required this.subtotalPaisa,
  });

  @override
  State<_OrderDetailsDialog> createState() => _OrderDetailsDialogState();
}

class _OrderDetailsDialogState extends State<_OrderDetailsDialog> {
  late String _type = widget.ticket.orderType;
  late String _source = widget.ticket.orderSource;
  late int? _tableId = widget.ticket.tableId;
  late int? _customerId = widget.ticket.customerId;
  late final _name = TextEditingController(text: widget.ticket.customerName);
  late final _phone = TextEditingController(text: widget.ticket.customerPhone);
  late final _address = TextEditingController(text: widget.ticket.deliveryAddress);
  late final _notes = TextEditingController(text: widget.ticket.notes);
  late final _promo = TextEditingController(text: widget.ticket.promoCode);
  late final _discount = TextEditingController(
    text: widget.ticket.discountPaisa > 0 ? pkrInput(widget.ticket.discountPaisa) : '',
  );
  late final _reason = TextEditingController(text: widget.ticket.discountReason);
  late final _points = TextEditingController(
    text: widget.ticket.redeemLoyaltyPoints > 0 ? widget.ticket.redeemLoyaltyPoints.toString() : '',
  );
  String? _error;

  @override
  void dispose() {
    for (final c in [_name, _phone, _address, _notes, _promo, _discount, _reason, _points]) {
      c.dispose();
    }
    super.dispose();
  }

  Map<String, dynamic>? get _customer =>
      widget.customers.where((c) => toInt(c['id']) == _customerId).firstOrNull;

  void _apply() {
    int discount = 0;
    if (_discount.text.trim().isNotEmpty) {
      final d = parsePkr(_discount.text);
      if (d == null) {
        setState(() => _error = 'Enter the discount as an amount in rupees, for example 100.');
        return;
      }
      discount = d;
    }
    if (discount > widget.subtotalPaisa && widget.subtotalPaisa > 0) {
      setState(() => _error = 'The discount cannot be more than the bill subtotal (${formatPkr(widget.subtotalPaisa)}).');
      return;
    }
    int points = 0;
    if (_points.text.trim().isNotEmpty) {
      points = int.tryParse(_points.text.trim()) ?? -1;
      final available = toInt(_customer?['loyalty_points']);
      if (points < 0) {
        setState(() => _error = 'Loyalty points must be a whole number.');
        return;
      }
      if (points > available) {
        setState(() => _error = 'This customer has only $available loyalty points.');
        return;
      }
    }
    final t = widget.ticket;
    t.orderType = _type;
    t.orderSource = _source;
    t.tableId = _type == 'dine_in' ? _tableId : null;
    t.tableLabel = widget.tables
            .where((x) => toInt(x['id']) == t.tableId)
            .map((x) => x['table_number'].toString())
            .firstOrNull ??
        '';
    t.customerId = _customerId;
    t.customerName = _name.text.trim();
    t.customerPhone = _phone.text.trim();
    t.deliveryAddress = _type == 'delivery' ? _address.text.trim() : '';
    t.notes = _notes.text.trim();
    t.promoCode = _promo.text.trim().toUpperCase();
    t.discountPaisa = widget.canDiscount ? discount : 0;
    t.discountReason = widget.canDiscount ? _reason.text.trim() : '';
    t.redeemLoyaltyPoints = _customerId == null ? 0 : points;
    Navigator.pop(context, true);
  }

  @override
  Widget build(BuildContext context) {
    return PosDialogShell(
      title: 'Order details',
      actions: [
        OutlinedButton(onPressed: () => Navigator.pop(context, false), child: const Text('Cancel')),
        ElevatedButton(onPressed: _apply, child: const Text('Apply')),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_error != null) ...[InlineError(_error!), const SizedBox(height: ViolaSpace.s12)],
          const Text('Order type', style: ViolaType.body14Bold),
          const SizedBox(height: ViolaSpace.s8),
          Wrap(
            spacing: ViolaSpace.s8,
            runSpacing: ViolaSpace.s8,
            children: [
              for (final e in kOrderTypeLabels.entries)
                OptionChip(label: e.value, selected: _type == e.key, onTap: () => setState(() => _type = e.key)),
            ],
          ),
          const SizedBox(height: ViolaSpace.s16),
          const Text('Taken by', style: ViolaType.body14Bold),
          const SizedBox(height: ViolaSpace.s8),
          Wrap(
            spacing: ViolaSpace.s8,
            runSpacing: ViolaSpace.s8,
            children: [
              for (final e in kOrderSourceLabels.entries)
                OptionChip(label: e.value, selected: _source == e.key, onTap: () => setState(() => _source = e.key)),
            ],
          ),
          if (_type == 'dine_in') ...[
            const SizedBox(height: ViolaSpace.s16),
            DropdownButtonFormField<int?>(
              initialValue: _tableId,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Table'),
              items: [
                const DropdownMenuItem<int?>(value: null, child: Text('No table yet')),
                for (final t in widget.tables)
                  DropdownMenuItem<int?>(
                    value: toInt(t['id']),
                    child: Text('Table ${t['table_number']} - ${prettyCode(t['status'])}'),
                  ),
              ],
              onChanged: (v) => setState(() => _tableId = v),
            ),
          ],
          const SizedBox(height: ViolaSpace.s16),
          DropdownButtonFormField<int?>(
            initialValue: _customerId,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'Saved customer (for loyalty points)'),
            items: [
              const DropdownMenuItem<int?>(value: null, child: Text('Walk-in guest')),
              for (final c in widget.customers)
                DropdownMenuItem<int?>(
                  value: toInt(c['id']),
                  child: Text('${c['full_name']} (${c['loyalty_points']} pts)', overflow: TextOverflow.ellipsis),
                ),
            ],
            onChanged: (v) => setState(() {
              final prev = _customer;
              final prevName = (prev?['full_name'] ?? '').toString().trim();
              final prevPhone = (prev?['phone'] ?? '').toString().trim();
              _customerId = v;
              _points.clear();
              final c = _customer;
              if (c != null) {
                if (_name.text.trim().isEmpty || _name.text.trim() == prevName) {
                  _name.text = c['full_name'].toString();
                }
                if (_phone.text.trim().isEmpty || _phone.text.trim() == prevPhone) {
                  _phone.text = (c['phone'] ?? '').toString();
                }
              } else {
                if (_name.text.trim() == prevName) _name.clear();
                if (_phone.text.trim() == prevPhone) _phone.clear();
              }
            }),
          ),
          const SizedBox(height: ViolaSpace.s12),
          TextField(
            controller: _name,
            textInputAction: TextInputAction.next,
            decoration: const InputDecoration(labelText: 'Customer name (optional)'),
          ),
          const SizedBox(height: ViolaSpace.s12),
          TextField(
            controller: _phone,
            keyboardType: TextInputType.phone,
            textInputAction: TextInputAction.next,
            decoration: const InputDecoration(labelText: 'Customer phone (optional)'),
          ),
          if (_type == 'delivery') ...[
            const SizedBox(height: ViolaSpace.s12),
            TextField(
              controller: _address,
              textInputAction: TextInputAction.next,
              decoration: const InputDecoration(labelText: 'Delivery address'),
            ),
          ],
          const SizedBox(height: ViolaSpace.s12),
          TextField(
            controller: _notes,
            maxLines: 2,
            decoration: const InputDecoration(labelText: 'Order notes (optional)'),
          ),
          const SizedBox(height: ViolaSpace.s12),
          TextField(
            controller: _promo,
            textCapitalization: TextCapitalization.characters,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => _apply(),
            decoration: const InputDecoration(labelText: 'Promo code (optional)', hintText: 'WELCOME10'),
          ),
          if (widget.canDiscount) ...[
            const SizedBox(height: ViolaSpace.s16),
            const Text('Discount', style: ViolaType.body14Bold),
            const SizedBox(height: ViolaSpace.s8),
            TextField(
              controller: _discount,
              keyboardType: const TextInputType.numberWithOptions(decimal: true),
              textInputAction: TextInputAction.next,
              decoration: const InputDecoration(labelText: 'Discount amount (PKR)', prefixText: 'PKR '),
            ),
            const SizedBox(height: ViolaSpace.s12),
            TextField(
              controller: _reason,
              textInputAction: TextInputAction.next,
              decoration: const InputDecoration(labelText: 'Reason for discount'),
            ),
          ],
          if (_customerId != null && toInt(_customer?['loyalty_points']) > 0) ...[
            const SizedBox(height: ViolaSpace.s12),
            TextField(
              controller: _points,
              keyboardType: TextInputType.number,
              textInputAction: TextInputAction.done,
              onSubmitted: (_) => _apply(),
              decoration: InputDecoration(
                labelText: 'Redeem loyalty points (1 point = PKR 1)',
                helperText: '${_customer?['loyalty_points']} points available',
              ),
            ),
          ],
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Payment
// ---------------------------------------------------------------------------

/// What a finished payment attempt produced.
class PayOutcome {
  final Map<String, dynamic>? checkout;
  final bool savedOffline;
  const PayOutcome({this.checkout, this.savedOffline = false});
}

typedef PaySubmit = Future<PayOutcome> Function(List<Map<String, dynamic>> payments);

const _payMethods = ['cash', 'card', 'sadapay', 'jazzcash', 'easypaisa', 'bank_transfer'];
const _secondMethods = ['card', 'sadapay', 'jazzcash', 'easypaisa', 'bank_transfer'];

/// Takes payment. The dialog stays open while the request runs; if it fails the
/// cart is untouched and the error is shown here with a Retry button.
class PaymentDialog extends StatefulWidget {
  final int totalPaisa;
  final String summary;
  final PaySubmit onSubmit;

  const PaymentDialog({super.key, required this.totalPaisa, required this.summary, required this.onSubmit});

  @override
  State<PaymentDialog> createState() => _PaymentDialogState();
}

class _PaymentDialogState extends State<PaymentDialog> {
  String _method = 'cash';
  bool _split = false;
  String _second = 'card';
  late final _tendered = TextEditingController(text: pkrInput(widget.totalPaisa));
  late final _cashPart = TextEditingController(text: pkrInput(((widget.totalPaisa ~/ 100) ~/ 2) * 100));
  final _ref = TextEditingController();
  final _tenderedFocus = FocusNode();
  String? _formError;
  String? _submitError;
  bool _submitting = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _tenderedFocus.requestFocus();
      _tendered.selection = TextSelection(baseOffset: 0, extentOffset: _tendered.text.length);
    });
  }

  @override
  void dispose() {
    _tendered.dispose();
    _cashPart.dispose();
    _ref.dispose();
    _tenderedFocus.dispose();
    super.dispose();
  }

  int get _tenderedPaisa => parsePkr(_tendered.text) ?? 0;

  List<int> get _quickAmounts {
    final t = widget.totalPaisa;
    int roundUp(int step) => ((t + step - 1) ~/ step) * step;
    final set = <int>{
      t,
      if (t < 1000000) roundUp(10000),
      if (t < 2000000) roundUp(50000),
      roundUp(100000),
      if (t >= 100000) roundUp(500000),
      if (t >= 500000) roundUp(1000000),
      if (t >= 5000000) roundUp(5000000),
      if (t >= 10000000) roundUp(10000000),
    };
    return set.where((v) => v >= t).toList()..sort();
  }

  List<Map<String, dynamic>>? _buildPayments() {
    final total = widget.totalPaisa;
    if (_split) {
      final cash = parsePkr(_cashPart.text);
      if (cash == null || cash <= 0 || cash >= total) {
        setState(() => _formError = 'Enter a cash amount above 0 and below ${formatPkr(total)}. The rest goes to ${PaymentMethod.fromCode(_second).label}.');
        return null;
      }
      return [
        {'payment_method': 'cash', 'amount_paisa': cash, 'tendered_paisa': cash},
        {'payment_method': _second, 'amount_paisa': total - cash, 'reference_no': _ref.text.trim()},
      ];
    }
    if (_method == 'cash') {
      final t = parsePkr(_tendered.text);
      if (t == null) {
        setState(() => _formError = 'Enter the cash received in rupees.');
        return null;
      }
      if (t < total) {
        setState(() => _formError = 'Cash received (${formatPkr(t)}) is less than the total ${formatPkr(total)}.');
        return null;
      }
      return [
        {'payment_method': 'cash', 'amount_paisa': total, 'tendered_paisa': t, 'reference_no': ''},
      ];
    }
    return [
      {'payment_method': _method, 'amount_paisa': total, 'tendered_paisa': total, 'reference_no': _ref.text.trim()},
    ];
  }

  Future<void> _confirm() async {
    if (_submitting) return;
    setState(() {
      _formError = null;
      _submitError = null;
    });
    final payments = _buildPayments();
    if (payments == null) return;
    setState(() => _submitting = true);
    try {
      final outcome = await widget.onSubmit(payments);
      if (mounted) Navigator.pop(context, outcome);
    } catch (e) {
      if (mounted) {
        setState(() {
          _submitting = false;
          _submitError = friendlyError(e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final total = widget.totalPaisa;
    final change = _method == 'cash' && !_split && _tenderedPaisa > total ? _tenderedPaisa - total : 0;
    final retry = _submitError != null;

    return PopScope(
      canPop: !_submitting,
      child: PosDialogShell(
        title: 'Take payment',
        titleTrailing: Text(formatPkr(total), style: ViolaType.amount24(color: ViolaColors.primary)),
        actions: [
          OutlinedButton(
            onPressed: _submitting ? null : () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          ElevatedButton.icon(
            onPressed: _submitting ? null : _confirm,
            icon: _submitting
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                : Icon(retry ? Icons.refresh_outlined : Icons.check_circle_outline, size: 18),
            label: Text(_submitting
                ? 'Saving sale'
                : retry
                    ? 'Retry payment'
                    : 'Confirm payment'),
          ),
        ],
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(widget.summary, style: ViolaType.body14.copyWith(color: ViolaColors.muted)),
            const SizedBox(height: ViolaSpace.s12),
            if (_submitError != null) ...[
              InlineError('Payment was not completed. The cart is unchanged, nothing was charged twice. $_submitError'),
              const SizedBox(height: ViolaSpace.s12),
            ],
            if (_formError != null) ...[InlineError(_formError!), const SizedBox(height: ViolaSpace.s12)],
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Split between cash and another method', style: ViolaType.body14Semi),
              value: _split,
              onChanged: _submitting
                  ? null
                  : (v) => setState(() {
                        _split = v;
                        _formError = null;
                      }),
            ),
            const SizedBox(height: ViolaSpace.s8),
            if (!_split) ...[
              Wrap(
                spacing: ViolaSpace.s8,
                runSpacing: ViolaSpace.s8,
                children: [
                  for (final m in _payMethods)
                    OptionChip(
                      label: PaymentMethod.fromCode(m).label,
                      selected: _method == m,
                      onTap: _submitting
                          ? null
                          : () => setState(() {
                                _method = m;
                                _formError = null;
                              }),
                    ),
                ],
              ),
              const SizedBox(height: ViolaSpace.s16),
              if (_method == 'cash') ...[
                TextField(
                  controller: _tendered,
                  focusNode: _tenderedFocus,
                  enabled: !_submitting,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  textInputAction: TextInputAction.done,
                  onChanged: (_) => setState(() => _formError = null),
                  onSubmitted: (_) => _confirm(),
                  decoration: const InputDecoration(labelText: 'Cash received', prefixText: 'PKR '),
                ),
                const SizedBox(height: ViolaSpace.s8),
                Wrap(
                  spacing: ViolaSpace.s8,
                  runSpacing: ViolaSpace.s8,
                  children: [
                    for (final a in _quickAmounts)
                      OutlinedButton(
                        onPressed: _submitting
                            ? null
                            : () => setState(() {
                                  _tendered.text = pkrInput(a);
                                  _formError = null;
                                }),
                        child: Text(a == total ? 'Exact ${formatPkr(a)}' : formatPkr(a)),
                      ),
                  ],
                ),
                const SizedBox(height: ViolaSpace.s12),
                Container(
                  padding: const EdgeInsets.all(ViolaSpace.s12),
                  decoration: BoxDecoration(
                    color: ViolaColors.surfaceSubtle,
                    borderRadius: BorderRadius.circular(ViolaRadius.md),
                    border: Border.all(color: ViolaColors.border),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text('Change to give back', style: ViolaType.body14Semi),
                      Text(formatPkr(change), style: ViolaType.amount16()),
                    ],
                  ),
                ),
              ] else
                TextField(
                  controller: _ref,
                  focusNode: _tenderedFocus,
                  enabled: !_submitting,
                  textInputAction: TextInputAction.done,
                  onSubmitted: (_) => _confirm(),
                  decoration: const InputDecoration(labelText: 'Terminal or wallet reference (optional)'),
                ),
            ] else ...[
              TextField(
                controller: _cashPart,
                focusNode: _tenderedFocus,
                enabled: !_submitting,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                textInputAction: TextInputAction.next,
                onChanged: (_) => setState(() => _formError = null),
                decoration: const InputDecoration(labelText: 'Cash portion', prefixText: 'PKR '),
              ),
              const SizedBox(height: ViolaSpace.s12),
              const Text('Remainder paid by', style: ViolaType.body14Bold),
              const SizedBox(height: ViolaSpace.s8),
              Wrap(
                spacing: ViolaSpace.s8,
                runSpacing: ViolaSpace.s8,
                children: [
                  for (final m in _secondMethods)
                    OptionChip(
                      label: PaymentMethod.fromCode(m).label,
                      selected: _second == m,
                      onTap: _submitting ? null : () => setState(() => _second = m),
                    ),
                ],
              ),
              const SizedBox(height: ViolaSpace.s12),
              TextField(
                controller: _ref,
                enabled: !_submitting,
                textInputAction: TextInputAction.done,
                onSubmitted: (_) => _confirm(),
                decoration: const InputDecoration(labelText: 'Terminal or wallet reference (optional)'),
              ),
              Builder(builder: (_) {
                final cash = parsePkr(_cashPart.text) ?? 0;
                final rest = (total - cash).clamp(0, total);
                return Padding(
                  padding: const EdgeInsets.only(top: ViolaSpace.s12),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text('${PaymentMethod.fromCode(_second).label} portion', style: ViolaType.body14Semi),
                      Text(formatPkr(rest), style: ViolaType.amount16()),
                    ],
                  ),
                );
              }),
            ],
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Void / refund with manager approval
// ---------------------------------------------------------------------------

/// Returns true if the void or refund was processed.
Future<bool?> showRefundDialog(BuildContext context, ViolaAppState state, Map<String, dynamic> order) {
  return showDialog<bool>(
    context: context,
    builder: (_) => _RefundDialog(state: state, order: order),
  );
}

class _RefundDialog extends StatefulWidget {
  final ViolaAppState state;
  final Map<String, dynamic> order;
  const _RefundDialog({required this.state, required this.order});

  @override
  State<_RefundDialog> createState() => _RefundDialogState();
}

class _RefundDialogState extends State<_RefundDialog> {
  late String _type = _paid ? 'full' : 'void';
  String _paymentMethod = 'cash';
  bool _restock = false;
  bool _obscurePin = true;
  final _reason = TextEditingController();
  final _pin = TextEditingController();
  final _manager = TextEditingController();
  final _amount = TextEditingController();
  String? _error;
  bool _busy = false;

  bool get _paid => ['completed', 'partially_refunded'].contains(widget.order['status']);
  bool get _needsApproval =>
      !widget.state.hasPerm(Permissions.managerApprove) &&
      !widget.state.hasPerm(_type == 'void' ? Permissions.posVoidOrder : Permissions.posRefund);

  @override
  void dispose() {
    _reason.dispose();
    _pin.dispose();
    _manager.dispose();
    _amount.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_reason.text.trim().isEmpty) {
      setState(() => _error = 'Enter a reason. It is kept for the audit trail and the KPRA credit note.');
      return;
    }
    if (_needsApproval && _pin.text.trim().isEmpty) {
      setState(() => _error = 'A manager must enter their approval PIN.');
      return;
    }
    int? amount;
    if (_type == 'partial') {
      amount = parsePkr(_amount.text);
      if (amount == null || amount <= 0) {
        setState(() => _error = 'Enter the refund amount before tax, in rupees.');
        return;
      }
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.state.api.post('/api/orders/${widget.order['id']}/refund', {
        'refund_type': _type,
        'reason': _reason.text.trim(),
        'restock_inventory': _restock,
        'payment_method': _paymentMethod,
        if (amount != null) 'amount_paisa': amount,
        if (_pin.text.trim().isNotEmpty) 'manager_pin': _pin.text.trim(),
        if (_manager.text.trim().isNotEmpty) 'manager_username': _manager.text.trim(),
      });
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = friendlyError(e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final label = _type == 'void' ? 'Confirm void' : 'Confirm refund';
    return PopScope(
      canPop: !_busy,
      child: PosDialogShell(
        title: 'Void or refund ${widget.order['order_number']}',
        showCloseButton: !_busy,
        actions: [
          OutlinedButton(onPressed: _busy ? null : () => Navigator.pop(context, false), child: const Text('Cancel')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: ViolaColors.danger, foregroundColor: Colors.white),
            onPressed: _busy ? null : _submit,
            child: _busy
                ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                : Text(label),
          ),
        ],
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              padding: const EdgeInsets.all(ViolaSpace.s12),
              decoration: BoxDecoration(
                color: ViolaColors.surfaceSubtle,
                borderRadius: BorderRadius.circular(ViolaRadius.md),
                border: Border.all(color: ViolaColors.border),
              ),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(
                    child: Text(
                      'Bill ${widget.order['order_number']} • ${prettyCode(widget.order['status'])}',
                      style: ViolaType.body14Semi,
                    ),
                  ),
                  Text(formatPkr(widget.order['total_paisa']), style: ViolaType.amount16()),
                ],
              ),
            ),
            const SizedBox(height: ViolaSpace.s12),
            if (_error != null) ...[InlineError(_error!), const SizedBox(height: ViolaSpace.s12)],
            Wrap(
              spacing: ViolaSpace.s8,
              runSpacing: ViolaSpace.s8,
              children: [
                if (_paid) ...[
                  OptionChip(label: 'Full refund', selected: _type == 'full', onTap: () => setState(() => _type = 'full')),
                  OptionChip(label: 'Partial refund', selected: _type == 'partial', onTap: () => setState(() => _type = 'partial')),
                ],
                OptionChip(label: 'Void bill', selected: _type == 'void', onTap: () => setState(() => _type = 'void')),
              ],
            ),
            if (_paid) ...[
              const SizedBox(height: ViolaSpace.s8),
              Text(
                _type == 'void'
                    ? 'Voids the full paid bill and issues a KPRA credit note.'
                    : 'Issues a KPRA credit note for the refunded amount.',
                style: ViolaType.caption12,
              ),
              if (_type != 'void') ...[
                const SizedBox(height: ViolaSpace.s12),
                DropdownButtonFormField<String>(
                  initialValue: _paymentMethod,
                  decoration: const InputDecoration(labelText: 'Refund method'),
                  items: const [
                    DropdownMenuItem(value: 'cash', child: Text('Cash')),
                    DropdownMenuItem(value: 'card', child: Text('Credit / Debit Card')),
                    DropdownMenuItem(value: 'sadapay', child: Text('SadaPay')),
                    DropdownMenuItem(value: 'jazzcash', child: Text('JazzCash')),
                    DropdownMenuItem(value: 'easypaisa', child: Text('EasyPaisa')),
                    DropdownMenuItem(value: 'bank_transfer', child: Text('Bank Transfer')),
                  ],
                  onChanged: _busy ? null : (v) => setState(() => _paymentMethod = v ?? 'cash'),
                ),
              ],
            ],
            const SizedBox(height: ViolaSpace.s16),
            if (_type == 'partial') ...[
              TextField(
                controller: _amount,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                textInputAction: TextInputAction.next,
                decoration: InputDecoration(
                  labelText: 'Refund amount before tax',
                  prefixText: 'PKR ',
                  helperText: widget.order['subtotal_paisa'] != null
                      ? 'Bill subtotal before tax: ${formatPkr(widget.order['subtotal_paisa'])}'
                      : null,
                ),
              ),
              const SizedBox(height: ViolaSpace.s12),
            ],
            TextField(
              controller: _reason,
              autofocus: true,
              textInputAction: TextInputAction.next,
              decoration: const InputDecoration(labelText: 'Reason (required)'),
            ),
            const SizedBox(height: ViolaSpace.s8),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              title: const Text('Return items to stock', style: ViolaType.body14Semi),
              subtitle: const Text(
                'Leave off for prepared food and drinks so wasted items do not return to stock.',
                style: ViolaType.caption12,
              ),
              value: _restock,
              onChanged: _busy ? null : (v) => setState(() => _restock = v ?? false),
            ),
            if (_needsApproval) ...[
              const SizedBox(height: ViolaSpace.s8),
              const Text('Manager approval', style: ViolaType.body14Bold),
              const SizedBox(height: ViolaSpace.s8),
              TextField(
                controller: _manager,
                textInputAction: TextInputAction.next,
                decoration: const InputDecoration(labelText: 'Manager username (optional)'),
              ),
              const SizedBox(height: ViolaSpace.s12),
              TextField(
                controller: _pin,
                obscureText: _obscurePin,
                keyboardType: TextInputType.number,
                textInputAction: TextInputAction.done,
                onSubmitted: (_) => _submit(),
                decoration: InputDecoration(
                  labelText: 'Manager approval PIN',
                  suffixIcon: IconButton(
                    tooltip: _obscurePin ? 'Show PIN' : 'Hide PIN',
                    onPressed: () => setState(() => _obscurePin = !_obscurePin),
                    icon: Icon(_obscurePin ? Icons.visibility_outlined : Icons.visibility_off_outlined),
                  ),
                ),
              ),
            ] else ...[
              const SizedBox(height: ViolaSpace.s4),
              Text(
                'You are signed in as ${prettyCode(widget.state.currentUser?['role'])}, so this is approved under your account.',
                style: ViolaType.caption12,
              ),
            ],
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Split bill preview (by guest, by guest label, by items)
// ---------------------------------------------------------------------------

Future<void> showSplitBillDialog(BuildContext context, ViolaAppState state, Map<String, dynamic> order) {
  return showDialog<void>(
    context: context,
    builder: (_) => _SplitDialog(state: state, order: order),
  );
}

class _SplitDialog extends StatefulWidget {
  final ViolaAppState state;
  final Map<String, dynamic> order;
  const _SplitDialog({required this.state, required this.order});

  @override
  State<_SplitDialog> createState() => _SplitDialogState();
}

class _SplitDialogState extends State<_SplitDialog> {
  String _mode = 'by_guest_even';
  late int _guests = toInt(widget.order['guest_count'], 2).clamp(2, 12);
  List<Map<String, dynamic>> _items = [];
  final Set<int> _second = {};
  Map<String, dynamic>? _preview;
  bool _loading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _init();
  }

  Future<void> _init() async {
    try {
      final res = await widget.state.api.get('/api/orders/${widget.order['id']}');
      _items = ((res['order'] as Map<String, dynamic>)['items'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();
    } catch (_) {
      // Items are only needed for the by-item mode; the other modes still work.
    }
    await _refresh();
  }

  Future<void> _refresh() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final body = <String, dynamic>{'mode': _mode, 'guest_count': _guests};
      if (_mode == 'by_items') {
        final first = _items.map((i) => toInt(i['id'])).where((id) => !_second.contains(id)).toList();
        body['item_groups'] = [first, _second.toList()];
      }
      _preview = await widget.state.api.post('/api/orders/${widget.order['id']}/split-preview', body);
    } catch (e) {
      _error = e.toString();
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final splits = (_preview?['splits'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();
    return PosDialogShell(
      title: 'Split bill ${widget.order['order_number']}',
      actions: [ElevatedButton(onPressed: () => Navigator.pop(context), child: const Text('Close'))],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: ViolaSpace.s8,
            runSpacing: ViolaSpace.s8,
            children: [
              OptionChip(
                label: 'Even by guests',
                selected: _mode == 'by_guest_even',
                onTap: () {
                  setState(() => _mode = 'by_guest_even');
                  _refresh();
                },
              ),
              OptionChip(
                label: 'By guest name',
                selected: _mode == 'by_guest_label',
                onTap: () {
                  setState(() => _mode = 'by_guest_label');
                  _refresh();
                },
              ),
              OptionChip(
                label: 'By items',
                selected: _mode == 'by_items',
                onTap: () {
                  setState(() => _mode = 'by_items');
                  _refresh();
                },
              ),
            ],
          ),
          const SizedBox(height: ViolaSpace.s16),
          if (_mode == 'by_guest_even')
            Row(
              children: [
                const Expanded(child: Text('Number of guests', style: ViolaType.body14Semi)),
                IconButton(
                  tooltip: 'Fewer guests',
                  icon: const Icon(Icons.remove_circle_outline),
                  onPressed: _guests > 2
                      ? () {
                          setState(() => _guests--);
                          _refresh();
                        }
                      : null,
                ),
                SizedBox(width: 32, child: Text('$_guests', textAlign: TextAlign.center, style: ViolaType.amount16())),
                IconButton(
                  tooltip: 'More guests',
                  icon: const Icon(Icons.add_circle_outline),
                  onPressed: _guests < 12
                      ? () {
                          setState(() => _guests++);
                          _refresh();
                        }
                      : null,
                ),
              ],
            ),
          if (_mode == 'by_guest_label')
            Text('Items are grouped by the guest name set on each cart line.', style: ViolaType.body14.copyWith(color: ViolaColors.muted)),
          if (_mode == 'by_items') ...[
            Text('Tick the items that go on the second bill.', style: ViolaType.body14.copyWith(color: ViolaColors.muted)),
            for (final it in _items)
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                title: Text('${it['quantity']} x ${it['item_name']}', style: ViolaType.body14),
                secondary: Text(formatPkr(it['line_total_paisa']), style: ViolaType.amount14(bold: false)),
                value: _second.contains(toInt(it['id'])),
                onChanged: (v) {
                  setState(() {
                    if (v == true) {
                      _second.add(toInt(it['id']));
                    } else {
                      _second.remove(toInt(it['id']));
                    }
                  });
                  _refresh();
                },
              ),
          ],
          const Divider(height: ViolaSpace.s32),
          if (_loading)
            const Center(child: Padding(padding: EdgeInsets.all(ViolaSpace.s16), child: CircularProgressIndicator()))
          else if (_error != null) ...[
            InlineError(_error!),
            const SizedBox(height: ViolaSpace.s8),
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton.icon(
                onPressed: _refresh,
                icon: const Icon(Icons.refresh_outlined, size: 18),
                label: const Text('Retry'),
              ),
            ),
          ] else ...[
            for (final s in splits)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: ViolaSpace.s4),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(s['label'].toString(), style: ViolaType.body14Semi),
                    Text(formatPkr(s['amount_paisa']), style: ViolaType.amount16()),
                  ],
                ),
              ),
            const Divider(),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                const Text('Bill total', style: ViolaType.body14Bold),
                Text(formatPkr(_preview?['total_paisa']), style: ViolaType.amount16(color: ViolaColors.primary)),
              ],
            ),
            const SizedBox(height: ViolaSpace.s8),
            Text(
              'This is a preview. Take payment for the whole bill; use "Split between cash and another method" if guests pay differently.',
              style: ViolaType.caption12,
            ),
          ],
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// Cashier shifts
// ---------------------------------------------------------------------------

Future<bool> showOpenShiftDialog(BuildContext context, ViolaAppState state) async {
  final ok = await showDialog<bool>(context: context, builder: (_) => _OpenShiftDialog(state: state));
  return ok == true;
}

class _OpenShiftDialog extends StatefulWidget {
  final ViolaAppState state;
  const _OpenShiftDialog({required this.state});
  @override
  State<_OpenShiftDialog> createState() => _OpenShiftDialogState();
}

class _OpenShiftDialogState extends State<_OpenShiftDialog> {
  final _float = TextEditingController(text: '5000');
  String? _error;
  bool _busy = false;

  @override
  void dispose() {
    _float.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final amount = parsePkr(_float.text);
    if (amount == null) {
      setState(() => _error = 'Enter the starting cash in rupees.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.state.api.post('/api/shifts/open', {
        'branch_id': widget.state.activeBranchId,
        'register_id': widget.state.activeRegisterId,
        'opening_cash_paisa': amount,
      });
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = friendlyError(e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return PosDialogShell(
      title: 'Open cash shift',
      maxWidth: 420,
      actions: [
        OutlinedButton(onPressed: _busy ? null : () => Navigator.pop(context, false), child: const Text('Cancel')),
        ElevatedButton(onPressed: _busy ? null : _submit, child: Text(_error != null ? 'Retry' : 'Open shift')),
      ],
      child: Column(
        children: [
          if (_error != null) ...[InlineError(_error!), const SizedBox(height: ViolaSpace.s12)],
          TextField(
            controller: _float,
            autofocus: true,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => _submit(),
            decoration: const InputDecoration(labelText: 'Starting cash in drawer', prefixText: 'PKR '),
          ),
        ],
      ),
    );
  }
}

Future<bool> showCashMovementDialog(BuildContext context, ViolaAppState state, int shiftId) async {
  final ok = await showDialog<bool>(context: context, builder: (_) => _CashMovementDialog(state: state, shiftId: shiftId));
  return ok == true;
}

class _CashMovementDialog extends StatefulWidget {
  final ViolaAppState state;
  final int shiftId;
  const _CashMovementDialog({required this.state, required this.shiftId});
  @override
  State<_CashMovementDialog> createState() => _CashMovementDialogState();
}

class _CashMovementDialogState extends State<_CashMovementDialog> {
  String _type = 'cash_out';
  final _amount = TextEditingController();
  final _reason = TextEditingController();
  String? _error;
  bool _busy = false;

  @override
  void dispose() {
    _amount.dispose();
    _reason.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final amount = parsePkr(_amount.text);
    if (amount == null || amount <= 0) {
      setState(() => _error = 'Enter an amount in rupees.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.state.api.post('/api/shifts/${widget.shiftId}/cash-movement', {
        'movement_type': _type,
        'amount_paisa': amount,
        'reason': _reason.text.trim().isEmpty ? 'Drawer adjustment' : _reason.text.trim(),
      });
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = friendlyError(e);
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return PosDialogShell(
      title: 'Cash in or out',
      maxWidth: 420,
      actions: [
        OutlinedButton(onPressed: _busy ? null : () => Navigator.pop(context, false), child: const Text('Cancel')),
        ElevatedButton(onPressed: _busy ? null : _submit, child: Text(_error != null ? 'Retry' : 'Save')),
      ],
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_error != null) ...[InlineError(_error!), const SizedBox(height: ViolaSpace.s12)],
          Wrap(
            spacing: ViolaSpace.s8,
            runSpacing: ViolaSpace.s8,
            children: [
              OptionChip(label: 'Cash out (drop or payout)', selected: _type == 'cash_out', onTap: () => setState(() => _type = 'cash_out')),
              OptionChip(label: 'Cash in (added to drawer)', selected: _type == 'cash_in', onTap: () => setState(() => _type = 'cash_in')),
            ],
          ),
          const SizedBox(height: ViolaSpace.s16),
          TextField(
            controller: _amount,
            autofocus: true,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            textInputAction: TextInputAction.next,
            decoration: const InputDecoration(labelText: 'Amount', prefixText: 'PKR '),
          ),
          const SizedBox(height: ViolaSpace.s12),
          TextField(
            controller: _reason,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => _submit(),
            decoration: const InputDecoration(labelText: 'Reason (optional)', hintText: 'e.g. Safe drop or supplier payout'),
          ),
          const SizedBox(height: ViolaSpace.s8),
          Wrap(
            spacing: ViolaSpace.s8,
            runSpacing: ViolaSpace.s8,
            children: [
              for (final preset in const ['Safe drop', 'Supplier payout', 'Drawer float'])
                ActionChip(
                  label: Text(preset),
                  onPressed: _busy ? null : () => setState(() => _reason.text = preset),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

Future<bool> showCloseShiftDialog(BuildContext context, ViolaAppState state, int shiftId) async {
  final ok = await showDialog<bool>(context: context, builder: (_) => _CloseShiftDialog(state: state, shiftId: shiftId));
  return ok == true;
}

class _CloseShiftDialog extends StatefulWidget {
  final ViolaAppState state;
  final int shiftId;
  const _CloseShiftDialog({required this.state, required this.shiftId});
  @override
  State<_CloseShiftDialog> createState() => _CloseShiftDialogState();
}

class _CloseShiftDialogState extends State<_CloseShiftDialog> {
  Map<String, dynamic>? _shift;
  final _counted = TextEditingController();
  bool _loading = true;
  bool _busy = false;
  String? _loadError;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _counted.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _loadError = null;
    });
    try {
      final res = await widget.state.api.get('/api/shifts/${widget.shiftId}');
      _shift = res['shift'] as Map<String, dynamic>;
    } catch (e) {
      _loadError = friendlyError(e);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _submit() async {
    final counted = parsePkr(_counted.text);
    if (counted == null) {
      setState(() => _error = 'Enter the cash you counted, in rupees.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.state.api.post('/api/shifts/${widget.shiftId}/close', {'counted_cash_paisa': counted});
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = friendlyError(e);
        });
      }
    }
  }

  Widget _row(String label, String value, {bool strong = false}) => Padding(
        padding: const EdgeInsets.symmetric(vertical: ViolaSpace.s4),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Flexible(child: Text(label, style: strong ? ViolaType.body14Bold : ViolaType.body14.copyWith(color: ViolaColors.muted))),
            const SizedBox(width: ViolaSpace.s8),
            Text(value, style: ViolaType.amount14(bold: strong)),
          ],
        ),
      );

  @override
  Widget build(BuildContext context) {
    final s = _shift;
    final byMethod = (s?['sales_by_payment_method'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();
    final counted = parsePkr(_counted.text);
    return PosDialogShell(
      title: 'Close cash shift',
      maxWidth: 440,
      showCloseButton: !_busy,
      actions: [
        OutlinedButton(onPressed: _busy ? null : () => Navigator.pop(context, false), child: const Text('Cancel')),
        ElevatedButton(
          onPressed: _busy || s == null ? null : _submit,
          child: Text(_error != null ? 'Retry close' : 'Close shift'),
        ),
      ],
      child: _loading
          ? const Center(child: Padding(padding: EdgeInsets.all(ViolaSpace.s16), child: CircularProgressIndicator()))
          : _loadError != null
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    InlineError(_loadError!),
                    const SizedBox(height: ViolaSpace.s12),
                    OutlinedButton.icon(
                      onPressed: _load,
                      icon: const Icon(Icons.refresh_outlined, size: 18),
                      label: const Text('Retry'),
                    ),
                  ],
                )
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (_error != null) ...[InlineError(_error!), const SizedBox(height: ViolaSpace.s12)],
                    _row('Starting cash', formatPkr(s!['opening_cash_paisa'])),
                    _row('Cash sales', formatPkr(s['cash_sales_paisa'])),
                    _row('Cash in', formatPkr(s['cash_in_paisa'])),
                    _row('Cash out', formatPkr(s['cash_out_paisa'])),
                    const Divider(),
                    _row('Expected in drawer', formatPkr(s['expected_cash_paisa']), strong: true),
                    if (byMethod.isNotEmpty) ...[
                      const SizedBox(height: ViolaSpace.s12),
                      const Text('Sales by payment method', style: ViolaType.body14Bold),
                      for (final m in byMethod) _row(prettyCode(m['payment_method']), formatPkr(m['total_paisa'])),
                    ],
                    const SizedBox(height: ViolaSpace.s16),
                    TextField(
                      controller: _counted,
                      autofocus: true,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      textInputAction: TextInputAction.done,
                      onChanged: (_) => setState(() {}),
                      onSubmitted: (_) => _submit(),
                      decoration: const InputDecoration(
                        labelText: 'Cash counted in drawer',
                        hintText: 'Count physical cash and enter amount',
                        prefixText: 'PKR ',
                      ),
                    ),
                    if (counted != null) ...[
                      const SizedBox(height: ViolaSpace.s8),
                      Builder(builder: (_) {
                        final diff = counted - toInt(s['expected_cash_paisa']);
                        return Text(
                          diff == 0
                              ? 'Matches the expected amount.'
                              : diff > 0
                                  ? 'Over by ${formatPkr(diff)}.'
                                  : 'Short by ${formatPkr(-diff)}.',
                          style: ViolaType.body14Semi.copyWith(color: diff == 0 ? ViolaColors.success : ViolaColors.warning),
                        );
                      }),
                    ],
                  ],
                ),
    );
  }
}
