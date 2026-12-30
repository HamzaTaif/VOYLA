import 'dart:async';
import 'dart:convert';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import '../../core/files/save_file.dart';
import '../../core/format/labels.dart';
import '../../core/state/app_state.dart';
import '../../core/theme/viola_theme.dart';
import '../../core/widgets/common_widgets.dart';
import '../pos/pos_dialogs.dart' show InlineError, OptionChip;

/// Stock Intelligence & Smart Excel Agent:
/// 1. Wastage Comparison (Supplier Spoilage vs Ready-to-Cook Prep Yield vs Monthly Order Violations)
/// 2. Daily Raw Material Taken vs Theoretical Recipe Usage (e.g. Pizza -> Cheese grams) End-of-Day Reconciliation
/// 3. Item-Wise Inventory, One-Product Multi-Supplier Price Matrix & Reorder Forecast
/// 4. Smart Zero-Error Excel/CSV Auto-Template Agent (Upload ANY file -> Auto-Map -> Inline Edit -> Confirm & Commit!)
class StockIntelligenceScreen extends StatefulWidget {
  final ViolaAppState state;
  const StockIntelligenceScreen({super.key, required this.state});

  @override
  State<StockIntelligenceScreen> createState() => _StockIntelligenceScreenState();
}

class _StockIntelligenceScreenState extends State<StockIntelligenceScreen> {
  String _tab = 'wastage';
  bool _loading = true;
  String? _error;

  Map<String, dynamic> _wastage = {};
  Map<String, dynamic> _reconciliation = {};
  Map<String, dynamic> _itemForecast = {};
  List<Map<String, dynamic>> _ingredients = [];
  List<Map<String, dynamic>> _suppliers = [];
  final String _reconDate = todayPkt();

  // Smart Excel Agent state
  bool _analyzing = false;
  bool _committing = false;
  String? _agentError;
  Map<String, dynamic>? _agentPreview;
  List<Map<String, dynamic>> _editableRows = [];
  String _agentSelectedType = 'auto';

  int _lastTick = 0;
  int _lastBranchId = 0;
  Timer? _tickDebounce;

  @override
  void initState() {
    super.initState();
    _lastTick = widget.state.realtimeTick;
    _lastBranchId = widget.state.activeBranchId;
    widget.state.addListener(_onAppState);
    _load();
  }

  @override
  void dispose() {
    _tickDebounce?.cancel();
    widget.state.removeListener(_onAppState);
    super.dispose();
  }

  void _onAppState() {
    if (!mounted) return;
    if (widget.state.activeBranchId != _lastBranchId) {
      _lastBranchId = widget.state.activeBranchId;
      _lastTick = widget.state.realtimeTick;
      _tickDebounce?.cancel();
      _load();
      return;
    }
    if (widget.state.realtimeTick != _lastTick) {
      _lastTick = widget.state.realtimeTick;
      final ev = widget.state.lastRealtimeEvent;
      if (ev == null || ev == 'inventory.updated' || ev == 'suppliers.updated' || ev == 'order.completed') {
        _tickDebounce?.cancel();
        _tickDebounce = Timer(const Duration(milliseconds: 1200), () {
          if (mounted) _load(silent: true);
        });
      }
    }
  }

