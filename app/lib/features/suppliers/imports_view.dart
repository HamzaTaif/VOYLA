import 'dart:convert';
import 'dart:io' show File;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:viola_shared/viola_shared.dart';
import '../../core/state/app_state.dart';
import '../../core/theme/viola_theme.dart';
import '../../core/widgets/common_widgets.dart';
import 'supplier_common.dart';

enum ImportKind { invoices, recipes }

// ---------------------------------------------------------------------------
// Section: Excel imports
// ---------------------------------------------------------------------------

/// Section "Excel imports": two guided three-step flows (supplier invoices, recipes).
/// Step 1 Choose file, Step 2 Review (nothing saved yet), Step 3 Confirm (saved).
class ImportsView extends StatefulWidget {
  final ViolaAppState state;
  final SupplierStore store;
  final ValueChanged<String> onSection;

  const ImportsView({super.key, required this.state, required this.store, required this.onSection});

  @override
  State<ImportsView> createState() => _ImportsViewState();
}

class _ImportsViewState extends State<ImportsView> {
  final _invoiceKey = GlobalKey<ImportFlowPanelState>();
  final _recipeKey = GlobalKey<ImportFlowPanelState>();
  ImportKind? _kind;

  bool get _canInvoices => widget.state.hasPerm(Permissions.purchasesPost);
  bool get _canRecipes => widget.state.hasPerm(Permissions.recipeManage);

  ImportKind? get _active {
    if (_kind != null && ((_kind == ImportKind.invoices && _canInvoices) || (_kind == ImportKind.recipes && _canRecipes))) {
      return _kind;
    }
    if (_canInvoices) return ImportKind.invoices;
    if (_canRecipes) return ImportKind.recipes;
    return null;
  }

  GlobalKey<ImportFlowPanelState>? get _activeKey {
    switch (_active) {
      case ImportKind.invoices:
        return _invoiceKey;
      case ImportKind.recipes:
        return _recipeKey;
      case null:
        return null;
    }
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final gutter = pageGutter(context);
    final active = _active;
    final panel = _activeKey?.currentState;
    final atStart = panel == null || (panel.step == 1 && !panel.busy);

    final header = PageHeader(
      title: 'Excel imports',
      subtitle: 'Bring in supplier bills or recipes from a spreadsheet. You review everything before anything is saved.',
      primaryAction: active == null || !atStart
          ? null
          : ElevatedButton.icon(
              onPressed: () => _activeKey?.currentState?.pickFile(),
              icon: const Icon(Icons.upload_file_outlined, size: 18),
              label: const Text('Import file'),
            ),
    );

    if (active == null) {
      return Padding(
        padding: EdgeInsets.all(gutter),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            header,
            const Expanded(
              child: EmptyStatePanel(
                icon: Icons.lock_outline,
                title: 'You cannot import files',
                message: 'Ask the Owner to give you the Enter invoices and imports or Edit recipes permission.',
              ),
            ),
          ],
        ),
      );
    }

    return ListView(
      padding: EdgeInsets.all(gutter),
      children: [
        header,
        const SizedBox(height: ViolaSpace.s16),
        if (_canInvoices && _canRecipes) ...[
          const Text('What are you importing?', style: ViolaType.body14Semi),
          const SizedBox(height: ViolaSpace.s8),
          Wrap(
            spacing: ViolaSpace.s8,
            runSpacing: ViolaSpace.s8,
            children: [
              ChoiceChip(
                label: const Text('Supplier invoices'),
                selected: active == ImportKind.invoices,
                onSelected: (_) => setState(() => _kind = ImportKind.invoices),
              ),
              ChoiceChip(
                label: const Text('Recipes'),
                selected: active == ImportKind.recipes,
                onSelected: (_) => setState(() => _kind = ImportKind.recipes),
              ),
            ],
          ),
          const SizedBox(height: ViolaSpace.s16),
        ],
        if (_canInvoices)
          Visibility(
            visible: active == ImportKind.invoices,
            maintainState: true,
            child: ImportFlowPanel(
              key: _invoiceKey,
              kind: ImportKind.invoices,
              state: widget.state,
              store: widget.store,
              onSection: widget.onSection,
              onChanged: _changed,
            ),
          ),
        if (_canRecipes)
          Visibility(
            visible: active == ImportKind.recipes,
            maintainState: true,
            child: ImportFlowPanel(
              key: _recipeKey,
              kind: ImportKind.recipes,
              state: widget.state,
              store: widget.store,
              onSection: widget.onSection,
              onChanged: _changed,
            ),
          ),
      ],
    );
  }
}

// ---------------------------------------------------------------------------
// Review model
// ---------------------------------------------------------------------------

class _ReadyRow {
  final int row;
  final String a;
  final String b;
  final String c;
  const _ReadyRow(this.row, this.a, this.b, this.c);
}

class _IssueRow {
  final int row;
  final String kind; // duplicate | error | held
  final String summary;
  final List<String> reasons;
  const _IssueRow(this.row, this.kind, this.summary, this.reasons);
}

class _Review {
  final List<_ReadyRow> ready;
  final List<_IssueRow> issues;
  final List<Map<String, dynamic>> units;
  final int duplicateRows;
  final int errorRows;
  final int duplicateUnits;
  final int replaceUnits;
  final int totalPaisa;
  final List<String> unitLines;

  const _Review({
    required this.ready,
    required this.issues,
    required this.units,
    required this.duplicateRows,
    required this.errorRows,
    required this.duplicateUnits,
    required this.replaceUnits,
    required this.totalPaisa,
    required this.unitLines,
  });

  bool get clean => issues.isEmpty;
  bool get canImport => units.isNotEmpty;
}

class _ImportResult {
  final int saved;
  final int replaced;
  final int duplicateRows;
  final int errorRows;
  final List<String> failures;
  const _ImportResult({
    required this.saved,
    required this.replaced,
    required this.duplicateRows,
    required this.errorRows,
    required this.failures,
  });
}

class _TemplateField {
  final String key;
  final String label;
  final bool required;
  final List<String> aliases;
  const _TemplateField(this.key, this.label, this.required, this.aliases);
}

