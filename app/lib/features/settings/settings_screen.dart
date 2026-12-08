import 'package:flutter/material.dart';
import 'package:viola_shared/viola_shared.dart';
import '../../core/files/save_file.dart';
import '../../core/format/labels.dart';
import '../../core/state/app_state.dart';
import '../../core/theme/viola_theme.dart';
import '../../core/widgets/common_widgets.dart';
import '../../core/widgets/receipt_dialog.dart';

class _Section {
  final String id;
  final String label;
  final IconData icon;
  const _Section(this.id, this.label, this.icon);
}

/// Settings: business details, KPRA, printers, Owner-only Access, offline sync review and Excel templates.
/// Sections the signed-in user may not use are not shown (the API enforces the same rules).
class SettingsScreen extends StatefulWidget {
  final ViolaAppState state;
  const SettingsScreen({super.key, required this.state});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  String _section = '';
  int _lastNavId = 0;

  Map<String, dynamic>? _business;
  List<Map<String, dynamic>> _branches = [];
  List<Map<String, dynamic>> _printers = [];
  List<Map<String, dynamic>> _conflicts = [];
  bool _loading = true;
  String? _loadError;

  // Access (Owner only)
  List<Map<String, dynamic>> _users = [];
  List<Map<String, dynamic>> _catalog = [];
  bool _accessLoading = false;
  String? _accessError;
  int? _accessUserId;
  Set<String> _draftPerms = {};
  bool _draftActive = true;
  bool _accessSaving = false;

  // Business form
  final _bizCtrls = <String, TextEditingController>{
    for (final k in ['name', 'legal_name', 'ntn', 'phone', 'email', 'default_tax_rate', 'receipt_header', 'receipt_footer'])
      k: TextEditingController(),
  };
  bool _bizSaving = false;

  ViolaAppState get s => widget.state;

  List<_Section> get _sections => [
        if (s.hasPerm(Permissions.settingsManage)) const _Section('business', 'Business', Icons.storefront_outlined),
        if (s.hasPerm(Permissions.settingsManage)) const _Section('kpra', 'KPRA connection', Icons.qr_code_2_outlined),
        if (s.hasPerm(Permissions.posPrinterManage)) const _Section('printers', 'Printers', Icons.print_outlined),
        if (s.hasPerm(Permissions.accessManage)) const _Section('access', 'Access', Icons.lock_person_outlined),
        if (s.hasPerm(Permissions.managerApprove)) const _Section('sync', 'Offline sync', Icons.sync_problem_outlined),
        const _Section('templates', 'Excel templates', Icons.table_chart_outlined),
      ];

  @override
  void initState() {
    super.initState();
    _section = _sections.first.id;
    s.navRequest.addListener(_onNav);
    _onNav();
    _load();
  }

  @override
  void dispose() {
    s.navRequest.removeListener(_onNav);
    for (final c in _bizCtrls.values) {
      c.dispose();
    }
    super.dispose();
  }

  void _onNav() {
    final req = s.navRequest.value;
    if (req == null || req.screen != 'settings' || req.id == _lastNavId) return;
    _lastNavId = req.id;
    if (req.section != null && _sections.any((x) => x.id == req.section)) {
      _select(req.section!);
    }
  }