  Future<void> _load({bool silent = false}) async {
    if (!silent) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final bid = widget.state.activeBranchId;
      final today = todayPkt();
      final mStart = '${today.substring(0, 8)}01';
      final res = await Future.wait([
        widget.state.api.get('/api/inventory/wastage-comparison?from_date=$mStart&to_date=$today&branch_id=$bid'),
        widget.state.api.get('/api/inventory/raw-requisitions?date=$_reconDate&branch_id=$bid'),
        widget.state.api.get('/api/inventory/item-wise-forecast?branch_id=$bid'),
        widget.state.api.get('/api/ingredients'),
        widget.state.api.get('/api/suppliers'),
      ]);
      if (mounted) {
        setState(() {
          _wastage = res[0];
          _reconciliation = res[1];
          _itemForecast = res[2];
          _ingredients = (res[3]['ingredients'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();
          _suppliers = (res[4]['suppliers'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();
          _loading = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = friendlyError(e);
          _loading = false;
        });
      }
    }
  }

  Future<void> _logCategorizedWasteDialog() async {
    if (_ingredients.isEmpty) return;
    int ingId = toInt(_ingredients.first['id']);
    String wasteSource = 'supplier_spoilage';
    int? supplierId = _suppliers.isNotEmpty ? toInt(_suppliers.first['id']) : null;
    final unitCtrl = TextEditingController(text: (_ingredients.first['display_unit'] ?? 'kg').toString());
    final qtyCtrl = TextEditingController();
    final rawCtrl = TextEditingController();
    final readyCtrl = TextEditingController();
    final notesCtrl = TextEditingController();
    String? err;

    final ok = await showDialog<bool>(
      context: context,
      builder: (dCtx) => StatefulBuilder(
        builder: (dCtx, setM) => AlertDialog(
          title: const Text('Log Supplier or Ready-to-Cook Wastage'),
          content: SizedBox(
            width: 460,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  DropdownButtonFormField<String>(
                    initialValue: wasteSource,
                    decoration: const InputDecoration(labelText: 'Wastage Category'),
                    items: const [
                      DropdownMenuItem(value: 'supplier_spoilage', child: Text('Supplier Wastage / Spoilage on Receiving')),
                      DropdownMenuItem(value: 'ready_to_cook_prep', child: Text('Ready-to-Cook Prep Trim / Yield Loss')),
                      DropdownMenuItem(value: 'expired', child: Text('Expired Stock')),
                      DropdownMenuItem(value: 'other', child: Text('Other Kitchen Waste')),
                    ],
                    onChanged: (v) => setM(() => wasteSource = v ?? 'supplier_spoilage'),
                  ),
                  const SizedBox(height: 8),
                  DropdownButtonFormField<int>(
                    initialValue: ingId,
                    decoration: const InputDecoration(labelText: 'Ingredient'),
                    items: [
                      for (final i in _ingredients)
                        DropdownMenuItem(value: toInt(i['id']), child: Text('${i['name']} (${i['base_unit']})')),
                    ],
                    onChanged: (v) {
                      if (v == null) return;
                      final chosen = _ingredients.firstWhere((e) => toInt(e['id']) == v);
                      setM(() {
                        ingId = v;
                        unitCtrl.text = (chosen['display_unit'] ?? chosen['base_unit']).toString();
                      });
                    },
                  ),
                  if (wasteSource == 'supplier_spoilage' && _suppliers.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    DropdownButtonFormField<int?>(
                      initialValue: supplierId,
                      decoration: const InputDecoration(labelText: 'Supplier'),
                      items: [
                        for (final s in _suppliers)
                          DropdownMenuItem(value: toInt(s['id']), child: Text(s['name'].toString())),
                      ],
                      onChanged: (v) => setM(() => supplierId = v),
                    ),
                  ],
                  const SizedBox(height: 8),
                  TextField(controller: unitCtrl, decoration: const InputDecoration(labelText: 'Unit (g, kg, mL, L, pcs)')),
                  if (wasteSource == 'ready_to_cook_prep') ...[
                    const SizedBox(height: 8),
                    TextField(
                      controller: rawCtrl,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      decoration: const InputDecoration(labelText: 'Raw Weight Before Prep (e.g. 10 kg)'),
                    ),
                    const SizedBox(height: 8),
                    TextField(
                      controller: readyCtrl,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      decoration: const InputDecoration(labelText: 'Ready-to-Cook Weight After Prep (e.g. 7.8 kg)'),
                    ),
                  ] else ...[
                    const SizedBox(height: 8),
                    TextField(
                      controller: qtyCtrl,
                      keyboardType: const TextInputType.numberWithOptions(decimal: true),
                      decoration: const InputDecoration(labelText: 'Wasted Quantity'),
                    ),
                  ],
                  const SizedBox(height: 8),
                  TextField(controller: notesCtrl, decoration: const InputDecoration(labelText: 'Notes / Reason')),
                  if (err != null) ...[const SizedBox(height: 8), InlineError(err!)],
                ],
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dCtx, false), child: const Text('Cancel')),
            ElevatedButton(
              onPressed: () async {
                final raw = double.tryParse(rawCtrl.text.trim());
                final ready = double.tryParse(readyCtrl.text.trim());
                var qty = double.tryParse(qtyCtrl.text.trim()) ?? 0;
                if (wasteSource == 'ready_to_cook_prep' && raw != null && ready != null && raw > ready) {
                  qty = raw - ready;
                }
                if (qty <= 0) {
                  setM(() => err = 'Enter a positive wasted amount (or Raw > Ready weight).');
                  return;
                }
                try {
                  await widget.state.api.post('/api/inventory/movement', {
                    'branch_id': widget.state.activeBranchId,
                    'ingredient_id': ingId,
                    'movement_type': 'waste',
                    'quantity': qty,
                    'unit': unitCtrl.text.trim(),
                    'is_inbound': false,
                    'waste_source': wasteSource,
                    if (wasteSource == 'supplier_spoilage' && supplierId != null) 'supplier_id': supplierId,
                    if (raw != null) 'raw_quantity': raw,
                    if (ready != null) 'ready_quantity': ready,
                    'notes': notesCtrl.text.trim().isEmpty ? prettyCode(wasteSource) : notesCtrl.text.trim(),
                  });
                  if (dCtx.mounted) Navigator.pop(dCtx, true);
                } catch (e) {
                  setM(() => err = friendlyError(e));
                }
              },
              child: const Text('Record Wastage'),
            ),
          ],
        ),
      ),
    );
    unitCtrl.dispose();
    qtyCtrl.dispose();
    rawCtrl.dispose();
    readyCtrl.dispose();
    notesCtrl.dispose();
    if (ok == true) {
      if (mounted) showToast(context, 'Wastage recorded & yield calculated!');
      await _load();
    }
  }