// These are the header names the backend accepts (see ExcelService.previewSupplierInvoiceExcel).
const _invoiceFields = [
  _TemplateField('supplier_code', 'Supplier code', true, ['supplier', 'vendor', 'vendor_code']),
  _TemplateField('invoice_number', 'Invoice number', true, ['invoice_no', 'bill_no', 'bill #', 'inv_no']),
  _TemplateField('invoice_date', 'Invoice date', false, ['date', 'bill_date']),
  _TemplateField('ingredient_sku', 'Ingredient SKU', true, ['ingredient', 'item_sku', 'item', 'sku', 'product']),
  _TemplateField('quantity', 'Quantity', true, ['qty', 'amount_qty']),
  _TemplateField('unit', 'Unit', true, ['uom', 'units']),
  _TemplateField('unit_price_pkr', 'Unit price (PKR)', true, ['unit_price', 'rate', 'price', 'rate_pkr']),
  _TemplateField('notes', 'Notes', false, ['remarks', 'memo']),
];

const _recipeColumns = ['menu_item_sku', 'variant_name', 'ingredient_sku', 'quantity', 'unit', 'notes'];

// ---------------------------------------------------------------------------
// One flow
// ---------------------------------------------------------------------------

class ImportFlowPanel extends StatefulWidget {
  final ImportKind kind;
  final ViolaAppState state;
  final SupplierStore store;
  final ValueChanged<String> onSection;
  final VoidCallback onChanged;

  const ImportFlowPanel({
    super.key,
    required this.kind,
    required this.state,
    required this.store,
    required this.onSection,
    required this.onChanged,
  });

  @override
  State<ImportFlowPanel> createState() => ImportFlowPanelState();
}

class ImportFlowPanelState extends State<ImportFlowPanel> {
  static const _readyPreviewRows = 20;
  static const _issueCap = 200;

  int step = 1;
  bool busy = false;

  String? _fileName;
  String? _b64;
  _Review? _review;
  _ImportResult? _result;

  String _busyText = '';
  String? _failureTitle;
  String? _failureMessage;
  VoidCallback? _failureRetry;
  String _failureRetryLabel = 'Retry';

  // Invoice column matching
  List<String> _headers = [];
  final Map<String, String?> _mapSel = {};
  Map<String, String> _columnMap = {};
  bool _showMapping = false;

  // Recipe column check
  List<String> _recipeMissing = [];

  bool _receiveNow = true;
  String? _templateNote;
  bool _templateNoteIsError = false;
  bool _templateBusy = false;

  bool get _isInvoices => widget.kind == ImportKind.invoices;
  ViolaAppState get state => widget.state;

  void _set(VoidCallback fn) {
    if (!mounted) return;
    setState(fn);
    widget.onChanged();
  }

  void _clearFailure() {
    _failureTitle = null;
    _failureMessage = null;
    _failureRetry = null;
  }

  void _resetAll() {
    step = 1;
    busy = false;
    _fileName = null;
    _b64 = null;
    _review = null;
    _result = null;
    _headers = [];
    _mapSel.clear();
    _columnMap = {};
    _showMapping = false;
    _recipeMissing = [];
    _clearFailure();
  }

  // -------------------------------------------------------------------------
  // Step 1: choose file
  // -------------------------------------------------------------------------

