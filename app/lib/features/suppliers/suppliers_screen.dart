import 'package:flutter/material.dart';
import 'package:viola_shared/viola_shared.dart';
import '../../core/state/app_state.dart';
import '../../core/theme/viola_theme.dart';
import '../../core/widgets/common_widgets.dart';
import 'imports_view.dart';
import 'invoices_view.dart';
import 'supplier_common.dart';
import 'suppliers_view.dart';

/// Purchasing: Suppliers, Supplier invoices and Excel imports.
///
/// The shell's sidebar (desktop) or the section selector below (phone) chooses [section]:
///  - `suppliers` -> [SuppliersView] (supplier list and ledger)
///  - `invoices`  -> [InvoicesView] (all supplier invoices, filters, payments)
///  - `imports`   -> [ImportsView] (supplier invoice and recipe Excel imports)
///
/// All three stay alive while the user switches between them, so filters, the selected supplier and
/// import progress are kept. Deep links arrive through `state.navRequest` (screen `suppliers`).
class SuppliersScreen extends StatefulWidget {
  final ViolaAppState state;
  final String section;
  final ValueChanged<String> onSection;

  const SuppliersScreen({
    super.key,
    required this.state,
    required this.section,
    required this.onSection,
  });

  @override
  State<SuppliersScreen> createState() => _SuppliersScreenState();
}

class _SuppliersScreenState extends State<SuppliersScreen> {
  static const _sections = ['suppliers', 'invoices', 'imports'];

  late final SupplierStore _store;
  int _lastNavId = 0;

  @override
  void initState() {
    super.initState();
    _store = SupplierStore(widget.state);
    if (widget.state.hasPerm(Permissions.suppliersView)) {
      _store.load();
    } else {
      _store.loading = false;
    }
    widget.state.navRequest.addListener(_onNav);
    WidgetsBinding.instance.addPostFrameCallback((_) => _onNav());
  }

  @override
  void dispose() {
    widget.state.navRequest.removeListener(_onNav);
    _store.dispose();
    super.dispose();
  }

  int? _argInt(dynamic v) => v == null ? null : int.tryParse(v.toString());

  void _onNav() {
    if (!mounted) return;
    final req = widget.state.navRequest.value;
    if (req == null || req.screen != 'suppliers' || req.id == _lastNavId) return;
    _lastNavId = req.id;

    final args = req.args;
    final supplierId = _argInt(args['supplier_id']);
    final invoiceId = _argInt(args['invoice_id']);
    final voucher = (args['voucher_number'] ?? '').toString();
    final filter = args['filter']?.toString();

    final sec = req.section;
    if (sec == 'imports') {
      if (widget.section != 'imports') widget.onSection('imports');
      return;
    }
    String target;
    if (sec == 'suppliers' || sec == 'invoices') {
      target = sec!;
    } else if (voucher.toUpperCase().startsWith('SPV') && supplierId != null) {
      target = 'suppliers';
    } else if (invoiceId != null || voucher.isNotEmpty || filter != null) {
      target = 'invoices';
    } else {
      target = 'suppliers';
    }
    _store.openLink(
      target: target,
      supplierId: supplierId,
      invoiceId: invoiceId,
      voucherNumber: voucher.isEmpty ? null : voucher,
      filter: filter,
    );
    if (widget.section != target) widget.onSection(target);
  }

  @override
  Widget build(BuildContext context) {
    final section = _sections.contains(widget.section) ? widget.section : 'suppliers';
    final phone = isPhoneWidth(context);
    final canView = widget.state.hasPerm(Permissions.suppliersView);

    Widget gated(Widget child) => canView
        ? child
        : const EmptyStatePanel(
            icon: Icons.lock_outline,
            title: 'You cannot open this page',
            message: 'Ask the Owner to give you the See suppliers and ledgers permission.',
          );

    final stack = IndexedStack(
      index: _sections.indexOf(section),
      children: [
        gated(SuppliersView(state: widget.state, store: _store, onSection: widget.onSection)),
        gated(InvoicesView(state: widget.state, store: _store, onSection: widget.onSection)),
        ImportsView(state: widget.state, store: _store, onSection: widget.onSection),
      ],
    );

    final canPost = widget.state.hasPerm(Permissions.purchasesPost) || widget.state.hasPerm(Permissions.recipeManage);
    if (!phone) return stack;
    if (!canView && !canPost) return stack;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(pageGutter(context), ViolaSpace.s12, pageGutter(context), 0),
          child: _PhoneSectionSelector(
            section: section,
            canViewSuppliers: canView,
            canImport: canPost,
            onSection: widget.onSection,
          ),
        ),
        Expanded(child: stack),
      ],
    );
  }
}

class _PhoneSectionSelector extends StatelessWidget {
  final String section;
  final bool canViewSuppliers;
  final bool canImport;
  final ValueChanged<String> onSection;

  const _PhoneSectionSelector({
    required this.section,
    required this.canViewSuppliers,
    required this.canImport,
    required this.onSection,
  });

  @override
  Widget build(BuildContext context) {
    final items = [
      if (canViewSuppliers) ('suppliers', 'Suppliers', Icons.storefront_outlined),
      if (canViewSuppliers) ('invoices', 'Supplier invoices', Icons.receipt_long_outlined),
      if (canImport) ('imports', 'Excel imports', Icons.upload_file_outlined),
    ];
    if (items.length <= 1) return const SizedBox.shrink();
    final current = items.any((i) => i.$1 == section) ? section : items.first.$1;
    return SegmentedButton<String>(
      showSelectedIcon: false,
      style: SegmentedButton.styleFrom(
        minimumSize: const Size(0, 44),
        padding: const EdgeInsets.symmetric(horizontal: ViolaSpace.s8),
        textStyle: ViolaType.caption12Semi,
        selectedBackgroundColor: ViolaColors.primaryTint,
        selectedForegroundColor: ViolaColors.primary,
      ),
      segments: [
        for (final i in items)
          ButtonSegment<String>(
            value: i.$1,
            label: FittedBox(fit: BoxFit.scaleDown, child: Text(i.$2, maxLines: 1)),
          ),
      ],
      selected: {current},
      onSelectionChanged: (s) {
        if (s.first != section) onSection(s.first);
      },
    );
  }
}