  Future<void> _issueRawMaterialDialog() async {
    if (_ingredients.isEmpty) return;
    int ingId = toInt(_ingredients.first['id']);
    final qtyCtrl = TextEditingController();
    final unitCtrl = TextEditingController(text: (_ingredients.first['display_unit'] ?? 'kg').toString());
    final deptCtrl = TextEditingController(text: 'Kitchen');
    final notesCtrl = TextEditingController();
    String? err;

    final ok = await showDialog<bool>(
      context: context,
      builder: (dCtx) => StatefulBuilder(
        builder: (dCtx, setM) => AlertDialog(
          title: const Text('Issue Daily Raw Material to Kitchen'),
          content: SizedBox(
            width: 420,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                DropdownButtonFormField<int>(
                  initialValue: ingId,
                  decoration: const InputDecoration(labelText: 'Ingredient (e.g. Mozzarella Cheese, Flour)'),
                  items: [
                    for (final i in _ingredients)
                      DropdownMenuItem(value: toInt(i['id']), child: Text('${i['name']} (${i['base_unit']})')),
                  ],
                  onChanged: (v) {
                    if (v == null) return;
                    final chosen = _ingredients.firstWhere((e) => toInt(e['id']) == v);
                    setM(() {
                      ingId = v;
                      unitCtrl.text = (chosen['display_unit'] ?? chosen['base_unit']).toString();
                    });
                  },
                ),
                const SizedBox(height: 8),
                TextField(controller: qtyCtrl, keyboardType: const TextInputType.numberWithOptions(decimal: true), decoration: const InputDecoration(labelText: 'Amount Taken')),
                const SizedBox(height: 8),
                TextField(controller: unitCtrl, decoration: const InputDecoration(labelText: 'Unit (g, kg, mL, L, pcs)')),
                const SizedBox(height: 8),
                TextField(controller: deptCtrl, decoration: const InputDecoration(labelText: 'Department')),
                const SizedBox(height: 8),
                TextField(controller: notesCtrl, decoration: const InputDecoration(labelText: 'Notes')),
                if (err != null) ...[const SizedBox(height: 8), InlineError(err!)],
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dCtx, false), child: const Text('Cancel')),
            ElevatedButton(
              onPressed: () async {
                final q = double.tryParse(qtyCtrl.text.trim()) ?? 0;
                if (q <= 0) {
                  setM(() => err = 'Enter quantity > 0.');
                  return;
                }
                try {
                  await widget.state.api.post('/api/inventory/raw-requisitions', {
                    'branch_id': widget.state.activeBranchId,
                    'business_date': _reconDate,
                    'ingredient_id': ingId,
                    'quantity': q,
                    'unit': unitCtrl.text.trim(),
                    'department': deptCtrl.text.trim(),
                    'notes': notesCtrl.text.trim(),
                  });
                  if (dCtx.mounted) Navigator.pop(dCtx, true);
                } catch (e) {
                  setM(() => err = friendlyError(e));
                }
              },
              child: const Text('Issue Raw Material'),
            ),
          ],
        ),
      ),
    );
    qtyCtrl.dispose();
    unitCtrl.dispose();
    deptCtrl.dispose();
    notesCtrl.dispose();
    if (ok == true) {
      if (mounted) showToast(context, 'Raw material issued for $_reconDate!');
      await _load();
    }
  }

  Future<void> _closeRequisitionDialog(int reqId, String ingName, String baseUnit) async {
    final remCtrl = TextEditingController();
    final unitCtrl = TextEditingController(text: baseUnit);
    String? err;
    final ok = await showDialog<bool>(
      context: context,
      builder: (dCtx) => StatefulBuilder(
        builder: (dCtx, setM) => AlertDialog(
          title: Text('End-of-Day Closing Count — $ingName'),
          content: SizedBox(
            width: 380,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: remCtrl,
                  keyboardType: const TextInputType.numberWithOptions(decimal: true),
                  decoration: const InputDecoration(labelText: 'Actual Remaining Weight/Count at Close'),
                ),
                const SizedBox(height: 8),
                TextField(controller: unitCtrl, decoration: const InputDecoration(labelText: 'Unit')),
                if (err != null) ...[const SizedBox(height: 8), InlineError(err!)],
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dCtx, false), child: const Text('Cancel')),
            ElevatedButton(
              onPressed: () async {
                final v = double.tryParse(remCtrl.text.trim());
                if (v == null || v < 0) {
                  setM(() => err = 'Enter valid remaining quantity >= 0.');
                  return;
                }
                try {
                  await widget.state.api.post('/api/inventory/raw-requisitions/$reqId/close', {
                    'closing_remaining': v,
                    'unit': unitCtrl.text.trim(),
                  });
                  if (dCtx.mounted) Navigator.pop(dCtx, true);
                } catch (e) {
                  setM(() => err = friendlyError(e));
                }
              },
              child: const Text('Save Closing Count'),
            ),
          ],
        ),
      ),
    );
    remCtrl.dispose();
    unitCtrl.dispose();
    if (ok == true) {
      if (mounted) showToast(context, 'End-of-day variance calculated!');
      await _load();
    }
  }

  Future<void> _linkSupplierDialog(int ingredientId, String ingName) async {
    if (_suppliers.isEmpty) return;
    int supId = toInt(_suppliers.first['id']);
    final priceCtrl = TextEditingController();
    final unitCtrl = TextEditingController(text: 'kg');
    final leadCtrl = TextEditingController(text: '1');
    var preferred = false;
    String? err;

    final ok = await showDialog<bool>(
      context: context,
      builder: (dCtx) => StatefulBuilder(
        builder: (dCtx, setM) => AlertDialog(
          title: Text('Add Supplier for $ingName'),
          content: SizedBox(
            width: 420,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                DropdownButtonFormField<int>(
                  initialValue: supId,
                  decoration: const InputDecoration(labelText: 'Supplier'),
                  items: [
                    for (final s in _suppliers)
                      DropdownMenuItem(value: toInt(s['id']), child: Text('${s['name']} (${s['code']})')),
                  ],
                  onChanged: (v) => setM(() => supId = v ?? supId),
                ),
                const SizedBox(height: 8),
                TextField(controller: priceCtrl, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Unit Price (PKR)', prefixText: 'PKR ')),
                const SizedBox(height: 8),
                TextField(controller: unitCtrl, decoration: const InputDecoration(labelText: 'Pack Unit (kg, L, pcs)')),
                const SizedBox(height: 8),
                TextField(controller: leadCtrl, keyboardType: TextInputType.number, decoration: const InputDecoration(labelText: 'Lead Time (days)')),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  value: preferred,
                  onChanged: (v) => setM(() => preferred = v == true),
                  title: const Text('Preferred supplier for this product'),
                ),
                if (err != null) InlineError(err!),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dCtx, false), child: const Text('Cancel')),
            ElevatedButton(
              onPressed: () async {
                final p = double.tryParse(priceCtrl.text.trim()) ?? 0;
                if (p <= 0) {
                  setM(() => err = 'Enter unit price > 0.');
                  return;
                }
                try {
                  await widget.state.api.post('/api/ingredient-suppliers', {
                    'ingredient_id': ingredientId,
                    'supplier_id': supId,
                    'unit_price_paisa': (p * 100).round(),
                    'unit_entered': unitCtrl.text.trim(),
                    'lead_time_days': int.tryParse(leadCtrl.text.trim()) ?? 1,
                    'is_preferred': preferred,
                  });
                  if (dCtx.mounted) Navigator.pop(dCtx, true);
                } catch (e) {
                  setM(() => err = friendlyError(e));
                }
              },
              child: const Text('Link Supplier'),
            ),
          ],
        ),
      ),
    );
    priceCtrl.dispose();
    unitCtrl.dispose();
    leadCtrl.dispose();
    if (ok == true) {
      if (mounted) showToast(context, 'Supplier linked to $ingName!');
      await _load();
    }
  }

  // ===================== SMART ZERO-ERROR EXCEL AUTO-TEMPLATE AGENT =====================

  Future<void> _pickAndAnalyzeExcel() async {
    setState(() {
      _analyzing = true;
      _agentError = null;
    });
    try {
      final picked = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: ['xlsx', 'csv'],
        withData: true,
      );
      if (picked == null || picked.files.isEmpty || picked.files.first.bytes == null) {
        setState(() => _analyzing = false);
        return;
      }
      final file = picked.files.first;
      final b64 = base64Encode(file.bytes!);
      final res = await widget.state.api.post('/api/smart-import/analyze', {
        'file_base64': b64,
        'file_name': file.name,
        if (_agentSelectedType != 'auto') 'import_type': _agentSelectedType,
      });
      final rows = (res['rows'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();
      setState(() {
        _agentPreview = res;
        _editableRows = rows.map((r) => Map<String, dynamic>.from(r['data'] as Map<String, dynamic>)).toList();
        _analyzing = false;
      });
    } catch (e) {
      setState(() {
        _agentError = friendlyError(e);
        _analyzing = false;
      });
    }
  }

  Future<void> _editAgentRow(int idx) async {
    final row = Map<String, dynamic>.from(_editableRows[idx]);
    final ctrls = <String, TextEditingController>{};
    for (final e in row.entries) {
      if (e.key.endsWith('_id') || e.key == 'line_total_paisa') continue;
      ctrls[e.key] = TextEditingController(text: (e.value ?? '').toString());
    }
    final saved = await showDialog<bool>(
      context: context,
      builder: (dCtx) => AlertDialog(
        title: Text('Edit Row #${idx + 1} Before Confirming'),
        content: SizedBox(
          width: 440,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final e in ctrls.entries)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: TextField(
                      controller: e.value,
                      decoration: InputDecoration(labelText: prettyCode(e.key)),
                    ),
                  ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dCtx, false), child: const Text('Cancel')),
          ElevatedButton(onPressed: () => Navigator.pop(dCtx, true), child: const Text('Apply Edit')),
        ],
      ),
    );
    if (saved == true) {
      setState(() {
        for (final e in ctrls.entries) {
          final raw = e.value.text.trim();
          if (e.key == 'quantity' || e.key.endsWith('_pkr')) {
            row[e.key] = double.tryParse(raw) ?? raw;
          } else if (e.key == 'payment_terms_days') {
            row[e.key] = int.tryParse(raw) ?? 15;
          } else {
            row[e.key] = raw;
          }
        }
        _editableRows[idx] = row;
      });
    }
    for (final c in ctrls.values) {
      c.dispose();
    }
  }

  Future<void> _commitAgentRows() async {
    if (_agentPreview == null || _editableRows.isEmpty) return;
    setState(() {
      _committing = true;
      _agentError = null;
    });
    try {
      final type = (_agentPreview!['detected_type'] ?? '').toString();
      final res = await widget.state.api.post('/api/smart-import/commit', {
        'import_type': type,
        'branch_id': widget.state.activeBranchId,
        'rows': _editableRows,
      });
      if (mounted) {
        showToast(context, 'Smart Import committed ${res['committed_count']} record(s) with zero errors!');
        setState(() {
          _agentPreview = null;
          _editableRows = [];
          _committing = false;
        });
        await _load();
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _agentError = friendlyError(e);
          _committing = false;
        });
      }
    }
  }

  Future<void> _downloadConvertedTemplate() async {
    if (_agentPreview == null || _editableRows.isEmpty) return;
    try {
      final type = (_agentPreview!['detected_type'] ?? 'supplier_invoice').toString();
      final bytes = await widget.state.api.postBytes('/api/smart-import/export.xlsx', {
        'import_type': type,
        'rows': _editableRows,
      });
      final msg = await saveBytesAs('viola_converted_$type.xlsx', bytes);
      if (mounted) showToast(context, msg ?? 'Downloaded clean converted Viola template!');
    } catch (e) {
      if (mounted) showToast(context, friendlyError(e), isError: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final gutter = pageGutter(context);
    return Scaffold(
      backgroundColor: ViolaColors.canvas,
      body: RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          padding: EdgeInsets.all(gutter),
          children: [
            PageHeader(
              title: 'Stock Intelligence & Smart Excel Agent',
              subtitle: 'Supplier vs Ready-to-Cook vs Violation wastage, Daily Raw Material Reconciliation, Multi-Supplier Matrix & Auto-Template Import',
              actions: [
                IconButton(onPressed: _load, icon: const Icon(Icons.refresh)),
              ],
            ),
            const SizedBox(height: ViolaSpace.s12),
            Wrap(
              spacing: ViolaSpace.s8,
              runSpacing: ViolaSpace.s8,
              children: [
                OptionChip(label: 'Wastage & Violations', selected: _tab == 'wastage', onTap: () => setState(() => _tab = 'wastage')),
                OptionChip(label: 'Daily Raw Material Check', selected: _tab == 'recon', onTap: () => setState(() => _tab = 'recon')),
                OptionChip(label: 'Multi-Supplier & Forecast', selected: _tab == 'items', onTap: () => setState(() => _tab = 'items')),
                OptionChip(label: 'Smart Excel Agent (Zero-Error)', selected: _tab == 'agent', onTap: () => setState(() => _tab = 'agent')),
              ],
            ),
            const SizedBox(height: ViolaSpace.s16),
            if (_tab == 'agent')
              _buildSmartAgentTab()
            else if (_loading)
              const Center(child: Padding(padding: EdgeInsets.all(40), child: CircularProgressIndicator()))
            else if (_error != null)
              ErrorRetryPanel(message: _error!, onRetry: _load)
            else if (_tab == 'wastage')
              _buildWastageTab()
            else if (_tab == 'recon')
              _buildReconciliationTab()
            else
              _buildItemWiseMultiSupplierTab(),
          ],
        ),
      ),
    );
  }

  Widget _buildWastageTab() {
    final supWaste = (_wastage['supplier_wastage'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();
    final rtc = (_wastage['ready_to_cook_comparison'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();
    final violations = (_wastage['violations'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ViolaCard(
          title: 'Monthly Wastage Comparison (Supplier vs Ready-to-Cook vs Order Violations)',
          trailing: ElevatedButton.icon(
            onPressed: _logCategorizedWasteDialog,
            icon: const Icon(Icons.add, size: 18),
            label: const Text('Log Wastage / Prep Yield'),
          ),
          child: Wrap(
            spacing: ViolaSpace.s16,
            runSpacing: ViolaSpace.s12,
            children: [
              _kpi('Total Wastage Cost', formatPkr(_wastage['grand_total_waste_paisa']), ViolaColors.danger),
              _kpi('Supplier Spoilage', formatPkr(_wastage['supplier_waste_paisa']), ViolaColors.warning),
              _kpi('Ready-to-Cook Prep Loss', formatPkr(_wastage['ready_to_cook_waste_paisa']), ViolaColors.primary),
              _kpi('Order Violations (Made)', formatPkr(_wastage['violation_waste_paisa']), ViolaColors.danger),
            ],
          ),
        ),
        const SizedBox(height: ViolaSpace.s16),
        ViolaCard(
          title: 'Ready-to-Cook Yield Comparison (Raw vs Ready Weight)',
          child: rtc.isEmpty
              ? const Text('No ready-to-cook prep batches logged yet. Click "Log Wastage / Prep Yield" to compare Raw vs Ready weight.')
              : SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: DataTable(
                    columns: const [
                      DataColumn(label: Text('Ingredient')),
                      DataColumn(label: Text('Raw Taken')),
                      DataColumn(label: Text('Ready-to-Cook')),
                      DataColumn(label: Text('Prep Waste')),
                      DataColumn(label: Text('Yield %'), numeric: true),
                      DataColumn(label: Text('Loss Cost'), numeric: true),
                    ],
                    rows: rtc.map((r) => DataRow(cells: [
                      DataCell(Text((r['ingredient_name'] ?? '').toString(), style: ViolaType.body14Semi)),
                      DataCell(Text((r['friendly_raw'] ?? '').toString())),
                      DataCell(Text((r['friendly_ready'] ?? '').toString())),
                      DataCell(Text((r['friendly_waste'] ?? '').toString())),
                      DataCell(Text('${r['yield_percent']}%', style: ViolaType.body14Bold.copyWith(color: ViolaColors.success))),
                      DataCell(Text(formatPkr(r['prep_waste_cost_paisa']), style: ViolaType.amount14(color: ViolaColors.danger))),
                    ])).toList(),
                  ),
                ),
        ),
        const SizedBox(height: ViolaSpace.s16),
        ViolaCard(
          title: 'Supplier Wastage Breakdown',
          child: supWaste.isEmpty
              ? const Text('No supplier spoilage logged in this period.')
              : Column(
                  children: [
                    for (final s in supWaste)
                      ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: Text('${s['supplier_name'] ?? 'Unassigned'} — ${s['ingredient_name']}', style: ViolaType.body14Semi),
                        subtitle: Text('${toInt(s['incidents'])} incident(s)'),
                        trailing: Text(formatPkr(s['waste_cost_paisa']), style: ViolaType.amount14(color: ViolaColors.danger)),
                      ),
                  ],
                ),
        ),
        const SizedBox(height: ViolaSpace.s16),
        ViolaCard(
          title: 'Monthly Order Violations & Same-Order Replacements (e.g. Pizza -> Steak)',
          subtitle: 'Shows every violated dish, exact wasted recipe ingredients (cheese, dough, etc.), comment, and manager approval',
          child: violations.isEmpty
              ? const Text('No post-KOT order violations recorded in this month.')
              : Column(
                  children: [
                    for (final v in violations)
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        title: Text(
                          '${v['order_number']} • ${v['quantity_violated']}x ${v['item_name']} (${(v['made_status'] ?? '').toString().toUpperCase()})'
                          '${(v['replacement_item_name'] ?? '').toString().isNotEmpty ? ' → Replaced with ${v['replacement_item_name']}' : ''}',
                          style: ViolaType.body14Bold,
                        ),
                        subtitle: Text(
                          'Comment: ${v['comment']} • Approved by: ${v['approved_by_name'] ?? v['actor_name']}'
                          '${v['wasted_ingredients_json'] is List && (v['wasted_ingredients_json'] as List).isNotEmpty ? '\nWasted Ingredients: ${(v['wasted_ingredients_json'] as List).map((w) => '${w['ingredient_name']} (${w['friendly_quantity']})').join(', ')}' : ''}',
                        ),
                        trailing: Text(formatPkr(v['waste_cost_paisa']), style: ViolaType.amount14(color: ViolaColors.danger)),
                      ),
                  ],
                ),
        ),
      ],
    );
  }

  Widget _buildReconciliationTab() {
    final rows = (_reconciliation['reconciliation'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();
    return ViolaCard(
      title: 'Daily Raw Material Taken vs Recipe Usage Check ($_reconDate)',
      subtitle: 'Compare raw material issued to kitchen against exact theoretical grams consumed by punched recipes (e.g. Pizza -> Cheese)',
      trailing: ElevatedButton.icon(
        onPressed: _issueRawMaterialDialog,
        icon: const Icon(Icons.add_box_outlined, size: 18),
        label: const Text('Issue Raw Material'),
      ),
      child: rows.isEmpty
          ? const Text('No raw material issued or recipe usage recorded for this date yet.')
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Total Unaccounted Variance Cost: ${formatPkr(_reconciliation['total_variance_cost_paisa'])}',
                  style: ViolaType.body16Bold.copyWith(color: ViolaColors.danger),
                ),
                const SizedBox(height: 12),
                for (final r in rows)
                  Container(
                    margin: const EdgeInsets.only(bottom: 10),
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: ViolaColors.surfaceSubtle,
                      borderRadius: BorderRadius.circular(ViolaRadius.sm),
                      border: Border.all(color: ViolaColors.border),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(child: Text((r['ingredient_name'] ?? '').toString(), style: ViolaType.body16Bold)),
                            if ((r['requisition_ids'] as List? ?? []).isNotEmpty)
                              OutlinedButton(
                                onPressed: () => _closeRequisitionDialog(
                                  toInt((r['requisition_ids'] as List).first),
                                  (r['ingredient_name'] ?? '').toString(),
                                  (r['base_unit'] ?? 'g').toString(),
                                ),
                                child: const Text('Enter Closing Count'),
                              ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Wrap(
                          spacing: 16,
                          runSpacing: 4,
                          children: [
                            Text('Taken: ${r['friendly_issued']}', style: ViolaType.body14Semi),
                            Text('Recipe Used: ${r['friendly_theoretical']}', style: ViolaType.body14Semi),
                            Text('Waste: ${r['friendly_waste']}', style: ViolaType.body14Semi),
                            Text('Expected Left: ${r['friendly_expected_remaining']}', style: ViolaType.body14Semi),
                            Text('Actual Close: ${r['friendly_actual_closing']}', style: ViolaType.body14Bold),
                            Text(
                              'Variance: ${r['friendly_variance']} (${r['variance_status']})',
                              style: ViolaType.body14Bold.copyWith(
                                color: r['variance_status'] == 'shortage' ? ViolaColors.danger : ViolaColors.success,
                              ),
                            ),
                          ],
                        ),
                        if ((r['recipe_breakdown'] as List? ?? []).isNotEmpty) ...[
                          const SizedBox(height: 4),
                          Text(
                            'Punched Recipes: ${(r['recipe_breakdown'] as List).map((b) => '${b['qty_punched']}x ${b['menu_item']} (${b['friendly_used']})').join(' • ')}',
                            style: ViolaType.caption12,
                          ),
                        ],
                      ],
                    ),
                  ),
              ],
            ),
    );
  }

  Widget _buildItemWiseMultiSupplierTab() {
    final items = (_itemForecast['items'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();
    return ViolaCard(
      title: 'Item-Wise Inventory, Multi-Supplier Pricing & Reorder Forecast',
      subtitle: 'One product -> multiple suppliers with price comparison, daily burn velocity, and 7d/30d reorder projections',
      child: items.isEmpty
          ? const Text('No ingredients found.')
          : Column(
              children: [
                for (final item in items)
                  Container(
                    margin: const EdgeInsets.only(bottom: 10),
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: ViolaColors.surfaceSubtle,
                      borderRadius: BorderRadius.circular(ViolaRadius.sm),
                      border: Border.all(color: ViolaColors.border),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text('${item['name']} (${item['sku']})', style: ViolaType.body16Bold),
                            ),
                            OutlinedButton.icon(
                              onPressed: () => _linkSupplierDialog(toInt(item['ingredient_id']), item['name'].toString()),
                              icon: const Icon(Icons.store_outlined, size: 16),
                              label: const Text('Add Supplier'),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Wrap(
                          spacing: 16,
                          runSpacing: 4,
                          children: [
                            Text('On Hand: ${item['friendly_quantity']}', style: ViolaType.body14Bold),
                            Text('Daily Burn: ${item['friendly_daily_usage']}/day', style: ViolaType.body14),
                            Text('7d Need: ${item['friendly_forecast_7d']}', style: ViolaType.body14),
                            Text('30d Need: ${item['friendly_forecast_30d']}', style: ViolaType.body14),
                            Text(
                              'Cover: ${item['days_of_cover']} days',
                              style: ViolaType.body14Bold.copyWith(
                                color: toDouble(item['days_of_cover']) < 5 ? ViolaColors.danger : ViolaColors.success,
                              ),
                            ),
                            Text('Reorder Suggestion: ${item['friendly_suggested_reorder']}', style: ViolaType.body14Semi),
                          ],
                        ),
                        const SizedBox(height: 6),
                        if ((item['suppliers'] as List? ?? []).isEmpty)
                          Text('No suppliers linked yet — click "Add Supplier" to map multiple suppliers for this product.', style: ViolaType.caption12)
                        else
                          Wrap(
                            spacing: 8,
                            runSpacing: 6,
                            children: [
                              for (final s in (item['suppliers'] as List).cast<Map<String, dynamic>>())
                                Chip(
                                  avatar: Icon(
                                    s['is_preferred'] == true ? Icons.star : Icons.local_shipping_outlined,
                                    size: 16,
                                    color: s['is_preferred'] == true ? ViolaColors.warning : ViolaColors.primary,
                                  ),
                                  label: Text('${s['supplier_name']}: ${formatPkr(s['unit_price_paisa'])}/${s['unit_entered']} (${s['lead_time_days']}d)'),
                                ),
                            ],
                          ),
                      ],
                    ),
                  ),
              ],
            ),
    );
  }

  Widget _buildSmartAgentTab() {
    final preview = _agentPreview;
    final rawRows = (preview?['rows'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();
    final mapping = (preview?['column_mapping'] as Map<String, dynamic>?) ?? {};

    return ViolaCard(
      title: 'Smart Zero-Error Excel / CSV Auto-Template Agent',
      subtitle: 'Upload ANY messy Excel or CSV file — the agent auto-detects headers, converts to Viola format, verifies every calculation, lets you edit any row, and asks confirmation before committing!',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: ViolaSpace.s12,
            runSpacing: ViolaSpace.s8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              SizedBox(
                width: 240,
                child: DropdownButtonFormField<String>(
                  initialValue: _agentSelectedType,
                  decoration: const InputDecoration(labelText: 'Target Import Type'),
                  items: const [
                    DropdownMenuItem(value: 'auto', child: Text('Auto-Detect Automatically')),
                    DropdownMenuItem(value: 'supplier_invoice', child: Text('Supplier Invoices')),
                    DropdownMenuItem(value: 'recipes', child: Text('Recipes (Ingredients)')),
                    DropdownMenuItem(value: 'menu', child: Text('Menu Items & Prices')),
                    DropdownMenuItem(value: 'opening_stock', child: Text('Opening Stock')),
                    DropdownMenuItem(value: 'opening_supplier_balances', child: Text('Opening Supplier Balances')),
                  ],
                  onChanged: (v) => setState(() => _agentSelectedType = v ?? 'auto'),
                ),
              ),
              ElevatedButton.icon(
                onPressed: _analyzing ? null : _pickAndAnalyzeExcel,
                icon: const Icon(Icons.auto_fix_high),
                label: Text(_analyzing ? 'Analyzing File...' : 'Upload Any Excel / CSV'),
              ),
            ],
          ),
          if (_agentError != null) ...[
            const SizedBox(height: 12),
            InlineError(_agentError!),
          ],
          if (preview != null) ...[
            const SizedBox(height: 16),
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: ViolaColors.primaryTint,
                borderRadius: BorderRadius.circular(ViolaRadius.sm),
                border: Border.all(color: ViolaColors.primaryBorder),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Detected: ${prettyCode(preview['detected_type'])} • Header Row #${preview['header_row_number']} • ${preview['total_rows']} rows'
                    ' • Auto-fixed: ${preview['auto_fix_count']} • Warnings: ${preview['warning_count']} • Errors: ${preview['error_count']}',
                    style: ViolaType.body14Bold,
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    children: [
                      for (final e in mapping.entries)
                        Chip(
                          label: Text('${e.key} ← "${(e.value as Map)['source_header']}" (${((toDouble((e.value as Map)['confidence']) * 100).round())}%)'),
                        ),
                    ],
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            const Text('Review & Edit Any Row Below Before Confirming:', style: ViolaType.body14Bold),
            const SizedBox(height: 8),
            for (var i = 0; i < _editableRows.length; i++)
              Container(
                margin: const EdgeInsets.only(bottom: 8),
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: i < rawRows.length && (rawRows[i]['errors'] as List? ?? []).isNotEmpty
                      ? ViolaColors.dangerBg
                      : ViolaColors.surface,
                  borderRadius: BorderRadius.circular(ViolaRadius.sm),
                  border: Border.all(color: ViolaColors.border),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Row ${i + 1}: ${_editableRows[i].entries.where((e) => !e.key.endsWith('_id') && e.value != null && e.value.toString().isNotEmpty).map((e) => '${e.key}=${e.value}').join(' • ')}',
                            style: ViolaType.body14,
                          ),
                          if (i < rawRows.length && (rawRows[i]['auto_fixes'] as List? ?? []).isNotEmpty)
                            Text('Auto-fixed: ${(rawRows[i]['auto_fixes'] as List).join('; ')}', style: ViolaType.caption12.copyWith(color: ViolaColors.success)),
                          if (i < rawRows.length && (rawRows[i]['warnings'] as List? ?? []).isNotEmpty)
                            Text('Warning: ${(rawRows[i]['warnings'] as List).join('; ')}', style: ViolaType.caption12.copyWith(color: ViolaColors.warning)),
                          if (i < rawRows.length && (rawRows[i]['errors'] as List? ?? []).isNotEmpty)
                            Text('Error: ${(rawRows[i]['errors'] as List).join('; ')}', style: ViolaType.caption12Semi.copyWith(color: ViolaColors.danger)),
                        ],
                      ),
                    ),
                    IconButton(
                      tooltip: 'Edit this row manually',
                      onPressed: () => _editAgentRow(i),
                      icon: const Icon(Icons.edit_outlined),
                    ),
                    IconButton(
                      tooltip: 'Remove row',
                      onPressed: () => setState(() => _editableRows.removeAt(i)),
                      icon: const Icon(Icons.delete_outline, color: ViolaColors.danger),
                    ),
                  ],
                ),
              ),
            const SizedBox(height: 12),
            Wrap(
              spacing: ViolaSpace.s12,
              runSpacing: ViolaSpace.s8,
              children: [
                ElevatedButton.icon(
                  onPressed: _committing || _editableRows.isEmpty ? null : _commitAgentRows,
                  icon: const Icon(Icons.check_circle_outline),
                  label: Text(_committing ? 'Committing...' : 'Confirm Data is Correct & Apply (${_editableRows.length} rows)'),
                ),
                OutlinedButton.icon(
                  onPressed: _editableRows.isEmpty ? null : _downloadConvertedTemplate,
                  icon: const Icon(Icons.download_outlined),
                  label: const Text('Download Clean Viola Template (.xlsx)'),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _kpi(String label, String val, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: ViolaColors.surfaceSubtle,
        borderRadius: BorderRadius.circular(ViolaRadius.sm),
        border: Border.all(color: ViolaColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: ViolaType.caption12),
          const SizedBox(height: 2),
          Text(val, style: ViolaType.amount16(color: color)),
        ],
      ),
    );
  }
}