  Future<void> pickFile() async {
    if (busy) return;
    FilePickerResult? res;
    try {
      res = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['xlsx'],
        withData: true,
      );
    } catch (e) {
      _set(() {
        _failureTitle = 'Could not open the file picker';
        _failureMessage = e.toString();
        _failureRetry = pickFile;
        _failureRetryLabel = 'Try again';
      });
      return;
    }
    if (res == null) return;
    final Uint8List? bytes = res.files.single.bytes;
    if (bytes == null) {
      _set(() {
        _failureTitle = 'Could not read that file';
        _failureMessage = 'Choose an Excel file (.xlsx) and try again.';
        _failureRetry = pickFile;
        _failureRetryLabel = 'Choose file';
      });
      return;
    }
    _set(() {
      _resetAll();
      _fileName = res!.files.single.name;
      _b64 = base64Encode(bytes);
    });
    await _runPreview();
  }

  /// Back to step 1 of the same flow, straight into the file picker.
  Future<void> uploadCorrected() async {
    _set(() {
      step = 1;
        _review = null;
      _showMapping = false;
      _recipeMissing = [];
      _clearFailure();
    });
    await pickFile();
  }

  Future<void> _downloadTemplate() async {
    final type = _isInvoices ? 'supplier_invoice' : 'recipes';
    final fileName = _isInvoices ? 'viola_cafe_supplier_invoice_template.xlsx' : 'viola_cafe_recipes_template.xlsx';
    setState(() {
      _templateBusy = true;
      _templateNote = null;
    });
    try {
      final bytes = await state.api.getBytes('/api/templates/$type');
      final path = await FilePicker.platform.saveFile(
        dialogTitle: 'Save the Excel template',
        fileName: fileName,
        bytes: bytes,
        type: FileType.custom,
        allowedExtensions: ['xlsx'],
      );
      String? note;
      if (kIsWeb) {
        note = 'Template downloaded as $fileName. Check your browser downloads.';
      } else if (path != null) {
        // Desktop pickers return the chosen path; make sure the bytes are really there.
        final f = File(path);
        if (!await f.exists() || await f.length() == 0) await f.writeAsBytes(bytes);
        note = 'Template saved to $path';
      }
      if (!mounted) return;
      setState(() {
        _templateNote = note;
        _templateNoteIsError = false;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _templateNote = 'Could not save the template: $e';
          _templateNoteIsError = true;
        });
      }
    } finally {
      if (mounted) setState(() => _templateBusy = false);
    }
  }

  // -------------------------------------------------------------------------
  // Preview (reads the file on the server, saves nothing)
  // -------------------------------------------------------------------------

  Future<void> _runPreview() async {
    if (_b64 == null) return;
    _set(() {
      busy = true;
      _busyText = 'Reading your file. Nothing is saved yet.';
      _clearFailure();
    });
    try {
      if (_isInvoices) {
        final prev = await state.api.post('/api/supplier-invoices/import/preview', {
          'file_base64': _b64,
          if (_columnMap.isNotEmpty) 'column_map': _columnMap,
        });
        _headers = (prev['detected_headers'] as List? ?? []).map((e) => e.toString()).where((h) => h.isNotEmpty).toSet().toList();
        _prepareMapping();
        final missing = _invoiceFields.where((f) => f.required && _mapSel[f.key] == null).toList();
        _review = _buildInvoiceReview(prev);
        _set(() {
          busy = false;
          if (missing.isNotEmpty) {
            _showMapping = true;
            step = 1;
          } else {
            _showMapping = false;
            step = 2;
          }
        });
      } else {
        final prev = await state.api.post('/api/recipes/import/preview', {'file_base64': _b64});
        final rows = (prev['rows'] as List? ?? []).cast<Map<String, dynamic>>();
        final missing = <String>[];
        if (rows.isNotEmpty) {
          if (rows.every((r) => (r['menu_item_name'] ?? '').toString().isEmpty)) missing.add('menu_item_sku');
          if (rows.every((r) => (r['ingredient_name'] ?? '').toString().isEmpty)) missing.add('ingredient_sku');
          if (rows.every((r) => r['quantity'] == null)) missing.add('quantity');
          if (rows.every((r) => (r['unit'] ?? '').toString().isEmpty)) missing.add('unit');
        }
        Map<String, int> existing = {};
        if (missing.isEmpty) existing = await _existingRecipes();
        _recipeMissing = missing;
        _review = missing.isEmpty ? _buildRecipeReview(prev, existing) : null;
        _set(() {
          busy = false;
          step = missing.isEmpty ? 2 : 1;
        });
      }
    } catch (e) {
      _set(() {
        busy = false;
        _failureTitle = 'Could not read this file';
        _failureMessage = e.toString();
        _failureRetry = _runPreview;
        _failureRetryLabel = 'Retry';
      });
    }
  }

  /// Current recipes keyed by menu item and size, so the review can say which ones get replaced.
  Future<Map<String, int>> _existingRecipes() async {
    try {
      final res = await state.api.get('/api/recipes');
      final out = <String, int>{};
      for (final r in (res['recipes'] as List? ?? []).cast<Map<String, dynamic>>()) {
        out['${r['menu_item_id']}::${r['variant_id'] ?? 0}'] = (r['ingredients'] as List? ?? []).length;
      }
      return out;
    } catch (_) {
      return {};
    }
  }

  String? _detect(_TemplateField f) {
    final lower = {for (final h in _headers) h.toLowerCase(): h};
    for (final name in [f.key, ...f.aliases]) {
      final hit = lower[name.toLowerCase()];
      if (hit != null) return hit;
    }
    return null;
  }

  void _prepareMapping() {
    for (final f in _invoiceFields) {
      final chosen = _columnMap[f.key];
      if (chosen != null && _headers.contains(chosen)) {
        _mapSel[f.key] = chosen;
      } else if (_mapSel[f.key] == null || !_headers.contains(_mapSel[f.key])) {
        _mapSel[f.key] = _detect(f);
      }
    }
  }

  Future<void> _continueWithMapping() async {
    _columnMap = {
      for (final f in _invoiceFields)
        if (_mapSel[f.key] != null) f.key: _mapSel[f.key]!,
    };
    await _runPreview();
  }

  // -------------------------------------------------------------------------
  // Review building
  // -------------------------------------------------------------------------

  _Review _buildInvoiceReview(Map<String, dynamic> prev) {
    final rows = (prev['rows'] as List? ?? []).cast<Map<String, dynamic>>();
    String keyOf(Map<String, dynamic> r) =>
        '${r['supplier_id']}::${(r['invoice_number'] ?? '').toString().toLowerCase()}';
    List<String> errs(Map<String, dynamic> r) => (r['errors'] as List? ?? []).map((e) => e.toString()).toList();

    final blocked = <String>{};
    final dupKeys = <String>{};
    for (final r in rows) {
      if (errs(r).isNotEmpty || r['supplier_id'] == null) {
        blocked.add(keyOf(r));
        if (r['is_duplicate'] == true) dupKeys.add(keyOf(r));
      }
    }

    final ready = <_ReadyRow>[];
    final issues = <_IssueRow>[];
    var dupRows = 0;
    var errRows = 0;
    var total = 0;
    for (final r in rows) {
      final row = toInt(r['row']);
      final summary = '${r['supplier_name']} · Invoice ${r['invoice_number']} · ${r['ingredient_name']}';
      if (r['is_duplicate'] == true) {
        dupRows++;
        issues.add(_IssueRow(row, 'duplicate', summary, errs(r)));
      } else if (errs(r).isNotEmpty) {
        errRows++;
        issues.add(_IssueRow(row, 'error', summary, errs(r)));
      } else if (blocked.contains(keyOf(r))) {
        errRows++;
        issues.add(_IssueRow(row, 'held', summary, ['Another row of invoice ${r['invoice_number']} has a problem, so the whole invoice is held back.']));
      } else {
        total += toInt(r['line_total_paisa']);
        ready.add(_ReadyRow(
          row,
          '${r['supplier_name']} · Invoice ${r['invoice_number']}',
          '${r['ingredient_name']} · ${fmtQty(r['quantity'])} ${r['unit']}',
          formatPkr(r['line_total_paisa']),
        ));
      }
    }
    final units = (prev['invoices_to_post'] as List? ?? [])
        .cast<Map<String, dynamic>>()
        .where((u) => !blocked.contains('${u['supplier_id']}::${(u['invoice_number'] ?? '').toString().toLowerCase()}'))
        .toList();
    return _Review(
      ready: ready,
      issues: issues,
      units: units,
      duplicateRows: dupRows,
      errorRows: errRows,
      duplicateUnits: dupKeys.length,
      replaceUnits: 0,
      totalPaisa: total,
      unitLines: [
        for (final u in units) '${u['supplier_name']} · Invoice ${u['invoice_number']} · ${(u['lines'] as List).length} items · ${formatPkr(u['total_paisa'])}',
      ],
    );
  }

  _Review _buildRecipeReview(Map<String, dynamic> prev, Map<String, int> existing) {
    final rows = (prev['rows'] as List? ?? []).cast<Map<String, dynamic>>();
    List<String> errs(Map<String, dynamic> r) => (r['errors'] as List? ?? []).map((e) => e.toString()).toList();
    String keyOf(Map<String, dynamic> r) {
      if (r['menu_item_id'] == null) return 'unknown-menu';
      final v = (r['variant_name'] ?? '').toString();
      if (v.isNotEmpty && r['variant_id'] == null) return '${r['menu_item_id']}::bad:$v';
      return '${r['menu_item_id']}::${r['variant_id'] ?? 0}';
    }

    final blocked = <String>{};
    for (final r in rows) {
      if (errs(r).isNotEmpty) blocked.add(keyOf(r));
    }
    String label(Map<String, dynamic> r) {
      final v = (r['variant_name'] ?? '').toString();
      return v.isEmpty ? '${r['menu_item_name']}' : '${r['menu_item_name']} ($v)';
    }

    final ready = <_ReadyRow>[];
    final issues = <_IssueRow>[];
    for (final r in rows) {
      final row = toInt(r['row']);
      final summary = '${label(r)} · ${r['ingredient_name']}';
      if (errs(r).isNotEmpty) {
        issues.add(_IssueRow(row, 'error', summary, errs(r)));
      } else if (blocked.contains(keyOf(r))) {
        issues.add(_IssueRow(row, 'held', summary, ['Another ingredient of ${label(r)} has a problem, so this whole recipe is held back.']));
      } else {
        ready.add(_ReadyRow(row, label(r), '${r['ingredient_name']}', '${fmtQty(r['quantity'])} ${r['unit']}'));
      }
    }
    final units = (prev['recipes_preview'] as List? ?? [])
        .cast<Map<String, dynamic>>()
        .where((g) => !blocked.contains('${g['menu_item_id']}::${g['variant_id'] ?? 0}'))
        .toList();
    var replace = 0;
    final lines = <String>[];
    for (final g in units) {
      final key = '${g['menu_item_id']}::${g['variant_id'] ?? 0}';
      final name = (g['variant_name'] ?? '').toString().isEmpty ? '${g['menu_item_name']}' : '${g['menu_item_name']} (${g['variant_name']})';
      final n = (g['ingredients'] as List).length;
      final old = existing[key];
      if (old != null) replace++;
      lines.add('$name · $n ingredients · ${old != null ? 'replaces the current recipe ($old ingredients)' : 'new recipe'}');
    }
    return _Review(
      ready: ready,
      issues: issues,
      units: units,
      duplicateRows: 0,
      errorRows: issues.length,
      duplicateUnits: 0,
      replaceUnits: replace,
      totalPaisa: 0,
      unitLines: lines,
    );
  }

  // -------------------------------------------------------------------------
  // Step 2 -> 3: confirm (the only place anything is saved)
  // -------------------------------------------------------------------------

  Future<void> _confirm() async {
    final r = _review;
    if (r == null || !r.canImport || busy) return;
    _set(() {
      busy = true;
      _busyText = _isInvoices
          ? 'Saving ${r.units.length} ${r.units.length == 1 ? 'invoice' : 'invoices'}. Please wait.'
          : 'Saving ${r.units.length} ${r.units.length == 1 ? 'recipe' : 'recipes'}. Please wait.';
      _clearFailure();
    });
    try {
      var saved = 0;
      final failures = <String>[];
      if (_isInvoices) {
        if (r.clean) {
          final res = await state.api.post('/api/supplier-invoices/import/commit', {
            'file_base64': _b64,
            'branch_id': state.activeBranchId,
            'receive_stock_now': _receiveNow,
            if (_columnMap.isNotEmpty) 'column_map': _columnMap,
          });
          saved = toInt(res['posted_count']);
        } else {
          for (final u in r.units) {
            try {
              await state.api.post('/api/supplier-invoices', {
                'branch_id': state.activeBranchId,
                'supplier_id': u['supplier_id'],
                'invoice_number': u['invoice_number'],
                'invoice_date': u['invoice_date'],
                'notes': (u['notes'] ?? '').toString().isEmpty ? 'Imported from Excel' : u['notes'],
                'receive_stock_now': _receiveNow,
                'lines': u['lines'],
              });
              saved++;
            } catch (e) {
              failures.add('Invoice ${u['invoice_number']}: $e');
            }
          }
        }
        await widget.store.load();
      } else {
        if (r.clean) {
          final res = await state.api.post('/api/recipes/import/commit', {'file_base64': _b64});
          saved = toInt(res['saved_recipes_count']);
        } else {
          for (final g in r.units) {
            try {
              await state.api.post('/api/recipes', {
                'menu_item_id': g['menu_item_id'],
                'variant_id': g['variant_id'],
                'notes': (g['notes'] ?? '').toString().isEmpty ? 'Imported from Excel' : g['notes'],
                'ingredients': g['ingredients'],
              });
              saved++;
            } catch (e) {
              failures.add('${g['menu_item_name']}: $e');
            }
          }
        }
      }
      _set(() {
        busy = false;
        _result = _ImportResult(
          saved: saved,
          replaced: r.replaceUnits,
          duplicateRows: r.duplicateRows,
          errorRows: r.errorRows,
          failures: failures,
        );
        step = 3;
      });
    } catch (e) {
      _set(() {
        busy = false;
        _failureTitle = 'The import could not be completed';
        _failureMessage =
            '$e\n\nSome records may already have been saved. Check the file again to see what is still left to import.';
        _failureRetry = _runPreview;
        _failureRetryLabel = 'Check the file again';
      });
    }
  }

  void _openNext() {
    if (_isInvoices) {
      widget.store.openLink(target: 'invoices');
      widget.onSection('invoices');
    } else {
      state.openScreen('inventory', section: 'recipes');
    }
  }

  // -------------------------------------------------------------------------
  // Build
  // -------------------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final labels = const ['Choose file', 'Review', 'Confirm'];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _StepIndicator(current: step, labels: labels),
        const SizedBox(height: ViolaSpace.s16),
        if (busy) ...[
          const LinearProgressIndicator(minHeight: 4, color: ViolaColors.primary),
          const SizedBox(height: ViolaSpace.s8),
          Text(_busyText, style: ViolaType.body14Semi),
          const SizedBox(height: ViolaSpace.s16),
        ],
        if (_failureMessage != null && !busy) ...[
          _FlowErrorPanel(
            title: _failureTitle ?? 'Something went wrong',
            message: _failureMessage!,
            retryLabel: _failureRetryLabel,
            onRetry: _failureRetry,
            onChooseAnother: step == 3 ? null : uploadCorrected,
          ),
          const SizedBox(height: ViolaSpace.s16),
        ],
        if (step == 1) ..._stepChoose(),
        if (step == 2 && _review != null) ..._stepReview(_review!),
        if (step == 3 && _result != null) ..._stepDone(_result!),
      ],
    );
  }

  // ---- Step 1 --------------------------------------------------------------

  List<Widget> _stepChoose() {
    final expected = _isInvoices ? _invoiceFields.map((f) => f.key).toList() : _recipeColumns;
    return [
      ViolaPanel(
        title: _isInvoices ? 'Choose the supplier invoice spreadsheet' : 'Choose the recipe spreadsheet',
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              _isInvoices
                  ? 'Use the template, or a spreadsheet from your supplier and match its columns. One row per item bought. Rows that share a supplier and invoice number become one invoice.'
                  : 'One row per ingredient. Rows that share a menu item and size become one recipe. Importing replaces the current recipe of that menu item and size.',
              style: ViolaType.body14,
            ),
            const SizedBox(height: ViolaSpace.s12),
            Text('Columns in the template (row 1 of the sheet):', style: ViolaType.body14Semi.copyWith(color: ViolaColors.muted)),
            const SizedBox(height: ViolaSpace.s4),
            Text(expected.join(', '), style: ViolaType.body14),
            const SizedBox(height: ViolaSpace.s4),
            Text('Row 1 is the header, so your first data row is Excel row 2.', style: ViolaType.caption12),
            const SizedBox(height: ViolaSpace.s16),
            Wrap(
              spacing: ViolaSpace.s8,
              runSpacing: ViolaSpace.s8,
              children: [
                OutlinedButton.icon(
                  onPressed: busy ? null : pickFile,
                  icon: const Icon(Icons.folder_open_outlined, size: 18),
                  label: Text(_fileName == null ? 'Choose file' : 'Choose a different file'),
                ),
                OutlinedButton.icon(
                  onPressed: _templateBusy ? null : _downloadTemplate,
                  icon: _templateBusy
                      ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
                      : const Icon(Icons.download_outlined, size: 18),
                  label: const Text('Download template'),
                ),
              ],
            ),
            if (_fileName != null) ...[
              const SizedBox(height: ViolaSpace.s12),
              Row(
                children: [
                  const Icon(Icons.description_outlined, size: 20, color: ViolaColors.muted),
                  const SizedBox(width: ViolaSpace.s8),
                  Expanded(child: Text('Chosen file: $_fileName', style: ViolaType.body14Semi)),
                ],
              ),
            ] else ...[
              const SizedBox(height: ViolaSpace.s12),
              const Text('Select your spreadsheet above, or download a sample template to fill in.', style: ViolaType.body14),
            ],
            if (_templateNote != null) ...[
              const SizedBox(height: ViolaSpace.s12),
              InlineMessage(_templateNote!, isError: _templateNoteIsError),
            ],
          ],
        ),
      ),
      if (_isInvoices && _showMapping) ...[const SizedBox(height: ViolaSpace.s16), _mappingPanel()],
      if (!_isInvoices && _recipeMissing.isNotEmpty) ...[const SizedBox(height: ViolaSpace.s16), _recipeColumnPanel()],
    ];
  }

  Widget _mappingPanel() {
    final missing = _invoiceFields.where((f) => f.required && _mapSel[f.key] == null).toList();
    return ViolaPanel(
      title: 'Match your columns',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            missing.isEmpty
                ? 'All required columns were found. Change a match only if it is wrong.'
                : 'Some column names in your file do not match the template. Choose which column of your file holds each value.',
            style: ViolaType.body14,
          ),
          const SizedBox(height: ViolaSpace.s8),
          Text('Columns found in row 1 of your file: ${_headers.isEmpty ? 'none' : _headers.join(', ')}', style: ViolaType.body14.copyWith(color: ViolaColors.muted)),
          const SizedBox(height: ViolaSpace.s16),
          Wrap(
            spacing: ViolaSpace.s12,
            runSpacing: ViolaSpace.s16,
            children: [
              for (final f in _invoiceFields)
                SizedBox(
                  width: 288,
                  child: DropdownButtonFormField<String>(
                    key: ValueKey('map-${f.key}-${_mapSel[f.key]}'),
                    initialValue: !f.required && _mapSel[f.key] == null ? '' : _mapSel[f.key],
                    isExpanded: true,
                    decoration: InputDecoration(
                      labelText: f.required ? f.label : '${f.label} (optional)',
                      helperText: 'Template header: ${f.key}',
                      errorText: f.required && _mapSel[f.key] == null ? 'Choose a column' : null,
                    ),
                    items: [
                      if (!f.required) const DropdownMenuItem<String>(value: '', child: Text('Not in my file')),
                      for (final h in _headers) DropdownMenuItem<String>(value: h, child: Text(h, overflow: TextOverflow.ellipsis)),
                    ],
                    onChanged: busy
                        ? null
                        : (v) => setState(() {
                              _mapSel[f.key] = (v == null || v.isEmpty) ? null : v;
                            }),
                  ),
                ),
            ],
          ),
          const SizedBox(height: ViolaSpace.s16),
          Wrap(
            spacing: ViolaSpace.s8,
            runSpacing: ViolaSpace.s8,
            children: [
              ElevatedButton.icon(
                onPressed: busy || missing.isNotEmpty ? null : _continueWithMapping,
                icon: const Icon(Icons.arrow_forward_outlined, size: 18),
                label: const Text('Continue to review'),
              ),
              OutlinedButton.icon(
                onPressed: busy ? null : uploadCorrected,
                icon: const Icon(Icons.upload_file_outlined, size: 18),
                label: const Text('Upload corrected file'),
              ),
            ],
          ),
          if (missing.isNotEmpty) ...[
            const SizedBox(height: ViolaSpace.s8),
            Text(
              'Choose a column for: ${missing.map((f) => f.label).join(', ')}.',
              style: ViolaType.caption12Semi,
            ),
          ],
        ],
      ),
    );
  }

  Widget _recipeColumnPanel() {
    return ViolaPanel(
      title: 'These columns could not be read',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'The recipe import cannot match custom column names, so the header names in row 1 must match the template. These columns were missing or empty in every row of your file:',
            style: ViolaType.body14,
          ),
          const SizedBox(height: ViolaSpace.s12),
          for (final m in _recipeMissing)
            Padding(
              padding: const EdgeInsets.only(bottom: ViolaSpace.s4),
              child: Text('Expected column: $m', style: ViolaType.body14Semi.copyWith(color: ViolaColors.danger)),
            ),
          const SizedBox(height: ViolaSpace.s8),
          Text('All template columns: ${_recipeColumns.join(', ')}', style: ViolaType.body14.copyWith(color: ViolaColors.muted)),
          const SizedBox(height: ViolaSpace.s16),
          Wrap(
            spacing: ViolaSpace.s8,
            runSpacing: ViolaSpace.s8,
            children: [
              ElevatedButton.icon(
                onPressed: busy ? null : uploadCorrected,
                icon: const Icon(Icons.upload_file_outlined, size: 18),
                label: const Text('Upload corrected file'),
              ),
              OutlinedButton.icon(
                onPressed: _templateBusy ? null : _downloadTemplate,
                icon: const Icon(Icons.download_outlined, size: 18),
                label: const Text('Download template'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  // ---- Step 2 --------------------------------------------------------------

  List<Widget> _stepReview(_Review r) {
    final noun = _isInvoices ? 'invoice' : 'recipe';
    final unitCount = r.units.length;
    final nouns = _isInvoices ? (r.units.length == 1 ? 'invoice' : 'invoices') : (r.units.length == 1 ? 'recipe' : 'recipes');
    final canImport = r.canImport;
    final String why;
    if (canImport) {
      why = _isInvoices
          ? 'Confirm import saves $unitCount $nouns${r.duplicateRows > 0 ? ', skips the ${r.duplicateRows} duplicate ${r.duplicateRows == 1 ? 'row' : 'rows'}' : ''}${r.errorRows > 0 ? ' and leaves out the ${r.errorRows} ${r.errorRows == 1 ? 'row' : 'rows'} with errors' : ''}.'
          : 'Confirm import saves $unitCount $nouns${r.errorRows > 0 ? ' and leaves out the ${r.errorRows} ${r.errorRows == 1 ? 'row' : 'rows'} with errors' : ''}.';
    } else {
      why = 'Nothing can be imported yet: every row is a duplicate or has an error. Fix the file in Excel and upload the corrected file.';
    }

    return [
      LayoutBuilder(builder: (context, c) {
        final cols = c.maxWidth >= 640 ? 3 : 1;
        final w = (c.maxWidth - ViolaSpace.s12 * (cols - 1)) / cols;
        return Wrap(
          spacing: ViolaSpace.s12,
          runSpacing: ViolaSpace.s12,
          children: [
            SizedBox(
              width: w,
              child: _StatTile(
                label: 'Rows ready to import',
                value: '${r.ready.length}',
                sub: '$unitCount $nouns${_isInvoices ? ', total ${formatPkr(r.totalPaisa)}' : ''}',
                color: r.ready.isEmpty ? ViolaColors.ink : ViolaColors.success,
              ),
            ),
            SizedBox(
              width: w,
              child: _isInvoices
                  ? _StatTile(
                      label: 'Duplicates skipped',
                      value: '${r.duplicateRows}',
                      sub: r.duplicateRows == 0 ? 'No invoice is already saved' : '${r.duplicateUnits} ${r.duplicateUnits == 1 ? 'invoice is' : 'invoices are'} already saved',
                      color: r.duplicateRows == 0 ? ViolaColors.ink : ViolaColors.warning,
                    )
                  : _StatTile(
                      label: 'Recipes replaced',
                      value: '${r.replaceUnits}',
                      sub: r.replaceUnits == 0 ? 'All recipes are new' : 'Their current ingredients are replaced',
                      color: r.replaceUnits == 0 ? ViolaColors.ink : ViolaColors.warning,
                    ),
            ),
            SizedBox(
              width: w,
              child: _StatTile(
                label: 'Rows with errors',
                value: '${r.errorRows}',
                sub: r.errorRows == 0 ? 'No problems found' : 'Not imported',
                color: r.errorRows == 0 ? ViolaColors.ink : ViolaColors.danger,
              ),
            ),
          ],
        );
      }),
      const SizedBox(height: ViolaSpace.s16),
      ViolaPanel(
        title: 'Your file: ${_fileName ?? ''}',
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (_isInvoices && canImport) ...[
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                value: _receiveNow,
                onChanged: busy ? null : (v) => setState(() => _receiveNow = v),
                title: const Text('Receive stock into inventory now', style: ViolaType.body14Semi),
                subtitle: const Text('Turn off if the goods have not arrived yet. You can receive stock later from the invoice.', style: ViolaType.caption12),
              ),
              const SizedBox(height: ViolaSpace.s8),
            ],
            NoticeBox(why, warn: !canImport),
            const SizedBox(height: ViolaSpace.s16),
            Wrap(
              spacing: ViolaSpace.s8,
              runSpacing: ViolaSpace.s8,
              children: [
                ElevatedButton.icon(
                  onPressed: busy || !canImport ? null : _confirm,
                  icon: const Icon(Icons.check_outlined, size: 18),
                  label: Text(canImport ? 'Confirm import ($unitCount $noun${unitCount == 1 ? '' : 's'})' : 'Confirm import'),
                ),
                OutlinedButton.icon(
                  onPressed: busy ? null : uploadCorrected,
                  icon: const Icon(Icons.upload_file_outlined, size: 18),
                  label: const Text('Upload corrected file'),
                ),
                if (_isInvoices)
                  TextButton.icon(
                    onPressed: busy ? null : () => setState(() {
                          _showMapping = true;
                          step = 1;
                          widget.onChanged();
                        }),
                    icon: const Icon(Icons.view_column_outlined, size: 18),
                    label: const Text('Change column matching'),
                  ),
              ],
            ),
          ],
        ),
      ),
      if (!_isInvoices && r.unitLines.isNotEmpty) ...[
        const SizedBox(height: ViolaSpace.s16),
        ViolaPanel(
          title: 'Recipes that will be saved',
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [for (final l in r.unitLines.take(40)) Padding(padding: const EdgeInsets.only(bottom: ViolaSpace.s4), child: Text(l, style: ViolaType.body14))],
          ),
        ),
      ],
      if (r.ready.isNotEmpty) ...[
        const SizedBox(height: ViolaSpace.s16),
        _readyTable(r),
      ],
      if (r.issues.isNotEmpty) ...[
        const SizedBox(height: ViolaSpace.s16),
        _issuesTable(r),
      ],
    ];
  }

  Widget _readyTable(_Review r) {
    final shown = r.ready.take(_readyPreviewRows).toList();
    final h = _isInvoices
        ? const ['Supplier and invoice', 'Ingredient and quantity', 'Line total']
        : const ['Menu item and size', 'Ingredient', 'Quantity'];
    return _TableCard(
      title: 'Rows that will be imported',
      note: r.ready.length > shown.length
          ? 'Showing the first ${shown.length} of ${r.ready.length} ready rows.'
          : 'Showing all ${r.ready.length} ready rows.',
      header: [
        const SizedBox(width: 104, child: Text('Excel row', style: ViolaType.caption12Semi)),
        Expanded(flex: 3, child: Text(h[0], style: ViolaType.caption12Semi)),
        Expanded(flex: 3, child: Text(h[1], style: ViolaType.caption12Semi)),
        Expanded(flex: 2, child: Text(h[2], textAlign: TextAlign.right, style: ViolaType.caption12Semi)),
      ],
      rows: [
        for (final x in shown)
          _TableRowData(
            wide: Row(
              children: [
                SizedBox(width: 104, child: Text('Excel row ${x.row}', style: ViolaType.body14Semi)),
                Expanded(flex: 3, child: Text(x.a, style: ViolaType.body14)),
                Expanded(flex: 3, child: Text(x.b, style: ViolaType.body14)),
                Expanded(flex: 2, child: Text(x.c, textAlign: TextAlign.right, style: ViolaType.amount14(bold: false))),
              ],
            ),
            narrow: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(child: Text('Excel row ${x.row}', style: ViolaType.body14Bold)),
                    Text(x.c, style: ViolaType.amount14()),
                  ],
                ),
                Text(x.a, style: ViolaType.body14),
                Text(x.b, style: ViolaType.caption12),
              ],
            ),
          ),
      ],
    );
  }

  Widget _issuesTable(_Review r) {
    final shown = r.issues.take(_issueCap).toList()..sort((a, b) => a.row.compareTo(b.row));
    String kindLabel(String k) => k == 'duplicate' ? 'Duplicate, skipped' : (k == 'held' ? 'Held back, not imported' : 'Error, not imported');
    Color kindColor(String k) => k == 'duplicate' ? ViolaColors.warning : ViolaColors.danger;
    return _TableCard(
      title: 'Rows that need attention',
      note: 'Row numbers are exactly as in Excel (row 1 is the header). Fix these rows in your spreadsheet, then use Upload corrected file.'
          '${r.issues.length > shown.length ? ' Showing the first ${shown.length} of ${r.issues.length}.' : ''}',
      header: const [
        SizedBox(width: 104, child: Text('Excel row', style: ViolaType.caption12Semi)),
        SizedBox(width: 168, child: Text('What happens', style: ViolaType.caption12Semi)),
        Expanded(flex: 3, child: Text('Row', style: ViolaType.caption12Semi)),
        Expanded(flex: 4, child: Text('Why', style: ViolaType.caption12Semi)),
      ],
      rows: [
        for (final x in shown)
          _TableRowData(
            wide: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(width: 104, child: Text('Excel row ${x.row}', style: ViolaType.body14Semi)),
                SizedBox(width: 168, child: Text(kindLabel(x.kind), style: ViolaType.body14Semi.copyWith(color: kindColor(x.kind)))),
                Expanded(flex: 3, child: Text(x.summary, style: ViolaType.body14)),
                Expanded(flex: 4, child: Text(x.reasons.join('\n'), style: ViolaType.body14)),
              ],
            ),
            narrow: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Excel row ${x.row}', style: ViolaType.body14Bold),
                Text(kindLabel(x.kind), style: ViolaType.body14Semi.copyWith(color: kindColor(x.kind))),
                const SizedBox(height: ViolaSpace.s4),
                Text(x.summary, style: ViolaType.caption12),
                Text(x.reasons.join('\n'), style: ViolaType.body14),
              ],
            ),
            tint: x.kind == 'duplicate' ? ViolaColors.warningBg : ViolaColors.dangerBg,
          ),
      ],
    );
  }

  // ---- Step 3 --------------------------------------------------------------

  List<Widget> _stepDone(_ImportResult res) {
    final nouns = _isInvoices ? 'supplier invoices' : 'recipes';
    final noun = _isInvoices ? 'supplier invoice' : 'recipe';
    final nothing = res.saved == 0;
    return [
      ViolaPanel(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(nothing ? Icons.error_outline : Icons.check_circle_outline, size: 32, color: nothing ? ViolaColors.danger : ViolaColors.success),
                const SizedBox(width: ViolaSpace.s12),
                Expanded(
                  child: Semantics(
                    header: true,
                    child: Text(nothing ? 'Nothing was saved' : 'Import saved', style: ViolaType.heading24),
                  ),
                ),
              ],
            ),
            const SizedBox(height: ViolaSpace.s16),
            KeyValueRow(label: 'Saved', value: '${res.saved} ${res.saved == 1 ? noun : nouns}', strong: true, color: ViolaColors.success),
            if (!_isInvoices && res.replaced > 0)
              KeyValueRow(label: 'Replaced a current recipe', value: '${res.replaced}'),
            if (_isInvoices) KeyValueRow(label: 'Skipped as duplicates', value: '${res.duplicateRows} ${res.duplicateRows == 1 ? 'row' : 'rows'}'),
            KeyValueRow(label: 'Not imported because of errors', value: '${res.errorRows} ${res.errorRows == 1 ? 'row' : 'rows'}'),
            if (res.failures.isNotEmpty) ...[
              const SizedBox(height: ViolaSpace.s12),
              InlineMessage(
                'These could not be saved:\n${res.failures.join('\n')}',
                isError: true,
              ),
            ],
            if (res.errorRows > 0 || res.duplicateRows > 0) ...[
              const SizedBox(height: ViolaSpace.s12),
              NoticeBox(
                res.errorRows > 0
                    ? 'Fix the rows with errors in Excel and import the corrected file. Records already saved are skipped as duplicates, so nothing is added twice.'
                    : 'Duplicates were already saved earlier, so they were left alone.',
              ),
            ],
            const SizedBox(height: ViolaSpace.s16),
            Wrap(
              spacing: ViolaSpace.s8,
              runSpacing: ViolaSpace.s8,
              children: [
                ElevatedButton.icon(
                  onPressed: _openNext,
                  icon: Icon(_isInvoices ? Icons.receipt_long_outlined : Icons.menu_book_outlined, size: 18),
                  label: Text(_isInvoices ? 'Open invoices' : 'Open recipes'),
                ),
                OutlinedButton.icon(
                  onPressed: () => _set(_resetAll),
                  icon: const Icon(Icons.upload_file_outlined, size: 18),
                  label: const Text('Import another file'),
                ),
              ],
            ),
          ],
        ),
      ),
    ];
  }
}

