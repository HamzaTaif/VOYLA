import 'dart:async';
import 'package:flutter/material.dart';
import 'package:viola_shared/viola_shared.dart';
import '../../core/files/save_file.dart';
import '../../core/format/labels.dart';
import '../../core/state/app_state.dart';
import '../../core/theme/viola_theme.dart';
import '../../core/widgets/common_widgets.dart';
import '../../core/widgets/receipt_dialog.dart';
import '../tables/screen_controls.dart' show showViolaForm, errorText;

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
  int _lastTick = 0;
  Timer? _tickDebounce;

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
    for (final k in [
      'name',
      'legal_name',
      'ntn',
      'strn',
      'phone',
      'email',
      'default_tax_rate',
      'loyalty_earn_pkr_per_point',
      'loyalty_redeem_pkr_per_point',
      'receipt_header',
      'receipt_footer',
    ])
      k: TextEditingController(),
  };
  bool _bizSaving = false;
  bool _accessFetched = false;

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
    _lastTick = s.realtimeTick;
    s.addListener(_onAppState);
    s.navRequest.addListener(_onNav);
    _onNav();
    _load();
  }

  @override
  void dispose() {
    _tickDebounce?.cancel();
    s.removeListener(_onAppState);
    s.navRequest.removeListener(_onNav);
    for (final c in _bizCtrls.values) {
      c.dispose();
    }
    super.dispose();
  }

  void _onAppState() {
    if (!mounted) return;
    if (s.realtimeTick != _lastTick) {
      _lastTick = s.realtimeTick;
      final ev = s.lastRealtimeEvent;
      if (ev == 'settings.updated' || ev == 'staff.updated' || ev == 'order.completed' || ev == null) {
        _tickDebounce?.cancel();
        _tickDebounce = Timer(const Duration(seconds: 1), () {
          if (mounted) _load(silent: true);
        });
      }
    }
    setState(() {});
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

  Future<void> _load({bool silent = false}) async {
    if (!silent) {
      setState(() {
        _loading = true;
        _loadError = null;
      });
    }
    try {
      final bizFut = s.api.get('/api/settings/business');
      final printersFut = s.api.get('/api/printers');
      final conflictsFut = s.hasPerm(Permissions.managerApprove)
          ? s.api.get('/api/sync/conflicts')
          : Future.value(<String, dynamic>{'conflicts': []});

      final res = await bizFut;
      final printersRes = await printersFut;
      final conflictsRes = await conflictsFut;

      final prevBiz = _business ?? {};
      _business = res['business'] as Map<String, dynamic>?;
      _branches = (res['branches'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();
      _printers = (printersRes['printers'] as List? ?? []).cast<Map<String, dynamic>>();
      _conflicts = (conflictsRes['conflicts'] as List? ?? []).cast<Map<String, dynamic>>();
      final b = _business ?? {};
      for (final e in _bizCtrls.entries) {
        // Don't overwrite fields while the user has unsaved edits in them during background sync.
        final prevVal = (prevBiz[e.key] ?? '').toString();
        if (!silent || e.value.text == prevVal) {
          e.value.text = (b[e.key] ?? '').toString();
        }
      }
    } catch (e) {
      if (!silent) _loadError = e.toString();
    } finally {
      if (mounted) setState(() => _loading = false);
    }
    if (_section == 'access' && (_users.isEmpty || silent)) _loadAccess();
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
      _accessFetched = true;
      if (mounted) setState(() => _accessLoading = false);
    }
  }

  void _pickUser(Map<String, dynamic> u) {
    _accessUserId = u['id'] as int;
    _draftPerms = ((u['permissions'] as List?) ?? [])
        .map((e) => e.toString())
        .where((k) => !Permissions.alwaysOn.contains(k))
        .toSet();
    _draftActive = u['is_active'] == true;
  }

  Future<void> _saveAccess({bool reset = false}) async {
    final id = _accessUserId;
    if (id == null) return;
    setState(() => _accessSaving = true);
    try {
      final cleanPerms = _draftPerms.where((k) => !Permissions.alwaysOn.contains(k)).toList();
      await s.api.put('/api/access/users/$id', {
        'permissions': reset ? null : cleanPerms,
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
    final rate = num.tryParse(_bizCtrls['default_tax_rate']!.text.trim());
    if (rate == null || rate < 0 || rate > 100) {
      showToast(context, 'Enter a valid sales tax rate (0–100%).', isError: true);
      return;
    }
    final earn = int.tryParse(_bizCtrls['loyalty_earn_pkr_per_point']!.text.trim());
    final redeem = int.tryParse(_bizCtrls['loyalty_redeem_pkr_per_point']!.text.trim());
    setState(() => _bizSaving = true);
    try {
      const numericKeys = {
        'default_tax_rate',
        'loyalty_earn_pkr_per_point',
        'loyalty_redeem_pkr_per_point',
      };
      final body = <String, dynamic>{
        for (final e in _bizCtrls.entries)
          if (!numericKeys.contains(e.key)) e.key: e.value.text.trim(),
        'default_tax_rate': rate,
        if (earn != null && earn > 0) 'loyalty_earn_pkr_per_point': earn,
        if (redeem != null && redeem > 0) 'loyalty_redeem_pkr_per_point': redeem,
      };
      await s.api.put('/api/settings/business', body);
      await _load();
      if (mounted) showToast(context, 'Business details saved.');
    } catch (e) {
      if (mounted) showToast(context, e.toString(), isError: true);
    } finally {
      if (mounted) setState(() => _bizSaving = false);
    }
  }

  Future<void> _addBranch() async {
    final codeCtrl = TextEditingController();
    final nameCtrl = TextEditingController();
    final cityCtrl = TextEditingController(text: 'Peshawar');
    final addrCtrl = TextEditingController();
    final phoneCtrl = TextEditingController();
    final taxCtrl = TextEditingController(text: (_business?['default_tax_rate'] ?? '16').toString());

    final ok = await showViolaForm(
      context,
      title: 'Add branch',
      subtitle: 'Create a new café location.',
      confirmLabel: 'Add branch',
      fullScreenOnPhone: true,
      builder: (_, __, submit) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: codeCtrl,
            autofocus: true,
            textCapitalization: TextCapitalization.characters,
            textInputAction: TextInputAction.next,
            decoration: const InputDecoration(labelText: 'Branch code (e.g. ISB-F6)'),
          ),
          const SizedBox(height: ViolaSpace.s12),
          TextField(
            controller: nameCtrl,
            textInputAction: TextInputAction.next,
            decoration: const InputDecoration(labelText: 'Branch name'),
          ),
          const SizedBox(height: ViolaSpace.s12),
          TextField(
            controller: cityCtrl,
            textInputAction: TextInputAction.next,
            decoration: const InputDecoration(labelText: 'City'),
          ),
          const SizedBox(height: ViolaSpace.s12),
          TextField(
            controller: addrCtrl,
            textInputAction: TextInputAction.next,
            decoration: const InputDecoration(labelText: 'Address (optional)'),
          ),
          const SizedBox(height: ViolaSpace.s12),
          TextField(
            controller: phoneCtrl,
            keyboardType: TextInputType.phone,
            textInputAction: TextInputAction.next,
            decoration: const InputDecoration(labelText: 'Phone (optional)'),
          ),
          const SizedBox(height: ViolaSpace.s12),
          TextField(
            controller: taxCtrl,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => submit(),
            decoration: const InputDecoration(labelText: 'Sales tax rate (%)'),
          ),
        ],
      ),
      onSubmit: () async {
        if (codeCtrl.text.trim().isEmpty || nameCtrl.text.trim().isEmpty) {
          return 'Branch code and name are required.';
        }
        final tax = num.tryParse(taxCtrl.text.trim());
        if (tax == null || tax < 0 || tax > 100) {
          return 'Sales tax rate must be between 0 and 100.';
        }
        await s.api.post('/api/branches', {
          'code': codeCtrl.text.trim().toUpperCase(),
          'name': nameCtrl.text.trim(),
          'city': cityCtrl.text.trim(),
          'address': addrCtrl.text.trim(),
          'phone': phoneCtrl.text.trim(),
          'tax_rate': tax,
          'kpra_route_mode': 'simulator',
        });
        await s.refreshSession();
        return null;
      },
    );
    codeCtrl.dispose();
    nameCtrl.dispose();
    cityCtrl.dispose();
    addrCtrl.dispose();
    phoneCtrl.dispose();
    taxCtrl.dispose();
    if (ok && mounted) {
      showToast(context, 'Branch added.');
      await _load();
    }
  }

  Future<void> _editBranchKpra(Map<String, dynamic> br) async {
    String mode = br['kpra_route_mode'] as String? ?? 'simulator';
    bool kpraEnabled = br['kpra_enabled'] != false;
    var obscureKey = true;
    final nameCtrl = TextEditingController(text: br['name']?.toString() ?? '');
    final addrCtrl = TextEditingController(text: br['address']?.toString() ?? '');
    final phoneCtrl = TextEditingController(text: br['phone']?.toString() ?? '');
    final taxCtrl = TextEditingController(text: br['tax_rate']?.toString() ?? '16');
    final ntnCtrl = TextEditingController(text: br['kpra_ntn']?.toString() ?? '');
    final posCtrl = TextEditingController(text: br['kpra_pos_id']?.toString() ?? '');
    final keyCtrl = TextEditingController();
    final savedUtil = (br['kpra_utility_url']?.toString() ?? '').trim();
    final utilCtrl = TextEditingController(
      text: savedUtil.isEmpty ? 'http://localhost:3000/api/invoice' : savedUtil,
    );

    final ok = await showViolaForm(
      context,
      title: 'Branch & KPRA: ${br['name']}',
      confirmLabel: 'Save changes',
      fullScreenOnPhone: true,
      builder: (_, refresh, submit) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(controller: nameCtrl, textInputAction: TextInputAction.next, decoration: const InputDecoration(labelText: 'Branch name')),
          const SizedBox(height: ViolaSpace.s12),
          TextField(controller: addrCtrl, textInputAction: TextInputAction.next, decoration: const InputDecoration(labelText: 'Address (optional)')),
          const SizedBox(height: ViolaSpace.s12),
          TextField(controller: phoneCtrl, keyboardType: TextInputType.phone, textInputAction: TextInputAction.next, decoration: const InputDecoration(labelText: 'Phone (optional)')),
          const SizedBox(height: ViolaSpace.s12),
          TextField(
            controller: taxCtrl,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            textInputAction: TextInputAction.next,
            decoration: const InputDecoration(labelText: 'Tax rate (%)'),
          ),
          const SizedBox(height: ViolaSpace.s8),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('KPRA tax invoicing enabled'),
            value: kpraEnabled,
            onChanged: (v) {
              kpraEnabled = v;
              refresh();
            },
          ),
          if (kpraEnabled) ...[
            const SizedBox(height: ViolaSpace.s8),
            DropdownButtonFormField<String>(
              initialValue: KpraRouteMode.values.any((m) => m.code == mode) ? mode : 'simulator',
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'KPRA submission route'),
              items: KpraRouteMode.values.map((m) => DropdownMenuItem(value: m.code, child: Text(m.label))).toList(),
              onChanged: (v) {
                mode = v ?? mode;
                refresh();
              },
            ),
            if (mode != 'simulator') ...[
              const SizedBox(height: ViolaSpace.s12),
              TextField(controller: ntnCtrl, textInputAction: TextInputAction.next, decoration: const InputDecoration(labelText: 'KPRA NTN')),
              const SizedBox(height: ViolaSpace.s12),
              TextField(controller: posCtrl, textInputAction: TextInputAction.next, decoration: const InputDecoration(labelText: 'KPRA POS ID')),
              const SizedBox(height: ViolaSpace.s12),
              TextField(
                controller: keyCtrl,
                obscureText: obscureKey,
                textInputAction: mode == 'windows_utility' ? TextInputAction.next : TextInputAction.done,
                decoration: InputDecoration(
                  labelText: 'KPRA API key (leave blank to keep saved key)',
                  suffixIcon: IconButton(
                    tooltip: obscureKey ? 'Show key' : 'Hide key',
                    onPressed: () {
                      obscureKey = !obscureKey;
                      refresh();
                    },
                    icon: Icon(obscureKey ? Icons.visibility_outlined : Icons.visibility_off_outlined),
                  ),
                ),
              ),
            ],
            if (mode == 'windows_utility') ...[
              const SizedBox(height: ViolaSpace.s12),
              TextField(
                controller: utilCtrl,
                textInputAction: TextInputAction.done,
                onSubmitted: (_) => submit(),
                decoration: const InputDecoration(labelText: 'Windows utility address'),
              ),
            ],
          ],
        ],
      ),
      onSubmit: () async {
        if (nameCtrl.text.trim().isEmpty) return 'Branch name is required.';
        final tax = num.tryParse(taxCtrl.text.trim());
        if (tax == null || tax < 0 || tax > 100) return 'Tax rate must be between 0 and 100.';
        await s.api.put('/api/branches/${br['id']}', {
          'name': nameCtrl.text.trim(),
          'address': addrCtrl.text.trim(),
          'phone': phoneCtrl.text.trim(),
          'tax_rate': tax,
          'kpra_enabled': kpraEnabled,
          'kpra_route_mode': mode,
          'kpra_ntn': ntnCtrl.text.trim(),
          'kpra_pos_id': posCtrl.text.trim(),
          if (keyCtrl.text.trim().isNotEmpty) 'kpra_api_key': keyCtrl.text.trim(),
          'kpra_utility_url': utilCtrl.text.trim(),
        });
        await s.refreshSession();
        return null;
      },
    );
    nameCtrl.dispose();
    addrCtrl.dispose();
    phoneCtrl.dispose();
    taxCtrl.dispose();
    ntnCtrl.dispose();
    posCtrl.dispose();
    keyCtrl.dispose();
    utilCtrl.dispose();
    if (ok && mounted) {
      showToast(context, 'Branch and KPRA settings saved.');
      _load();
    }
  }

  Future<void> _openPrinterForm([Map<String, dynamic>? existing]) async {
    final editing = existing != null;
    final nameCtrl = TextEditingController(text: existing?['name']?.toString() ?? '');
    final hostCtrl = TextEditingController(text: existing?['host']?.toString() ?? '192.168.1.50');
    final portCtrl = TextEditingController(text: (existing?['port'] ?? 9100).toString());
    final devCtrl = TextEditingController(text: existing?['device_name']?.toString() ?? '');
    String role = existing?['role']?.toString() ?? 'receipt';
    String station = existing?['station']?.toString() ?? 'all';
    int width = toInt(existing?['paper_width_mm'], 80);
    String conn = existing?['connection_type']?.toString() ?? 'network';
    bool isDef = existing?['is_default'] == true;

    final ok = await showViolaForm(
      context,
      title: editing ? 'Edit printer' : 'Add printer',
      confirmLabel: 'Save printer',
      fullScreenOnPhone: true,
      builder: (_, refresh, submit) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: nameCtrl,
            autofocus: true,
            textInputAction: TextInputAction.next,
            decoration: const InputDecoration(labelText: 'Printer name'),
          ),
          const SizedBox(height: ViolaSpace.s12),
          DropdownButtonFormField<String>(
            initialValue: role,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'Role'),
            items: const [
              DropdownMenuItem(value: 'receipt', child: Text('Customer receipt')),
              DropdownMenuItem(value: 'kitchen', child: Text('Kitchen ticket')),
            ],
            onChanged: (v) {
              role = v ?? 'receipt';
              refresh();
            },
          ),
          const SizedBox(height: ViolaSpace.s12),
          DropdownButtonFormField<String>(
            initialValue: station,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'Station'),
            items: const [
              DropdownMenuItem(value: 'all', child: Text('All stations')),
              DropdownMenuItem(value: 'espresso_bar', child: Text('Espresso bar')),
              DropdownMenuItem(value: 'hot_kitchen', child: Text('Hot kitchen')),
              DropdownMenuItem(value: 'bakery', child: Text('Bakery')),
            ],
            onChanged: (v) {
              station = v ?? 'all';
              refresh();
            },
          ),
          const SizedBox(height: ViolaSpace.s12),
          DropdownButtonFormField<int>(
            initialValue: width == 58 ? 58 : 80,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'Paper width'),
            items: const [
              DropdownMenuItem(value: 80, child: Text('80 mm')),
              DropdownMenuItem(value: 58, child: Text('58 mm')),
            ],
            onChanged: (v) {
              width = v ?? 80;
              refresh();
            },
          ),
          const SizedBox(height: ViolaSpace.s12),
          DropdownButtonFormField<String>(
            initialValue: conn,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'Connection type'),
            items: const [
              DropdownMenuItem(value: 'network', child: Text('Network TCP/IP')),
              DropdownMenuItem(value: 'windows_spooler', child: Text('Windows printer')),
              DropdownMenuItem(value: 'simulated', child: Text('Simulated (no paper)')),
            ],
            onChanged: (v) {
              conn = v ?? 'network';
              refresh();
            },
          ),
          if (conn == 'network') ...[
            const SizedBox(height: ViolaSpace.s12),
            TextField(controller: hostCtrl, textInputAction: TextInputAction.next, decoration: const InputDecoration(labelText: 'Printer IP address')),
            const SizedBox(height: ViolaSpace.s12),
            TextField(
              controller: portCtrl,
              keyboardType: TextInputType.number,
              textInputAction: TextInputAction.done,
              decoration: const InputDecoration(labelText: 'Port (usually 9100)'),
            ),
          ],
          if (conn == 'windows_spooler') ...[
            const SizedBox(height: ViolaSpace.s12),
            TextField(
              controller: devCtrl,
              textInputAction: TextInputAction.done,
              onSubmitted: (_) => submit(),
              decoration: const InputDecoration(labelText: 'Windows printer name'),
            ),
          ],
          const SizedBox(height: ViolaSpace.s8),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Default printer for this role'),
            value: isDef,
            onChanged: (v) {
              isDef = v;
              refresh();
            },
          ),
        ],
      ),
      onSubmit: () async {
        if (nameCtrl.text.trim().isEmpty) return 'Printer name is required.';
        if (conn == 'network' && hostCtrl.text.trim().isEmpty) return 'Enter the printer IP address.';
        if (conn == 'windows_spooler' && devCtrl.text.trim().isEmpty) return 'Enter the Windows printer name.';
        final body = {
          'branch_id': s.activeBranchId,
          'name': nameCtrl.text.trim(),
          'role': role,
          'station': station,
          'paper_width_mm': width,
          'connection_type': conn,
          'host': hostCtrl.text.trim(),
          'port': int.tryParse(portCtrl.text.trim()) ?? 9100,
          'device_name': devCtrl.text.trim(),
          'is_default': isDef,
        };
        if (editing) {
          await s.api.put('/api/printers/${existing['id']}', body);
        } else {
          await s.api.post('/api/printers', body);
        }
        return null;
      },
    );
    nameCtrl.dispose();
    hostCtrl.dispose();
    portCtrl.dispose();
    devCtrl.dispose();
    if (ok && mounted) {
      showToast(context, editing ? 'Printer updated.' : 'Printer added.');
      await _load();
    }
  }

  Future<void> _deletePrinter(Map<String, dynamic> p) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Remove ${p['name']}?'),
        content: const Text('This removes the printer configuration.'),
        actions: [
          OutlinedButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: ViolaColors.danger, foregroundColor: Colors.white),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    try {
      await s.api.delete('/api/printers/${p['id']}');
      await _load();
      if (mounted) showToast(context, 'Printer removed.');
    } catch (e) {
      if (mounted) showToast(context, errorText(e), isError: true);
    }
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
    return Align(
      alignment: Alignment.topLeft,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 640),
        child: ViolaPanel(
          title: 'Business details',
          trailing: Text('PKR • Pakistan time (PKT)', style: ViolaType.caption12.copyWith(color: ViolaColors.muted)),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              field('name', 'Business name'),
              field('legal_name', 'Legal name'),
              field('ntn', 'NTN (National Tax Number)'),
              field('strn', 'STRN (Sales Tax Registration Number)'),
              field('phone', 'Phone'),
              field('email', 'Email'),
              field('default_tax_rate', 'Sales tax rate (%)', numeric: true),
              field('loyalty_earn_pkr_per_point', 'PKR spent per loyalty point earned', numeric: true),
              field('loyalty_redeem_pkr_per_point', 'PKR value per loyalty point redeemed', numeric: true),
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
        ),
      ),
    );
  }

  Widget _kpraPanel() {
    if (_branches.isEmpty) {
      return EmptyStatePanel(
        icon: Icons.inbox_outlined,
        title: 'No branches yet',
        message: 'Add a branch before connecting KPRA.',
        actionLabel: 'Add branch',
        onAction: _addBranch,
      );
    }
    final phone = isPhoneWidth(context);
    return ViolaPanel(
      title: 'Branches & KPRA',
      trailing: ElevatedButton.icon(
        onPressed: _addBranch,
        icon: const Icon(Icons.add_outlined, size: 18),
        label: Text(phone ? 'Add' : 'Add branch'),
      ),
      child: Column(
        children: [
          for (var i = 0; i < _branches.length; i++) ...[
            if (i > 0) const Divider(),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: ViolaSpace.s8),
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
                            Text('${_branches[i]['name']} (${_branches[i]['code']})', style: ViolaType.body16Semi),
                            const SizedBox(height: ViolaSpace.s4),
                            Text(
                              'Tax: ${_branches[i]['tax_rate']}% • Route: ${prettyCode(_branches[i]['kpra_route_mode'])} • '
                              'POS ID: ${(_branches[i]['kpra_pos_id'] ?? '').toString().trim().isEmpty ? 'Not set' : _branches[i]['kpra_pos_id']} • '
                              'API key: ${_branches[i]['kpra_key_configured'] == true ? 'Saved' : 'Not set'}',
                              style: ViolaType.body14.copyWith(color: ViolaColors.muted),
                            ),
                          ],
                        ),
                      ),
                      if (!phone) ...[
                        const SizedBox(width: ViolaSpace.s12),
                        OutlinedButton(onPressed: () => _editBranchKpra(_branches[i]), child: const Text('Edit')),
                      ],
                    ],
                  ),
                  if (phone) ...[
                    const SizedBox(height: ViolaSpace.s8),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: OutlinedButton(onPressed: () => _editBranchKpra(_branches[i]), child: const Text('Edit branch & KPRA')),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _printersPanel() {
    if (_printers.isEmpty) {
      return EmptyStatePanel(
        icon: Icons.inbox_outlined,
        title: 'No printers set up',
        message: 'Receipt and kitchen printers appear here once added.',
        actionLabel: 'Add printer',
        onAction: () => _openPrinterForm(),
      );
    }
    final phone = isPhoneWidth(context);
    return ViolaPanel(
      title: phone ? 'Printers (58/80 mm)' : 'Receipt and kitchen printers (58 mm and 80 mm)',
      trailing: ElevatedButton.icon(
        onPressed: () => _openPrinterForm(),
        icon: const Icon(Icons.add_outlined, size: 18),
        label: Text(phone ? 'Add' : 'Add printer'),
      ),
      child: Column(
        children: [
          for (var i = 0; i < _printers.length; i++) ...[
            if (i > 0) const Divider(),
            Builder(builder: (_) {
              final p = _printers[i];
              final conn = (p['connection_type'] ?? '').toString();
              final connLabel = switch (conn) {
                'simulated' => 'Simulated (no paper)',
                'windows_spooler' => 'Windows printer: ${(p['device_name'] ?? '').toString().trim().isEmpty ? 'Default' : p['device_name']}',
                _ => '${prettyCode(conn)} ${p['host']}:${p['port']}',
              };
              final actions = Wrap(
                spacing: ViolaSpace.s8,
                runSpacing: ViolaSpace.s8,
                children: [
                  OutlinedButton(onPressed: () => _openPrinterForm(p), child: const Text('Edit')),
                  OutlinedButton.icon(
                    onPressed: () => _testPrinter(p),
                    icon: const Icon(Icons.print_outlined, size: 18),
                    label: const Text('Test'),
                  ),
                  IconButton(
                    tooltip: 'Remove printer',
                    onPressed: () => _deletePrinter(p),
                    icon: const Icon(Icons.delete_outline, color: ViolaColors.danger),
                  ),
                ],
              );
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: ViolaSpace.s8),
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
                              Text('${p['name']} • ${p['paper_width_mm']} mm', style: ViolaType.body16Semi),
                              const SizedBox(height: ViolaSpace.s4),
                              Text(
                                '${prettyCode(p['role'])} • ${prettyCode(p['station'])} • $connLabel',
                                style: ViolaType.body14.copyWith(color: ViolaColors.muted),
                              ),
                            ],
                          ),
                        ),
                        if (!phone) ...[const SizedBox(width: ViolaSpace.s12), actions],
                      ],
                    ),
                    if (phone) ...[const SizedBox(height: ViolaSpace.s8), actions],
                  ],
                ),
              );
            }),
          ],
        ],
      ),
    );
  }

  Future<void> _testPrinter(Map<String, dynamic> p) async {
    try {
      final r = await s.api.post('/api/printers/${p['id']}/test');
      final job = (r['print_job'] as Map<String, dynamic>?) ?? {};
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (_) => ReceiptStatusDialog(
          state: s,
          title: 'Test print: ${p['name']}',
          receiptText: (job['payload_text'] ?? '').toString(),
          printJob: job,
        ),
      );
      _load();
    } catch (e) {
      if (mounted) showToast(context, 'Test print failed: ${errorText(e)}', isError: true);
    }
  }

  Widget _syncPanel() {
    if (_conflicts.isEmpty) {
      return const EmptyStatePanel(icon: Icons.inbox_outlined, title: 'No sync conflicts', message: 'Sales made offline were saved without clashes.');
    }
    final phone = isPhoneWidth(context);
    return ViolaPanel(
      title: 'Offline sales needing review',
      child: Column(
        children: [
          for (var i = 0; i < _conflicts.length; i++) ...[
            if (i > 0) const Divider(),
            Padding(
              padding: const EdgeInsets.symmetric(vertical: ViolaSpace.s8),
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
                            Text(prettyCode(_conflicts[i]['conflict_type']), style: ViolaType.body16Semi),
                            const SizedBox(height: ViolaSpace.s4),
                            Text(_conflicts[i]['summary'].toString(), style: ViolaType.body14.copyWith(color: ViolaColors.muted)),
                          ],
                        ),
                      ),
                      if (!phone) ...[
                        const SizedBox(width: ViolaSpace.s12),
                        _conflicts[i]['status'] == 'open'
                            ? ElevatedButton(
                                onPressed: () async {
                                  try {
                                    await s.api.post('/api/sync/conflicts/${_conflicts[i]['id']}/resolve', {'resolution_note': 'Reviewed by manager'});
                                    if (mounted) showToast(context, 'Conflict marked as reviewed.');
                                    _load();
                                  } catch (e) {
                                    if (mounted) showToast(context, errorText(e), isError: true);
                                  }
                                },
                                child: const Text('Mark reviewed'),
                              )
                            : StatusPill.fromStatus(_conflicts[i]['status'].toString()),
                      ],
                    ],
                  ),
                  if (phone) ...[
                    const SizedBox(height: ViolaSpace.s8),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: _conflicts[i]['status'] == 'open'
                          ? ElevatedButton(
                              onPressed: () async {
                                try {
                                  await s.api.post('/api/sync/conflicts/${_conflicts[i]['id']}/resolve', {'resolution_note': 'Reviewed by manager'});
                                  if (mounted) showToast(context, 'Conflict marked as reviewed.');
                                  _load();
                                } catch (e) {
                                  if (mounted) showToast(context, errorText(e), isError: true);
                                }
                              },
                              child: const Text('Mark reviewed'),
                            )
                          : StatusPill.fromStatus(_conflicts[i]['status'].toString()),
                    ),
                  ],
                ],
              ),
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
    if (_users.isEmpty && !_accessFetched) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_accessFetched && !_accessLoading && _accessError == null) _loadAccess();
      });
      return const Center(child: CircularProgressIndicator());
    }
    if (_users.isEmpty) {
      return EmptyStatePanel(
        icon: Icons.lock_person_outlined,
        title: 'No user accounts',
        message: 'Create a Manager account under Operations → Customers and staff.',
        actionLabel: 'Refresh',
        onAction: _loadAccess,
      );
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
                      onPressed: _accessSaving
                          ? null
                          : () async {
                              final ok = await showDialog<bool>(
                                context: context,
                                builder: (ctx) => AlertDialog(
                                  title: Text('Reset ${selected['full_name']}\'s permissions?'),
                                  content: const Text('This restores the default permissions for a Manager.'),
                                  actions: [
                                    OutlinedButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
                                    ElevatedButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('Reset to default')),
                                  ],
                                ),
                              );
                              if (ok == true) await _saveAccess(reset: true);
                            },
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