  void _select(String id) {
    if (!mounted) return;
    setState(() => _section = id);
    if (id == 'access' && _users.isEmpty && !_accessLoading) _loadAccess();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _loadError = null;
    });
    try {
      final res = await s.api.get('/api/settings/business');
      _business = res['business'] as Map<String, dynamic>?;
      _branches = (res['branches'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();
      _printers = ((await s.api.get('/api/printers'))['printers'] as List? ?? []).cast<Map<String, dynamic>>();
      if (s.hasPerm(Permissions.managerApprove)) {
        _conflicts = ((await s.api.get('/api/sync/conflicts'))['conflicts'] as List? ?? []).cast<Map<String, dynamic>>();
      }
      final b = _business ?? {};
      for (final e in _bizCtrls.entries) {
        e.value.text = (b[e.key] ?? '').toString();
      }
    } catch (e) {
      _loadError = e.toString();
    } finally {
      if (mounted) setState(() => _loading = false);
    }
    if (_section == 'access' && _users.isEmpty) _loadAccess();
  }

  Future<void> _loadAccess() async {
    setState(() {
      _accessLoading = true;
      _accessError = null;
    });
    try {
      final res = await s.api.get('/api/access/users');
      _users = (res['users'] as List).cast<Map<String, dynamic>>();
      _catalog = (res['catalog'] as List).cast<Map<String, dynamic>>();
      final managers = _users.where((u) => u['role'] == 'manager').toList();
      if (_accessUserId == null && managers.isNotEmpty) _pickUser(managers.first);
      if (_accessUserId != null) {
        final cur = _users.where((u) => u['id'] == _accessUserId).firstOrNull;
        if (cur != null) _pickUser(cur);
      }
    } catch (e) {
      _accessError = e.toString();
    } finally {
      if (mounted) setState(() => _accessLoading = false);
    }
  }

  void _pickUser(Map<String, dynamic> u) {
    _accessUserId = u['id'] as int;
    _draftPerms = ((u['permissions'] as List?) ?? []).map((e) => e.toString()).toSet();
    _draftActive = u['is_active'] == true;
  }

  Future<void> _saveAccess({bool reset = false}) async {
    final id = _accessUserId;
    if (id == null) return;
    setState(() => _accessSaving = true);
    try {
      await s.api.put('/api/access/users/$id', {
        'permissions': reset ? null : _draftPerms.toList(),
        'is_active': _draftActive,
      });
      await _loadAccess();
      if (mounted) {
        showToast(context, reset ? 'Access reset to the Manager default.' : 'Access saved. It applies the next time the Manager opens a screen.');
      }
    } catch (e) {
      if (mounted) showToast(context, e.toString(), isError: true);
    } finally {
      if (mounted) setState(() => _accessSaving = false);
    }
  }

  Future<void> _saveBusiness() async {
    setState(() => _bizSaving = true);
    try {
      final body = <String, dynamic>{
        for (final e in _bizCtrls.entries)
          if (e.key != 'default_tax_rate') e.key: e.value.text.trim(),
      };
      final rate = num.tryParse(_bizCtrls['default_tax_rate']!.text.trim());
      if (rate != null) body['default_tax_rate'] = rate;
      await s.api.put('/api/settings/business', body);
      await _load();
      if (mounted) showToast(context, 'Business details saved.');
    } catch (e) {
      if (mounted) showToast(context, e.toString(), isError: true);
    } finally {
      if (mounted) setState(() => _bizSaving = false);
    }
  }

  Future<void> _editBranchKpra(Map<String, dynamic> br) async {
    String mode = br['kpra_route_mode'] as String? ?? 'windows_utility';
    final ntnCtrl = TextEditingController(text: br['kpra_ntn']?.toString() ?? '');
    final posCtrl = TextEditingController(text: br['kpra_pos_id']?.toString() ?? '');
    final keyCtrl = TextEditingController();
    final utilCtrl = TextEditingController(
      text: br['kpra_utility_url']?.toString() ?? 'http://localhost:3000/api/invoice',
    );

    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlg) => AlertDialog(
          title: Text('KPRA connection: ${br['name']}'),
          content: SizedBox(
            width: 440,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  DropdownButtonFormField<String>(
                    initialValue: mode,
                    isExpanded: true,
                    decoration: const InputDecoration(labelText: 'KPRA submission route'),
                    items: KpraRouteMode.values.map((m) => DropdownMenuItem(value: m.code, child: Text(m.label))).toList(),
                    onChanged: (v) => setDlg(() => mode = v ?? mode),
                  ),
                  const SizedBox(height: ViolaSpace.s12),
                  TextField(controller: ntnCtrl, decoration: const InputDecoration(labelText: 'KPRA NTN')),
                  const SizedBox(height: ViolaSpace.s12),
                  TextField(controller: posCtrl, decoration: const InputDecoration(labelText: 'KPRA POS ID')),
                  const SizedBox(height: ViolaSpace.s12),
                  TextField(
                    controller: keyCtrl,
                    obscureText: true,
                    decoration: const InputDecoration(labelText: 'KPRA API key (leave blank to keep the saved key)'),
                  ),
                  const SizedBox(height: ViolaSpace.s12),
                  TextField(controller: utilCtrl, decoration: const InputDecoration(labelText: 'Windows utility address')),
                ],
              ),
            ),
          ),
          actions: [
            OutlinedButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
            ElevatedButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Save')),
          ],
        ),
      ),
    );
    if (ok == true) {
      try {
        await s.api.put('/api/branches/${br['id']}', {
          'kpra_route_mode': mode,
          'kpra_ntn': ntnCtrl.text.trim(),
          'kpra_pos_id': posCtrl.text.trim(),
          if (keyCtrl.text.trim().isNotEmpty) 'kpra_api_key': keyCtrl.text.trim(),
          'kpra_utility_url': utilCtrl.text.trim(),
        });
        if (mounted) showToast(context, 'KPRA connection saved.');
        _load();
      } catch (e) {
        if (mounted) showToast(context, e.toString(), isError: true);
      }
    }
    ntnCtrl.dispose();
    posCtrl.dispose();
    keyCtrl.dispose();
    utilCtrl.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final sections = _sections;
    final current = sections.any((x) => x.id == _section) ? _section : sections.first.id;
    final phone = isPhoneWidth(context);
    final body = _loading
        ? const Center(child: CircularProgressIndicator())
        : _loadError != null
            ? ErrorRetryPanel(message: _loadError!, onRetry: _load)
            : _buildSection(current);

    final header = Padding(
      padding: EdgeInsets.fromLTRB(pageGutter(context), ViolaSpace.s16, pageGutter(context), ViolaSpace.s12),
      child: PageHeader(
        title: 'Settings',
        subtitle: s.isOwner ? 'Owner settings for this café' : 'Settings available to your account',
      ),
    );

    if (phone) {
      return Column(
        children: [
          header,
          Padding(
            padding: EdgeInsets.symmetric(horizontal: pageGutter(context)),
            child: DropdownButtonFormField<String>(
              initialValue: current,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Section'),
              items: [for (final x in sections) DropdownMenuItem(value: x.id, child: Text(x.label))],
              onChanged: (v) => v == null ? null : _select(v),
            ),
          ),
          const SizedBox(height: ViolaSpace.s12),
          Expanded(child: body),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        header,
        Expanded(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 224,
                child: ListView(
                  padding: EdgeInsets.fromLTRB(pageGutter(context), ViolaSpace.s4, ViolaSpace.s8, ViolaSpace.s16),
                  children: [
                    for (final x in sections)
                      _LocalNavTile(
                        icon: x.icon,
                        label: x.label,
                        selected: x.id == current,
                        onTap: () => _select(x.id),
                      ),
                  ],
                ),
              ),
              const VerticalDivider(width: 1),
              Expanded(child: body),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildSection(String id) {
    final pad = EdgeInsets.fromLTRB(pageGutter(context), ViolaSpace.s4, pageGutter(context), ViolaSpace.s24);
    switch (id) {
      case 'business':
        return ListView(padding: pad, children: [_businessPanel()]);
      case 'kpra':
        return ListView(padding: pad, children: [_kpraPanel()]);
      case 'printers':
        return ListView(padding: pad, children: [_printersPanel()]);
      case 'access':
        return _accessPanel(pad);
      case 'sync':
        return ListView(padding: pad, children: [_syncPanel()]);
      default:
        return ListView(padding: pad, children: [_templatesPanel()]);
    }
  }

  Widget _businessPanel() {
    Widget field(String key, String label, {int lines = 1, bool numeric = false}) => Padding(
          padding: const EdgeInsets.only(bottom: ViolaSpace.s12),
          child: TextField(
            controller: _bizCtrls[key],
            minLines: lines,
            maxLines: lines,
            keyboardType: numeric ? const TextInputType.numberWithOptions(decimal: true) : null,
            decoration: InputDecoration(labelText: label),
          ),
        );
    return ViolaPanel(
      title: 'Business details',
      trailing: Text('PKR • Asia/Karachi (PKT)', style: ViolaType.caption12.copyWith(color: ViolaColors.muted)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          field('name', 'Café name'),
          field('legal_name', 'Legal name'),
          field('ntn', 'NTN'),
          field('phone', 'Phone'),
          field('email', 'Email'),
          field('default_tax_rate', 'Sales tax rate (%)', numeric: true),
          field('receipt_header', 'Receipt header', lines: 2),
          field('receipt_footer', 'Receipt footer', lines: 2),
          Align(
            alignment: Alignment.centerLeft,
            child: ElevatedButton.icon(
              onPressed: _bizSaving ? null : _saveBusiness,
              icon: _bizSaving
                  ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                  : const Icon(Icons.save_outlined, size: 20),
              label: Text(_bizSaving ? 'Saving…' : 'Save business details'),
            ),
          ),
        ],
      ),
    );
  }

  Widget _kpraPanel() {
    if (_branches.isEmpty) {
      return const EmptyStatePanel(icon: Icons.inbox_outlined, title: 'No branches yet', message: 'Add a branch before connecting KPRA.');
    }
    return ViolaPanel(
      title: 'KPRA connection by branch',
      child: Column(
        children: [
          for (var i = 0; i < _branches.length; i++) ...[
            if (i > 0) const Divider(),
            ListTile(
              contentPadding: EdgeInsets.zero,
              minVerticalPadding: ViolaSpace.s8,
              title: Text('${_branches[i]['name']} (${_branches[i]['code']})', style: ViolaType.body16Semi),
              subtitle: Text(
                'Route: ${prettyCode(_branches[i]['kpra_route_mode'])} • POS ID: ${_branches[i]['kpra_pos_id'] ?? '-'} • '
                'API key: ${_branches[i]['kpra_key_configured'] == true ? 'saved on the server' : 'not set'}',
                style: ViolaType.body14.copyWith(color: ViolaColors.muted),
              ),
              trailing: OutlinedButton(onPressed: () => _editBranchKpra(_branches[i]), child: const Text('Edit')),
            ),
          ],
        ],
      ),
    );
  }

  Widget _printersPanel() {
    if (_printers.isEmpty) {
      return const EmptyStatePanel(icon: Icons.inbox_outlined, title: 'No printers set up', message: 'Receipt and kitchen printers appear here once added.');
    }
    return ViolaPanel(
      title: 'Receipt and kitchen printers (58 mm and 80 mm)',
      child: Column(
        children: [
          for (var i = 0; i < _printers.length; i++) ...[
            if (i > 0) const Divider(),
            ListTile(
              contentPadding: EdgeInsets.zero,
              minVerticalPadding: ViolaSpace.s8,
              title: Text('${_printers[i]['name']} • ${_printers[i]['paper_width_mm']} mm', style: ViolaType.body16Semi),
              subtitle: Text(
                '${prettyCode(_printers[i]['role'])} • Station: ${_printers[i]['station']} • '
                '${_printers[i]['connection_type'] == 'simulated' ? 'Simulated (no paper)' : '${prettyCode(_printers[i]['connection_type'])} ${_printers[i]['host']}:${_printers[i]['port']}'}',
                style: ViolaType.body14.copyWith(color: ViolaColors.muted),
              ),
              trailing: OutlinedButton.icon(
                onPressed: () => _testPrinter(_printers[i]),
                icon: const Icon(Icons.print_outlined, size: 20),
                label: const Text('Test print'),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Future<void> _testPrinter(Map<String, dynamic> p) async {
    try {
      final r = await s.api.post('/api/printers/${p['id']}/test');
      final job = r['print_job'] as Map<String, dynamic>;
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (_) => ReceiptStatusDialog(
          state: s,
          title: 'Test print: ${p['name']}',
          receiptText: job['payload_text'].toString(),
          printJob: job,
        ),
      );
      _load();
    } catch (e) {
      if (mounted) showToast(context, 'Test print failed: $e', isError: true);
    }
  }

  Widget _syncPanel() {
    if (_conflicts.isEmpty) {
      return const EmptyStatePanel(icon: Icons.inbox_outlined, title: 'No sync conflicts', message: 'Sales made offline were saved without clashes.');
    }
    return ViolaPanel(
      title: 'Offline sales needing review',
      child: Column(
        children: [
          for (var i = 0; i < _conflicts.length; i++) ...[
            if (i > 0) const Divider(),
            ListTile(
              contentPadding: EdgeInsets.zero,
              minVerticalPadding: ViolaSpace.s8,
              title: Text(prettyCode(_conflicts[i]['conflict_type']), style: ViolaType.body16Semi),
              subtitle: Text(_conflicts[i]['summary'].toString(), style: ViolaType.body14.copyWith(color: ViolaColors.muted)),
              trailing: _conflicts[i]['status'] == 'open'
                  ? ElevatedButton(
                      onPressed: () async {
                        try {
                          await s.api.post('/api/sync/conflicts/${_conflicts[i]['id']}/resolve', {'resolution_note': 'Reviewed by manager'});
                          if (mounted) showToast(context, 'Conflict marked as reviewed.');
                          _load();
                        } catch (e) {
                          if (mounted) showToast(context, e.toString(), isError: true);
                        }
                      },
                      child: const Text('Mark reviewed'),
                    )
                  : StatusPill.fromStatus(_conflicts[i]['status'].toString()),
            ),
          ],
        ],
      ),
    );
  }

  Widget _templatesPanel() {
    const templates = [
      ('menu', 'Menu'),
      ('recipes', 'Recipes'),
      ('supplier_invoice', 'Supplier invoices'),
      ('opening_stock', 'Opening stock'),
      ('opening_supplier_balances', 'Opening supplier balances'),
    ];
    return ViolaPanel(
      title: 'Excel templates',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Download a blank template, fill it in, then upload it under Purchasing → Excel imports.',
            style: ViolaType.body14.copyWith(color: ViolaColors.muted),
          ),
          const SizedBox(height: ViolaSpace.s12),
          Wrap(
            spacing: ViolaSpace.s8,
            runSpacing: ViolaSpace.s8,
            children: [
              for (final t in templates)
                OutlinedButton.icon(
                  onPressed: () async {
                    try {
                      final bytes = await s.api.getBytes('/api/templates/${t.$1}');
                      final msg = await saveBytesAs('${t.$1}.xlsx', bytes);
                      if (mounted && msg != null) showToast(context, msg);
                    } catch (e) {
                      if (mounted) showToast(context, 'Could not download: $e', isError: true);
                    }
                  },
                  icon: const Icon(Icons.download_outlined, size: 20),
                  label: Text(t.$2),
                ),
            ],
          ),
        ],
      ),
    );
  }

  // ---------------------------------------------------------------- Access

  Widget _accessPanel(EdgeInsets pad) {
    if (_accessLoading && _users.isEmpty) return const Center(child: CircularProgressIndicator());
    if (_accessError != null) return ErrorRetryPanel(message: _accessError!, onRetry: _loadAccess);
    if (_users.isEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _users.isEmpty && !_accessLoading && _accessError == null) _loadAccess();
      });
      return const Center(child: CircularProgressIndicator());
    }
    final managers = _users.where((u) => u['role'] == 'manager').toList();
    final owners = _users.where((u) => u['role'] == 'owner').toList();
    final inactive = _users.where((u) => u['role'] != 'manager' && u['role'] != 'owner').toList();
    final selected = managers.where((u) => u['id'] == _accessUserId).firstOrNull;
    final phone = isPhoneWidth(context);

    final userList = ViolaPanel(
      title: 'Accounts',
      padding: EdgeInsets.zero,
      child: Column(
        children: [
          for (final u in owners)
            ListTile(
              minTileHeight: 56,
              title: Text(u['full_name'].toString(), style: ViolaType.body16Semi),
              subtitle: Text('Owner • full access', style: ViolaType.body14.copyWith(color: ViolaColors.muted)),
              trailing: const StatusPill(label: 'Active', fg: ViolaColors.success, bg: ViolaColors.successBg, borderColor: ViolaColors.successBorder),
            ),
          for (final u in managers) ...[
            const Divider(height: 1),
            ListTile(
              minTileHeight: 56,
              selected: u['id'] == _accessUserId,
              selectedTileColor: ViolaColors.primaryTint,
              title: Text(u['full_name'].toString(), style: ViolaType.body16Semi),
              subtitle: Text(
                'Manager • ${u['permissions_customized'] == true ? 'Custom access' : 'Default access'}',
                style: ViolaType.body14.copyWith(color: ViolaColors.muted),
              ),
              trailing: u['is_active'] == true
                  ? const StatusPill(label: 'Active', fg: ViolaColors.success, bg: ViolaColors.successBg, borderColor: ViolaColors.successBorder)
                  : const StatusPill(label: 'Turned off', fg: ViolaColors.danger, bg: ViolaColors.dangerBg, borderColor: ViolaColors.dangerBorder),
              onTap: () => setState(() => _pickUser(u)),
            ),
          ],
          if (inactive.isNotEmpty) ...[
            const Divider(height: 1),
            Padding(
              padding: const EdgeInsets.all(ViolaSpace.s16),
              child: Text(
                '${inactive.length} older account${inactive.length == 1 ? '' : 's'} (${inactive.map((u) => u['role_label']).toSet().join(', ')}) cannot sign in. Only Owner and Manager are used.',
                style: ViolaType.body14.copyWith(color: ViolaColors.muted),
              ),
            ),
          ],
        ],
      ),
    );

    final editor = selected == null
        ? const EmptyStatePanel(icon: Icons.inbox_outlined, title: 'No Manager accounts', message: 'Create a Manager account first. Only Managers have adjustable access.')
        : ViolaPanel(
            title: 'What ${selected['full_name']} can do',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Can sign in', style: ViolaType.body16Semi),
                  subtitle: Text(
                    _draftActive ? 'This Manager can use the app.' : 'Signed out and blocked until turned on again.',
                    style: ViolaType.body14.copyWith(color: ViolaColors.muted),
                  ),
                  value: _draftActive,
                  onChanged: (v) => setState(() => _draftActive = v),
                ),
                const Divider(),
                for (final g in _catalog) ...[
                  Padding(
                    padding: const EdgeInsets.only(top: ViolaSpace.s12, bottom: ViolaSpace.s4),
                    child: Text(g['label'].toString(), style: ViolaType.body16Bold),
                  ),
                  for (final item in (g['items'] as List).cast<Map<String, dynamic>>())
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      controlAffinity: ListTileControlAffinity.leading,
                      dense: false,
                      title: Text(item['label'].toString(), style: ViolaType.body14),
                      value: _draftPerms.contains(item['key']),
                      onChanged: (v) => setState(() {
                        if (v == true) {
                          _draftPerms.add(item['key'].toString());
                        } else {
                          _draftPerms.remove(item['key'].toString());
                        }
                      }),
                    ),
                ],
                const SizedBox(height: ViolaSpace.s16),
                Wrap(
                  spacing: ViolaSpace.s8,
                  runSpacing: ViolaSpace.s8,
                  children: [
                    ElevatedButton.icon(
                      onPressed: _accessSaving ? null : () => _saveAccess(),
                      icon: _accessSaving
                          ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                          : const Icon(Icons.save_outlined, size: 20),
                      label: Text(_accessSaving ? 'Saving…' : 'Save access'),
                    ),
                    OutlinedButton(
                      onPressed: _accessSaving ? null : () => _saveAccess(reset: true),
                      child: const Text('Reset to default'),
                    ),
                  ],
                ),
                const SizedBox(height: ViolaSpace.s8),
                Text(
                  'Menu viewing and own attendance are always on. Business settings, KPRA connection, printer setup, accounting entries and this Access page stay Owner-only.',
                  style: ViolaType.caption12.copyWith(color: ViolaColors.muted),
                ),
              ],
            ),
          );

    return ListView(
      padding: pad,
      children: [
        Text(
          'The Owner decides what each Manager can open and do. Changes are checked by the server on every request and are recorded in the audit trail.',
          style: ViolaType.body14.copyWith(color: ViolaColors.muted),
        ),
        const SizedBox(height: ViolaSpace.s16),
        if (phone) ...[userList, const SizedBox(height: ViolaSpace.s16), editor]
        else
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(width: 340, child: userList),
              const SizedBox(width: ViolaSpace.s16),
              Expanded(child: editor),
            ],
          ),
      ],
    );
  }
}

class _LocalNavTile extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool selected;
  final VoidCallback onTap;
  const _LocalNavTile({required this.icon, required this.label, required this.selected, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: ViolaSpace.s4),
      child: Material(
        color: selected ? ViolaColors.primaryTint : Colors.transparent,
        borderRadius: BorderRadius.circular(ViolaRadius.md),
        child: InkWell(
          borderRadius: BorderRadius.circular(ViolaRadius.md),
          onTap: onTap,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 48),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: ViolaSpace.s12),
              child: Row(
                children: [
                  Icon(icon, size: 20, color: selected ? ViolaColors.primary : ViolaColors.muted),
                  const SizedBox(width: ViolaSpace.s12),
                  Expanded(
                    child: Text(
                      label,
                      style: selected ? ViolaType.body14Bold.copyWith(color: ViolaColors.primary) : ViolaType.body14Semi,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