// ---------------------------------------------------------------------------
// Small pieces
// ---------------------------------------------------------------------------

class _StepIndicator extends StatelessWidget {
  final int current;
  final List<String> labels;
  const _StepIndicator({required this.current, required this.labels});

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(
          liveRegion: true,
          child: Text('Step $current of ${labels.length} – ${labels[current - 1]}', style: ViolaType.body16Bold),
        ),
        const SizedBox(height: ViolaSpace.s8),
        Row(
          children: [
            for (var i = 0; i < labels.length; i++) ...[
              if (i > 0) const SizedBox(width: ViolaSpace.s8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      height: ViolaSpace.s4,
                      decoration: BoxDecoration(
                        color: i + 1 <= current ? ViolaColors.primary : ViolaColors.border,
                        borderRadius: BorderRadius.circular(ViolaRadius.sm),
                      ),
                    ),
                    const SizedBox(height: ViolaSpace.s4),
                    Row(
                      children: [
                        if (i + 1 < current) ...[
                          const Icon(Icons.check_circle_outline, size: 16, color: ViolaColors.primary),
                          const SizedBox(width: ViolaSpace.s4),
                        ],
                        Flexible(
                          child: Text(
                            '${i + 1}. ${labels[i]}',
                            overflow: TextOverflow.ellipsis,
                            style: i + 1 == current ? ViolaType.body14Semi : ViolaType.body14.copyWith(color: ViolaColors.muted),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ],
    );
  }
}

class _StatTile extends StatelessWidget {
  final String label;
  final String value;
  final String sub;
  final Color color;
  const _StatTile({required this.label, required this.value, required this.sub, required this.color});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(ViolaSpace.s16),
      decoration: BoxDecoration(
        color: ViolaColors.surface,
        borderRadius: BorderRadius.circular(ViolaRadius.md),
        border: Border.all(color: ViolaColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: ViolaType.body14Semi.copyWith(color: ViolaColors.muted)),
          const SizedBox(height: ViolaSpace.s4),
          Text(value, style: ViolaType.amount24(color: color)),
          const SizedBox(height: ViolaSpace.s4),
          Text(sub, style: ViolaType.caption12),
        ],
      ),
    );
  }
}

class _FlowErrorPanel extends StatelessWidget {
  final String title;
  final String message;
  final String retryLabel;
  final VoidCallback? onRetry;
  final VoidCallback? onChooseAnother;

  const _FlowErrorPanel({
    required this.title,
    required this.message,
    required this.retryLabel,
    required this.onRetry,
    required this.onChooseAnother,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(ViolaSpace.s16),
      decoration: BoxDecoration(
        color: ViolaColors.dangerBg,
        borderRadius: BorderRadius.circular(ViolaRadius.md),
        border: Border.all(color: ViolaColors.dangerBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.error_outline, color: ViolaColors.danger),
              const SizedBox(width: ViolaSpace.s8),
              Expanded(child: Text(title, style: ViolaType.body16Bold.copyWith(color: ViolaColors.danger))),
            ],
          ),
          const SizedBox(height: ViolaSpace.s8),
          Text(message, style: ViolaType.body14),
          const SizedBox(height: ViolaSpace.s12),
          Wrap(
            spacing: ViolaSpace.s8,
            runSpacing: ViolaSpace.s8,
            children: [
              if (onRetry != null)
                ElevatedButton.icon(
                  onPressed: onRetry,
                  icon: const Icon(Icons.refresh_outlined, size: 18),
                  label: Text(retryLabel),
                ),
              if (onChooseAnother != null)
                OutlinedButton.icon(
                  onPressed: onChooseAnother,
                  icon: const Icon(Icons.folder_open_outlined, size: 18),
                  label: const Text('Choose another file'),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _TableRowData {
  final Widget wide;
  final Widget narrow;
  final Color? tint;
  const _TableRowData({required this.wide, required this.narrow, this.tint});
}

class _TableCard extends StatelessWidget {
  final String title;
  final String note;
  final List<Widget> header;
  final List<_TableRowData> rows;

  const _TableCard({required this.title, required this.note, required this.header, required this.rows});

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (context, c) {
      final wide = c.maxWidth >= 640;
      return Container(
        decoration: BoxDecoration(
          color: ViolaColors.surface,
          borderRadius: BorderRadius.circular(ViolaRadius.md),
          border: Border.all(color: ViolaColors.border),
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(ViolaRadius.md),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.all(ViolaSpace.s16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(title, style: ViolaType.body16Bold),
                    const SizedBox(height: ViolaSpace.s4),
                    Text(note, style: ViolaType.caption12),
                  ],
                ),
              ),
              if (wide) ViolaTableHeader(children: header),
              for (final r in rows)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: ViolaSpace.s16, vertical: ViolaSpace.s12),
                  decoration: BoxDecoration(
                    color: r.tint ?? ViolaColors.surface,
                    border: Border(
                      top: BorderSide(color: ViolaColors.border),
                    ),
                  ),
                  child: wide ? r.wide : r.narrow,
                ),
            ],
          ),
        ),
      );
    });
  }
}
