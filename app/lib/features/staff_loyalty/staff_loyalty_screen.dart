import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:viola_shared/viola_shared.dart';
import '../../core/format/labels.dart';
import '../../core/state/app_state.dart';
import '../../core/theme/viola_theme.dart';
import '../../core/widgets/common_widgets.dart';
import '../tables/screen_controls.dart';

List<Map<String, dynamic>> _rows(Map<String, dynamic> res, String key) =>
    (res[key] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();

class StaffLoyaltyScreen extends StatefulWidget {
  final ViolaAppState state;
  const StaffLoyaltyScreen({super.key, required this.state});

  @override
  State<StaffLoyaltyScreen> createState() => _StaffLoyaltyScreenState();
}

class _StaffLoyaltyScreenState extends State<StaffLoyaltyScreen> {
  String _section = 'customers';
  final TextEditingController _search = TextEditingController();
  Timer? _debounce;

  List<Map<String, dynamic>> _staff = [];
  List<Map<String, dynamic>> _attendance = [];
  List<Map<String, dynamic>> _attSummary = [];
  Map<String, dynamic>? _serverOpenShift;
  List<Map<String, dynamic>> _customers = [];
  List<Map<String, dynamic>> _audits = [];
  List<Map<String, dynamic>> _peopleHistory = [];
  List<String> _availableDishes = [];
  String _dishFilter = '';
  int _inactiveDaysFilter = 0; // 0 = All, 7 = 7+ days, 14 = 14+ days, 30 = 30+ days, or custom
  String _orderTypeFilter = 'all'; // all | takeaway | dine_in
  int _inactive7dCount = 0;
  int _inactive14dCount = 0;
  int _inactive30dCount = 0;
  int _activeOffersCount = 0;
  String _historySortBy = 'inactive_days';
  String _historySortDir = 'desc';
  final TextEditingController _historySearch = TextEditingController();
  bool _loadingHistory = false;

  bool _loading = true;
  String? _loadError;
  bool _searching = false;
  String? _searchError;
  bool _clockBusy = false;
  String? _clockError;
  String? _notice;
  int _lastNavId = 0;
  int? _pendingCustomerId;
  int _lastTick = 0;
  Timer? _tickDebounce;

  ViolaAppState get _state => widget.state;
  bool get _canStaff => _state.hasPerm(Permissions.staffView);
  bool get _canManageStaff => _state.hasPerm(Permissions.staffManage);
  bool get _canManageLoyalty => _state.hasPerm(Permissions.loyaltyManage);
  bool get _canAudit => _state.hasPerm(Permissions.auditView);
  bool get _canClock => _state.hasPerm(Permissions.attendanceSelf);
  bool get _canAddCustomer => _state.hasPerm(Permissions.customersManage);
  bool get _seesAllHours => _state.hasPerm(Permissions.attendanceReports);

  @override
  void initState() {
    super.initState();
    _lastTick = _state.realtimeTick;
    _state.addListener(_onAppState);
    _state.navRequest.addListener(_onNav);
    _load();
    _onNav();
  }

  @override
  void dispose() {
    _tickDebounce?.cancel();
    _state.removeListener(_onAppState);
    _state.navRequest.removeListener(_onNav);
    _debounce?.cancel();
    _search.dispose();
    _historySearch.dispose();
    super.dispose();
  }

  void _onAppState() {
    if (!mounted) return;
    if (_state.realtimeTick != _lastTick) {
      _lastTick = _state.realtimeTick;
      _tickDebounce?.cancel();
      _tickDebounce = Timer(const Duration(seconds: 1), () {
        if (mounted) _load(silent: true);
      });
    }
    setState(() {});
  }

  void _onNav() {
    final req = _state.navRequest.value;
    if (req == null || req.screen != 'customers' || req.id == _lastNavId) return;
    _lastNavId = req.id;
    const known = ['customers', 'people_history', 'attendance', 'staff', 'activity'];
    if (req.section != null && known.contains(req.section)) {
      setState(() => _section = req.section!);
    }
    if (req.args['customer_id'] != null) {
      _pendingCustomerId = toInt(req.args['customer_id']);
      if (!_loading) _runPendingCustomer();
    }
  }

  void _runPendingCustomer() {
    final id = _pendingCustomerId;
    if (id == null || !mounted) return;
    _pendingCustomerId = null;
    final c = _customers.where((c) => toInt(c['id']) == id).firstOrNull;
    setState(() => _section = 'customers');
    _openCustomer(c ?? {'id': id, 'full_name': 'Customer'});
  }

  Future<void> _loadPeopleHistory() async {
    setState(() => _loadingHistory = true);
    try {
      final params = <String>[
        'sort_by=$_historySortBy',
        'sort_dir=$_historySortDir',
        if (_historySearch.text.trim().isNotEmpty) 'q=${Uri.encodeQueryComponent(_historySearch.text.trim())}',
        if (_dishFilter.isNotEmpty) 'dish=${Uri.encodeQueryComponent(_dishFilter)}',
        if (_inactiveDaysFilter > 0) 'inactive_days=$_inactiveDaysFilter',
        if (_orderTypeFilter != 'all') 'order_type=$_orderTypeFilter',
      ];
      final res = await _state.api.get('/api/customers/history?${params.join('&')}');
      if (!mounted) return;
      setState(() {
        _peopleHistory = _rows(res, 'people');
        _availableDishes = (res['available_dishes'] as List? ?? []).map((e) => e.toString()).toList();
        _inactive7dCount = toInt(res['inactive_7d_count']);
        _inactive14dCount = toInt(res['inactive_14d_count']);
        _inactive30dCount = toInt(res['inactive_30d_count']);
        _activeOffersCount = toInt(res['active_offers_count']);
      });
    } catch (e) {
      if (mounted) showToast(context, friendlyError(e), isError: true);
    } finally {
      if (mounted) setState(() => _loadingHistory = false);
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
      final api = _state.api;
      final q = _search.text.trim();
      final histParams = <String>[
        'sort_by=$_historySortBy',
        'sort_dir=$_historySortDir',
        if (_inactiveDaysFilter > 0) 'inactive_days=$_inactiveDaysFilter',
        if (_orderTypeFilter != 'all') 'order_type=$_orderTypeFilter',
      ];
      final staffFut = _canStaff ? api.get('/api/staff') : Future.value(<String, dynamic>{'staff': []});
      final attFut = api.get('/api/attendance/report');
      final custFut = api.get(q.isEmpty ? '/api/customers' : '/api/customers?q=${Uri.encodeQueryComponent(q)}');
      final histFut = api.get('/api/customers/history?${histParams.join('&')}');
      final auditFut = _canAudit ? api.get('/api/audit-logs') : Future.value(<String, dynamic>{'audit_logs': []});

      final staffRes = await staffFut;
      final att = await attFut;
      final custRes = await custFut;
      final histRes = await histFut;
      final auditRes = await auditFut;
      if (!mounted) return;
      setState(() {
        _staff = _rows(staffRes, 'staff');
        _attendance = _rows(att, 'records');
        _attSummary = _rows(att, 'summary');
        _serverOpenShift = att['my_open_shift'] as Map<String, dynamic>?;
        _customers = _rows(custRes, 'customers');
        _peopleHistory = _rows(histRes, 'people');
        _availableDishes = (histRes['available_dishes'] as List? ?? []).map((e) => e.toString()).toList();
        _inactive7dCount = toInt(histRes['inactive_7d_count']);
        _inactive14dCount = toInt(histRes['inactive_14d_count']);
        _inactive30dCount = toInt(histRes['inactive_30d_count']);
        _activeOffersCount = toInt(histRes['active_offers_count']);
        _audits = _rows(auditRes, 'audit_logs');
        _loadError = null;
        _loading = false;
      });
      _runPendingCustomer();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        if (!silent || _customers.isEmpty) _loadError = errorText(e);
        _loading = false;
      });
    }
  }

  void _onSearchChanged(String _) {
    setState(() {});
    _debounce?.cancel();
    _debounce = Timer(const Duration(milliseconds: 350), _runSearch);
  }

  Future<void> _runSearch() async {
    final q = _search.text.trim();
    setState(() {
      _searching = true;
      _searchError = null;
    });
    try {
      final res = await _state.api.get(q.isEmpty ? '/api/customers' : '/api/customers?q=${Uri.encodeQueryComponent(q)}');
      if (!mounted || q != _search.text.trim()) return;
      setState(() {
        _customers = _rows(res, 'customers');
        _searching = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _searching = false;
        _searchError = errorText(e);
      });
    }
  }

  // ---------------------------------------------------------------- actions

  Map<String, dynamic>? get _myOpenShift {
    if (_serverOpenShift != null) return _serverOpenShift;
    final me = toInt(_state.currentUser?['id']);
    return _attendance.where((a) => toInt(a['user_id']) == me && a['status'] == 'clocked_in').firstOrNull;
  }

  Future<void> _clock(bool clockIn) async {
    setState(() {
      _clockBusy = true;
      _clockError = null;
    });
    try {
      if (clockIn) {
        await _state.api.post('/api/attendance/clock-in', {'branch_id': _state.activeBranchId});
      } else {
        await _state.api.post('/api/attendance/clock-out');
      }
      await _load(silent: true);
      if (mounted) setState(() => _notice = clockIn ? 'You are clocked in.' : 'You are clocked out.');
    } catch (e) {
      if (mounted) setState(() => _clockError = errorText(e));
    }
    if (mounted) setState(() => _clockBusy = false);
  }

  Future<void> _enrollFingerprint() async {
    var targetUserId = toInt(_state.currentUser?['id']);
    final templateCtrl = TextEditingController(
      text: 'FP-STAFF-$targetUserId-${DateTime.now().millisecondsSinceEpoch % 10000}',
    );
    final deviceCtrl = TextEditingController(text: 'BIOMETRIC-SCANNER-01');
    final ok = await showViolaForm(
      context,
      title: 'Enroll Staff Fingerprint / Biometric ID',
      subtitle: 'Link a fingerprint scanner template or USB/ZKTeco biometric device UID to a staff member.',
      confirmLabel: 'Enroll Fingerprint',
      builder: (_, refresh, submit) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_staff.isNotEmpty) ...[
            DropdownButtonFormField<int>(
              initialValue: _staff.any((s) => toInt(s['id']) == targetUserId) ? targetUserId : toInt(_staff.first['id']),
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Staff Member'),
              items: [
                for (final s in _staff)
                  DropdownMenuItem(value: toInt(s['id']), child: Text('${s['full_name']} (@${s['username']})')),
              ],
              onChanged: (v) {
                if (v != null) {
                  targetUserId = v;
                  templateCtrl.text = 'FP-STAFF-$v';
                  refresh();
                }
              },
            ),
            const SizedBox(height: ViolaSpace.s12),
          ],
          TextField(
            controller: templateCtrl,
            decoration: const InputDecoration(
              labelText: 'Fingerprint Template ID',
              hintText: 'e.g. FP-STAFF-2 or scanner slot ID',
            ),
          ),
          const SizedBox(height: ViolaSpace.s12),
          TextField(
            controller: deviceCtrl,
            onSubmitted: (_) => submit(),
            decoration: const InputDecoration(
              labelText: 'Biometric Device UID (USB / ZKTeco)',
              hintText: 'e.g. ZK-FRONT-DESK-01',
            ),
          ),
        ],
      ),
      onSubmit: () async {
        if (templateCtrl.text.trim().isEmpty && deviceCtrl.text.trim().isEmpty) {
          return 'Enter a fingerprint template ID or device UID.';
        }
        await _state.api.post('/api/attendance/fingerprint/enroll', {
          'user_id': targetUserId,
          'fingerprint_template_id': templateCtrl.text.trim(),
          'biometric_device_uid': deviceCtrl.text.trim(),
        });
        return null;
      },
    );
    templateCtrl.dispose();
    deviceCtrl.dispose();
    if (ok && mounted) {
      setState(() => _notice = 'Fingerprint template enrolled successfully.');
      _load(silent: true);
    }
  }

  Future<void> _fingerprintPunch() async {
    final fpCtrl = TextEditingController();
    final noteCtrl = TextEditingController();
    var direction = 'auto';
    final ok = await showViolaForm(
      context,
      title: 'Fingerprint Biometric Punch',
      subtitle: 'Scan or enter the enrolled Fingerprint Template ID to clock in or clock out instantly.',
      confirmLabel: 'Verify & Punch',
      builder: (_, refresh, submit) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: fpCtrl,
            autofocus: true,
            decoration: const InputDecoration(
              labelText: 'Fingerprint Template ID',
              prefixIcon: Icon(Icons.fingerprint),
              hintText: 'Scan finger or enter template ID (e.g. FP-STAFF-2)',
            ),
          ),
          const SizedBox(height: ViolaSpace.s12),
          DropdownButtonFormField<String>(
            initialValue: direction,
            decoration: const InputDecoration(labelText: 'Punch Mode'),
            items: const [
              DropdownMenuItem(value: 'auto', child: Text('Auto (Clock In if out, Clock Out if in)')),
              DropdownMenuItem(value: 'clock_in', child: Text('Clock In')),
              DropdownMenuItem(value: 'clock_out', child: Text('Clock Out')),
            ],
            onChanged: (v) {
              direction = v ?? 'auto';
              refresh();
            },
          ),
          const SizedBox(height: ViolaSpace.s12),
          TextField(
            controller: noteCtrl,
            onSubmitted: (_) => submit(),
            decoration: const InputDecoration(labelText: 'Note (optional)'),
          ),
        ],
      ),
      onSubmit: () async {
        if (fpCtrl.text.trim().isEmpty) return 'Enter or scan a Fingerprint Template ID.';
        await _state.api.post('/api/attendance/fingerprint/punch', {
          'fingerprint_template_id': fpCtrl.text.trim(),
          'branch_id': _state.activeBranchId,
          'action': direction,
          'notes': noteCtrl.text.trim(),
        });
        return null;
      },
    );
    fpCtrl.dispose();
    noteCtrl.dispose();
    if (ok && mounted) {
      setState(() => _notice = 'Biometric fingerprint punch recorded.');
      _load(silent: true);
    }
  }

  Future<void> _editAttendance(Map<String, dynamic> rec) async {
    final inCtrl = TextEditingController(text: (rec['clock_in_at'] ?? '').toString());
    final outCtrl = TextEditingController(text: (rec['clock_out_at'] ?? '').toString());
    final notesCtrl = TextEditingController(text: (rec['notes'] ?? '').toString());
    final reasonCtrl = TextEditingController();
    final ok = await showViolaForm(
      context,
      title: 'Edit Attendance — ${rec['full_name']}',
      subtitle: 'Fix clock-in/clock-out timing errors. Every manual edit is logged with your reason.',
      confirmLabel: 'Save Correction',
      builder: (_, __, submit) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(controller: inCtrl, decoration: const InputDecoration(labelText: 'Clock-In Timestamp (ISO / PKT)')),
          const SizedBox(height: ViolaSpace.s12),
          TextField(controller: outCtrl, decoration: const InputDecoration(labelText: 'Clock-Out Timestamp (optional)')),
          const SizedBox(height: ViolaSpace.s12),
          TextField(controller: notesCtrl, decoration: const InputDecoration(labelText: 'Notes')),
          const SizedBox(height: ViolaSpace.s12),
          TextField(
            controller: reasonCtrl,
            onSubmitted: (_) => submit(),
            decoration: const InputDecoration(
              labelText: 'Reason for Edit (Required)',
              hintText: 'e.g. Forgot to clock out at closing',
            ),
          ),
        ],
      ),
      onSubmit: () async {
        if (reasonCtrl.text.trim().isEmpty) return 'An edit reason is required.';
        await _state.api.put('/api/attendance/${rec['id']}', {
          'clock_in_at': inCtrl.text.trim(),
          if (outCtrl.text.trim().isNotEmpty) 'clock_out_at': outCtrl.text.trim(),
          'notes': notesCtrl.text.trim(),
          'edit_reason': reasonCtrl.text.trim(),
        });
        return null;
      },
    );
    inCtrl.dispose();
    outCtrl.dispose();
    notesCtrl.dispose();
    reasonCtrl.dispose();
    if (ok && mounted) {
      setState(() => _notice = 'Attendance record corrected and logged.');
      _load(silent: true);
    }
  }

  Future<void> _addCustomer() async {
    final name = TextEditingController();
    final phone = TextEditingController();
    final email = TextEditingController();
    final notes = TextEditingController();
    final ok = await showViolaForm(
      context,
      title: 'New customer',
      subtitle: 'Regulars earn loyalty points when you attach them to a sale.',
      confirmLabel: 'Save customer',
      builder: (_, __, submit) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: name,
            autofocus: true,
            textInputAction: TextInputAction.next,
            decoration: const InputDecoration(labelText: 'Full name'),
          ),
          const SizedBox(height: ViolaSpace.s12),
          TextField(
            controller: phone,
            keyboardType: TextInputType.phone,
            textInputAction: TextInputAction.next,
            decoration: const InputDecoration(labelText: 'Phone', hintText: '03xx-xxxxxxx'),
          ),
          const SizedBox(height: ViolaSpace.s12),
          TextField(
            controller: email,
            keyboardType: TextInputType.emailAddress,
            textInputAction: TextInputAction.next,
            decoration: const InputDecoration(labelText: 'Email (optional)'),
          ),
          const SizedBox(height: ViolaSpace.s12),
          TextField(
            controller: notes,
            onSubmitted: (_) => submit(),
            decoration: const InputDecoration(labelText: 'Notes (optional)'),
          ),
        ],
      ),
      onSubmit: () async {
        if (name.text.trim().isEmpty) return 'Enter the customer name.';
        if (phone.text.trim().isEmpty) return 'Enter the customer phone number.';
        await _state.api.post('/api/customers', {
          'full_name': name.text.trim(),
          'phone': phone.text.trim(),
          'email': email.text.trim(),
          'notes': notes.text.trim(),
        });
        return null;
      },
    );
    final savedName = name.text.trim();
    name.dispose();
    phone.dispose();
    email.dispose();
    notes.dispose();
    if (!ok || !mounted) return;
    setState(() => _notice = '$savedName saved as a customer.');
    _load(silent: true);
  }

  Future<bool> _editCustomer(Map<String, dynamic> cust) async {
    final name = TextEditingController(text: cust['full_name']?.toString() ?? '');
    final phone = TextEditingController(text: cust['phone']?.toString() ?? '');
    final email = TextEditingController(text: cust['email']?.toString() ?? '');
    final notes = TextEditingController(text: cust['notes']?.toString() ?? '');
    final ok = await showViolaForm(
      context,
      title: 'Edit ${cust['full_name']}',
      confirmLabel: 'Save changes',
      builder: (_, __, submit) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(controller: name, decoration: const InputDecoration(labelText: 'Full name')),
          const SizedBox(height: ViolaSpace.s12),
          TextField(controller: phone, keyboardType: TextInputType.phone, decoration: const InputDecoration(labelText: 'Phone')),
          const SizedBox(height: ViolaSpace.s12),
          TextField(controller: email, keyboardType: TextInputType.emailAddress, decoration: const InputDecoration(labelText: 'Email')),
          const SizedBox(height: ViolaSpace.s12),
          TextField(controller: notes, onSubmitted: (_) => submit(), decoration: const InputDecoration(labelText: 'Notes')),
        ],
      ),
      onSubmit: () async {
        if (name.text.trim().isEmpty) return 'Enter the customer name.';
        if (phone.text.trim().isEmpty) return 'Enter the phone number.';
        await _state.api.put('/api/customers/${cust['id']}', {
          'full_name': name.text.trim(),
          'phone': phone.text.trim(),
          'email': email.text.trim(),
          'notes': notes.text.trim(),
        });
        return null;
      },
    );
    name.dispose();
    phone.dispose();
    email.dispose();
    notes.dispose();
    if (ok && mounted) {
      setState(() => _notice = 'Customer updated.');
      _load(silent: true);
    }
    return ok;
  }

  Future<bool> _adjustLoyalty(Map<String, dynamic> cust) async {
    final deltaCtrl = TextEditingController();
    final reasonCtrl = TextEditingController();
    final ok = await showViolaForm(
      context,
      title: 'Adjust loyalty points: ${cust['full_name']}',
      subtitle: 'Current balance: ${toInt(cust['loyalty_points'])} points',
      confirmLabel: 'Apply adjustment',
      builder: (_, __, submit) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: deltaCtrl,
            keyboardType: const TextInputType.numberWithOptions(signed: true),
            decoration: const InputDecoration(labelText: 'Points change (e.g. 50 or -20)'),
          ),
          const SizedBox(height: ViolaSpace.s12),
          TextField(
            controller: reasonCtrl,
            onSubmitted: (_) => submit(),
            decoration: const InputDecoration(labelText: 'Reason'),
          ),
        ],
      ),
      onSubmit: () async {
        final d = int.tryParse(deltaCtrl.text.trim());
        if (d == null || d == 0) return 'Enter a whole number such as 50 to add or -20 to deduct.';
        await _state.api.post('/api/customers/${cust['id']}/loyalty', {
          'points_delta': d,
          'reason': reasonCtrl.text.trim(),
        });
        return null;
      },
    );
    deltaCtrl.dispose();
    reasonCtrl.dispose();
    if (ok && mounted) {
      setState(() => _notice = 'Loyalty points updated.');
      _load(silent: true);
    }
    return ok;
  }

  Future<bool> _deleteCustomer(Map<String, dynamic> cust) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Delete ${cust['full_name']}?'),
        content: Text('Past bills keep their amounts, but "${cust['full_name']}" (${cust['phone']}) will be removed.'),
        actions: [
          OutlinedButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancel')),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: ViolaColors.danger, foregroundColor: Colors.white),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete customer'),
          ),
        ],
      ),
    );
    if (confirm != true || !mounted) return false;
    try {
      await _state.api.delete('/api/customers/${cust['id']}');
      if (mounted) {
        setState(() => _notice = 'Customer deleted.');
        _load(silent: true);
      }
      return true;
    } catch (e) {
      if (mounted) showToast(context, errorText(e), isError: true);
      return false;
    }
  }

  Future<void> _openStaffForm([Map<String, dynamic>? existing]) async {
    final editing = existing != null;
    final fullCtrl = TextEditingController(text: existing?['full_name']?.toString() ?? '');
    final userCtrl = TextEditingController(text: existing?['username']?.toString() ?? '');
    final emailCtrl = TextEditingController(text: existing?['email']?.toString() ?? '');
    final phoneCtrl = TextEditingController(text: existing?['phone']?.toString() ?? '');
    final passCtrl = TextEditingController();
    final pinCtrl = TextEditingController();
    var isActive = existing?['is_active'] != false;
    var obscurePass = true;
    var obscurePin = true;

    final ok = await showViolaForm(
      context,
      title: editing ? 'Edit ${existing['full_name']}' : 'New Manager account',
      subtitle: editing ? '@${existing['username']} (${prettyCode(existing['role'])})' : 'Permissions can be tuned under Settings → Access.',
      confirmLabel: editing ? 'Save changes' : 'Create account',
      fullScreenOnPhone: true,
      builder: (_, refresh, submit) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: fullCtrl,
            autofocus: true,
            textInputAction: TextInputAction.next,
            decoration: const InputDecoration(labelText: 'Full name'),
          ),
          const SizedBox(height: ViolaSpace.s12),
          if (!editing) ...[
            TextField(
              controller: userCtrl,
              textInputAction: TextInputAction.next,
              decoration: const InputDecoration(labelText: 'Username'),
            ),
            const SizedBox(height: ViolaSpace.s12),
          ],
          TextField(
            controller: emailCtrl,
            keyboardType: TextInputType.emailAddress,
            textInputAction: TextInputAction.next,
            decoration: const InputDecoration(labelText: 'Email'),
          ),
          const SizedBox(height: ViolaSpace.s12),
          TextField(
            controller: phoneCtrl,
            keyboardType: TextInputType.phone,
            textInputAction: TextInputAction.next,
            decoration: const InputDecoration(labelText: 'Phone'),
          ),
          const SizedBox(height: ViolaSpace.s12),
          TextField(
            controller: passCtrl,
            obscureText: obscurePass,
            textInputAction: TextInputAction.next,
            decoration: InputDecoration(
              labelText: editing ? 'New password (leave blank to keep)' : 'Password',
              suffixIcon: IconButton(
                tooltip: obscurePass ? 'Show password' : 'Hide password',
                onPressed: () {
                  obscurePass = !obscurePass;
                  refresh();
                },
                icon: Icon(obscurePass ? Icons.visibility_outlined : Icons.visibility_off_outlined),
              ),
            ),
          ),
          const SizedBox(height: ViolaSpace.s12),
          TextField(
            controller: pinCtrl,
            obscureText: obscurePin,
            maxLength: 4,
            keyboardType: TextInputType.number,
            textInputAction: TextInputAction.done,
            decoration: InputDecoration(
              labelText: editing ? 'New 4-digit PIN (optional)' : '4-digit approval PIN (optional)',
              counterText: '',
              suffixIcon: IconButton(
                tooltip: obscurePin ? 'Show PIN' : 'Hide PIN',
                onPressed: () {
                  obscurePin = !obscurePin;
                  refresh();
                },
                icon: Icon(obscurePin ? Icons.visibility_outlined : Icons.visibility_off_outlined),
              ),
            ),
          ),
          if (editing && toInt(existing['id']) != toInt(_state.currentUser?['id']))
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Active account'),
              value: isActive,
              onChanged: (v) {
                isActive = v;
                refresh();
              },
            ),
        ],
      ),
      onSubmit: () async {
        if (fullCtrl.text.trim().isEmpty) return 'Enter full name.';
        if (emailCtrl.text.trim().isEmpty) return 'Enter email.';
        if (!editing) {
          if (userCtrl.text.trim().isEmpty) return 'Enter username.';
          if (passCtrl.text.length < 4) return 'Password must be at least 4 characters.';
          await _state.api.post('/api/staff', {
            'branch_id': _state.activeBranchId,
            'full_name': fullCtrl.text.trim(),
            'username': userCtrl.text.trim(),
            'email': emailCtrl.text.trim(),
            'phone': phoneCtrl.text.trim(),
            'role': 'manager',
            'password': passCtrl.text,
            if (pinCtrl.text.trim().isNotEmpty) 'approval_pin': pinCtrl.text.trim(),
          });
        } else {
          await _state.api.put('/api/staff/${existing['id']}', {
            'full_name': fullCtrl.text.trim(),
            'email': emailCtrl.text.trim(),
            'phone': phoneCtrl.text.trim(),
            'is_active': isActive,
            if (passCtrl.text.isNotEmpty) 'password': passCtrl.text,
            if (pinCtrl.text.trim().isNotEmpty) 'approval_pin': pinCtrl.text.trim(),
          });
        }
        return null;
      },
    );
    fullCtrl.dispose();
    userCtrl.dispose();
    emailCtrl.dispose();
    phoneCtrl.dispose();
    passCtrl.dispose();
    pinCtrl.dispose();
    if (!ok || !mounted) return;
    setState(() => _notice = editing ? 'Staff account updated.' : 'Manager account created.');
    _load(silent: true);
  }

  Future<void> _openCustomer(Map<String, dynamic> c) async {
    final id = toInt(c['id']);
    Future<Map<String, dynamic>> fetch() => _state.api.get('/api/customers/$id');
    var future = fetch();
    await showViolaForm(
      context,
      title: c['full_name']?.toString() ?? 'Customer',
      subtitle: c['phone']?.toString(),
      fullScreenOnPhone: true,
      maxWidth: 560,
      builder: (ctx, refresh, _) => FutureBuilder<Map<String, dynamic>>(
        future: future,
        builder: (_, snap) {
          if (snap.connectionState != ConnectionState.done) {
            return const Padding(padding: EdgeInsets.all(ViolaSpace.s24), child: Center(child: CircularProgressIndicator()));
          }
          if (snap.hasError) {
            return ErrorRetryPanel(
              message: errorText(snap.error!),
              onRetry: () {
                future = fetch();
                refresh();
              },
            );
          }
          final data = snap.data!;
          final cust = (data['customer'] as Map<String, dynamic>?) ?? c;
          final orders = _rows(data, 'orders');
          final tx = _rows(data, 'loyalty_transactions');
          Widget stat(String label, String value) => Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(label, style: ViolaType.caption12),
                    Text(value, style: ViolaType.amount16()),
                  ],
                ),
              );
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_canAddCustomer || _canManageLoyalty) ...[
                Wrap(
                  spacing: ViolaSpace.s8,
                  runSpacing: ViolaSpace.s8,
                  children: [
                    if (_canAddCustomer)
                      OutlinedButton.icon(
                        onPressed: () async {
                          final changed = await _editCustomer(cust);
                          if (changed) {
                            future = fetch();
                            refresh();
                          }
                        },
                        icon: const Icon(Icons.edit_outlined, size: 18),
                        label: const Text('Edit'),
                      ),
                    if (_canManageLoyalty)
                      OutlinedButton.icon(
                        onPressed: () async {
                          final changed = await _adjustLoyalty(cust);
                          if (changed) {
                            future = fetch();
                            refresh();
                          }
                        },
                        icon: const Icon(Icons.stars_outlined, size: 18),
                        label: const Text('Adjust points'),
                      ),
                    if (_canAddCustomer)
                      OutlinedButton.icon(
                        onPressed: () async {
                          final deleted = await _deleteCustomer(cust);
                          if (deleted && ctx.mounted) Navigator.pop(ctx);
                        },
                        icon: const Icon(Icons.delete_outline, size: 18, color: ViolaColors.danger),
                        label: const Text('Delete', style: TextStyle(color: ViolaColors.danger)),
                      ),
                  ],
                ),
                const SizedBox(height: ViolaSpace.s16),
              ],
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  stat('Visits', '${toInt(cust['total_visits'])}'),
                  stat('Lifetime spend', formatPkr(cust['total_spent_paisa'])),
                  stat('Points', '${toInt(cust['loyalty_points'])}'),
                ],
              ),
              if ((cust['email']?.toString() ?? '').isNotEmpty) ...[
                const SizedBox(height: ViolaSpace.s12),
                Text(cust['email'].toString(), style: ViolaType.body14),
              ],
              if ((cust['notes']?.toString() ?? '').isNotEmpty) ...[
                const SizedBox(height: ViolaSpace.s4),
                Text('Note: ${cust['notes']}', style: ViolaType.body14),
              ],
              const Divider(height: ViolaSpace.s32),
              const Text('Recent orders', style: ViolaType.body16Bold),
              const SizedBox(height: ViolaSpace.s8),
              if (orders.isEmpty)
                Text('No orders linked to this customer yet.', style: ViolaType.body14.copyWith(color: ViolaColors.muted))
              else
                for (final o in orders.take(10))
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: ViolaSpace.s4),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('${o['order_number']}', style: ViolaType.body14Semi),
                              Text(
                                '${formatDateTimePkt(o['created_at'])}, ${prettyCode(o['status'])}',
                                style: ViolaType.caption12,
                              ),
                            ],
                          ),
                        ),
                        Text(formatPkr(o['total_paisa']), style: ViolaType.amount14()),
                      ],
                    ),
                  ),
              const Divider(height: ViolaSpace.s32),
              const Text('Loyalty points history', style: ViolaType.body16Bold),
              const SizedBox(height: ViolaSpace.s8),
              if (tx.isEmpty)
                Text('No points earned or used yet.', style: ViolaType.body14.copyWith(color: ViolaColors.muted))
              else
                for (final t in tx.take(15))
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: ViolaSpace.s4),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(prettyCode(t['transaction_type']), style: ViolaType.body14Semi),
                              Text(
                                [
                                  formatDateTimePkt(t['created_at']),
                                  if ((t['description']?.toString() ?? '').isNotEmpty) t['description'].toString(),
                                ].join(', '),
                                style: ViolaType.caption12,
                              ),
                            ],
                          ),
                        ),
                        Text(
                          '${toInt(t['points_delta']) > 0 ? '+' : ''}${toInt(t['points_delta'])} pts',
                          style: ViolaType.amount14(color: toInt(t['points_delta']) < 0 ? ViolaColors.warning : ViolaColors.primary),
                        ),
                      ],
                    ),
                  ),
            ],
          );
        },
      ),
    );
  }

  // ------------------------------------------------------------------ build

  List<SectionOption<String>> get _options => [
        SectionOption('customers', 'Customers', count: _loading ? null : _customers.length),
        SectionOption('people_history', 'People Food History', count: _loading ? null : _peopleHistory.length),
        if (_canClock || _seesAllHours) const SectionOption('attendance', 'Attendance & Fingerprint'),
        if (_canStaff) SectionOption('staff', 'Staff', count: _loading ? null : _staff.length),
        if (_canAudit) const SectionOption('activity', 'Activity log'),
      ];

  @override
  Widget build(BuildContext context) {
    final gutter = pageGutter(context);
    final phone = isPhoneWidth(context);
    final options = _options;
    final section = options.any((o) => o.id == _section) ? _section : 'customers';

    Widget? primary;
    if (section == 'customers' && _canAddCustomer) {
      primary = ElevatedButton.icon(
        onPressed: _loading ? null : _addCustomer,
        icon: const Icon(Icons.person_add_outlined, size: 20),
        label: const Text('New customer'),
      );
    } else if (section == 'staff' && _canManageStaff) {
      primary = ElevatedButton.icon(
        onPressed: _loading ? null : () => _openStaffForm(),
        icon: const Icon(Icons.person_add_outlined, size: 20),
        label: const Text('New Manager'),
      );
    } else if (section == 'attendance' && _canClock) {
      final open = _myOpenShift != null;
      primary = ElevatedButton.icon(
        onPressed: _loading || _clockBusy ? null : () => _clock(!open),
        icon: Icon(open ? Icons.logout_outlined : Icons.login_outlined, size: 20),
        label: Text(open ? 'Clock out' : 'Clock in'),
      );
    }

    return Padding(
      padding: EdgeInsets.fromLTRB(gutter, gutter, gutter, phone ? ViolaSpace.s8 : gutter),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          PageHeader(
            title: 'Customers & staff',
            subtitle: switch (section) {
              'people_history' => 'Every person’s phone number, favorite food, and complete eating history — filter & sort by number or dish.',
              'attendance' => 'Fingerprint biometric attendance, PIN clock-in/out, and editable shift hours.',
              'staff' => 'Who has an account on this system.',
              'activity' => 'Price changes, voids, refunds and other sensitive actions.',
              _ => 'Regular customers and their loyalty points.',
            },
            primaryAction: primary,
          ),
          const SizedBox(height: ViolaSpace.s16),
          if (options.length > 1)
            Align(
              alignment: Alignment.centerLeft,
              child: ViolaSectionSelector<String>(
                label: 'Show',
                dropdownOnPhone: true,
                value: section,
                options: options,
                onChanged: (v) => setState(() {
                  _section = v;
                  _notice = null;
                }),
              ),
            ),
          if (_notice != null) ...[
            const SizedBox(height: ViolaSpace.s12),
            _noticeBar(_notice!),
          ],
          const SizedBox(height: ViolaSpace.s16),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _loadError != null
                    ? ErrorRetryPanel(message: _loadError!, onRetry: _load)
                    : switch (section) {
                        'people_history' => _peopleHistoryView(),
                        'attendance' => _attendanceView(),
                        'staff' => _staffView(),
                        'activity' => _activityView(),
                        _ => _customersView(),
                      },
          ),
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

  BoxDecoration get _cardDecoration => BoxDecoration(
        color: ViolaColors.surface,
        borderRadius: BorderRadius.circular(ViolaRadius.md),
        border: Border.all(color: ViolaColors.border),
      );

  // -------------------------------------------------------------- customers

  Widget _customersView() {
    final phone = isPhoneWidth(context);
    final searching = _search.text.trim().isNotEmpty;
    final search = TextField(
      controller: _search,
      onChanged: _onSearchChanged,
      decoration: InputDecoration(
        labelText: 'Search by name or phone',
        prefixIcon: const Icon(Icons.search_outlined),
        suffixIcon: _searching
            ? const Padding(
                padding: EdgeInsets.all(ViolaSpace.s12),
                child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)),
              )
            : (_search.text.isEmpty
                ? null
                : IconButton(
                    tooltip: 'Clear search',
                    onPressed: () {
                      _search.clear();
                      _onSearchChanged('');
                    },
                    icon: const Icon(Icons.close_outlined),
                  )),
      ),
    );

    Widget body;
    if (_searchError != null) {
      body = ErrorRetryPanel(message: _searchError!, onRetry: _runSearch);
    } else if (_customers.isEmpty) {
      body = EmptyStatePanel(
        icon: Icons.groups_outlined,
        title: searching ? 'No customer found' : 'No customers yet',
        message: searching
            ? 'Nobody matches "${_search.text.trim()}". Check the spelling or add them as a new customer.'
            : 'Save your regulars here to track visits and loyalty points.',
        actionLabel: _canAddCustomer ? 'New customer' : null,
        onAction: _canAddCustomer ? _addCustomer : null,
      );
    } else if (phone) {
      body = ListView.separated(
        itemCount: _customers.length,
        separatorBuilder: (_, __) => const SizedBox(height: ViolaSpace.s8),
        itemBuilder: (_, i) {
          final c = _customers[i];
          return Material(
            color: ViolaColors.surface,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(ViolaRadius.md),
              side: const BorderSide(color: ViolaColors.border),
            ),
            child: InkWell(
              borderRadius: BorderRadius.circular(ViolaRadius.md),
              onTap: () => _openCustomer(c),
              child: Padding(
                padding: const EdgeInsets.all(ViolaSpace.s12),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('${c['full_name']}', style: ViolaType.body16Semi),
                          Text('${c['phone']}', style: ViolaType.body14.copyWith(color: ViolaColors.muted)),
                          Text(
                            '${toInt(c['total_visits'])} visits, ${formatPkr(c['total_spent_paisa'])} spent',
                            style: ViolaType.caption12,
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: ViolaSpace.s8),
                    Text('${toInt(c['loyalty_points'])} pts', style: ViolaType.amount16(color: ViolaColors.primary)),
                    const SizedBox(width: ViolaSpace.s4),
                    const Icon(Icons.chevron_right_outlined, color: ViolaColors.subtle),
                  ],
                ),
              ),
            ),
          );
        },
      );
    } else {
      body = Container(
        decoration: _cardDecoration,
        clipBehavior: Clip.antiAlias,
        child: Column(
          children: [
            const ViolaTableHeader(
              children: [
                Expanded(flex: 4, child: Text('Customer', style: ViolaType.caption12Semi)),
                Expanded(flex: 2, child: Text('Visits', textAlign: TextAlign.right, style: ViolaType.caption12Semi)),
                Expanded(flex: 3, child: Text('Lifetime spend', textAlign: TextAlign.right, style: ViolaType.caption12Semi)),
                Expanded(flex: 2, child: Text('Points', textAlign: TextAlign.right, style: ViolaType.caption12Semi)),
                SizedBox(width: 32),
              ],
            ),
            Expanded(
              child: ListView.builder(
                itemCount: _customers.length,
                itemBuilder: (_, i) {
                  final c = _customers[i];
                  return InkWell(
                    onTap: () => _openCustomer(c),
                    focusColor: ViolaColors.primaryTint,
                    hoverColor: ViolaColors.surfaceSubtle,
                    child: Container(
                      constraints: const BoxConstraints(minHeight: 56),
                      padding: const EdgeInsets.symmetric(horizontal: ViolaSpace.s16, vertical: ViolaSpace.s8),
                      decoration: BoxDecoration(
                        border: i == _customers.length - 1 ? null : const Border(bottom: BorderSide(color: ViolaColors.border)),
                      ),
                      child: Row(
                        children: [
                          Expanded(
                            flex: 4,
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text('${c['full_name']}', style: ViolaType.body14Bold),
                                Text('${c['phone']}', style: ViolaType.caption12),
                              ],
                            ),
                          ),
                          Expanded(
                            flex: 2,
                            child: Text('${toInt(c['total_visits'])}', textAlign: TextAlign.right, style: ViolaType.amount14(bold: false)),
                          ),
                          Expanded(
                            flex: 3,
                            child: Text(
                              formatPkr(c['total_spent_paisa']),
                              textAlign: TextAlign.right,
                              style: ViolaType.amount14(bold: false),
                            ),
                          ),
                          Expanded(
                            flex: 2,
                            child: Text(
                              '${toInt(c['loyalty_points'])}',
                              textAlign: TextAlign.right,
                              style: ViolaType.amount14(color: ViolaColors.primary),
                            ),
                          ),
                          const SizedBox(width: 32, child: Icon(Icons.chevron_right_outlined, color: ViolaColors.subtle)),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        search,
        const SizedBox(height: ViolaSpace.s12),
        if (!searching && _customers.length >= 100)
          Padding(
            padding: const EdgeInsets.only(bottom: ViolaSpace.s8),
            child: Text(
              'Showing the 100 highest spenders. Search to find anyone else.',
              style: ViolaType.body14.copyWith(color: ViolaColors.muted),
            ),
          ),
        Expanded(child: body),
      ],
    );
  }

  // ------------------------------------------------------- people food history & inactive win-back

  Future<void> _pickCustomInactiveDays() async {
    final ctrl = TextEditingController(text: _inactiveDaysFilter > 0 ? '$_inactiveDaysFilter' : '7');
    final days = await showDialog<int>(
      context: context,
      builder: (dCtx) => AlertDialog(
        title: const Text('Check Inactive Customers (Custom Days)'),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          keyboardType: TextInputType.number,
          decoration: const InputDecoration(
            labelText: 'Show people who haven\'t ordered in at least X days',
            hintText: 'e.g. 5, 7, 10, 14, 30',
          ),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dCtx), child: const Text('Cancel')),
          ElevatedButton(
            onPressed: () {
              final v = int.tryParse(ctrl.text.trim());
              if (v != null && v > 0) Navigator.pop(dCtx, v);
            },
            child: const Text('Check'),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (days != null) {
      setState(() {
        _inactiveDaysFilter = days;
        _historySortBy = 'inactive_days';
        _historySortDir = 'desc';
      });
      _loadPeopleHistory();
    }
  }

  Future<void> _giveWinbackDiscount(Map<String, dynamic> person) async {
    var custId = person['id'] == null ? null : toInt(person['id']);
    final phone = (person['phone'] ?? '').toString().trim();
    final fullName = (person['full_name'] ?? phone).toString().trim();
    final favDish = (person['favorite_dish'] ?? '').toString();
    final daysSince = person['days_since_last_order'];
    final existingActive = person['has_active_winback_discount'] == true;

    var discountType = (person['winback_discount_type']?.toString().isNotEmpty == true)
        ? person['winback_discount_type'].toString()
        : 'percent';
    final valCtrl = TextEditingController(
      text: existingActive
          ? (discountType == 'percent'
              ? '${toInt(person['winback_discount_value'])}'
              : (toInt(person['winback_discount_value']) / 100.0).toStringAsFixed(0))
          : '15',
    );
    final validDaysCtrl = TextEditingController(text: '7');
    final reasonCtrl = TextEditingController(
      text: (person['winback_discount_reason']?.toString().isNotEmpty == true)
          ? person['winback_discount_reason'].toString()
          : (daysSince != null ? 'Win-back offer (inactive $daysSince days)' : 'Win-back loyalty offer'),
    );
    var saving = false;
    String? err;

    String buildOfferMessage() {
      final rawVal = int.tryParse(valCtrl.text.trim()) ?? 15;
      final offerText = discountType == 'percent' ? '$rawVal% OFF' : 'PKR $rawVal OFF';
      final dishPart = (favDish.isNotEmpty && favDish != '—') ? ' on your favorite $favDish or any item' : '';
      final daysPart = daysSince != null ? " It's been $daysSince days since your last order!" : '';
      final valid = int.tryParse(validDaysCtrl.text.trim()) ?? 7;
      return 'Hi $fullName! We missed you at Viola Cafe!$daysPart Enjoy $offerText$dishPart on your next Takeaway or Dine-in order within $valid days. Just mention your phone number ($phone) at the counter!';
    }

    final saved = await showDialog<bool>(
      context: context,
      builder: (dCtx) => StatefulBuilder(
        builder: (dCtx, setModal) => AlertDialog(
          title: Text('Win-Back Discount — $fullName'),
          content: SizedBox(
            width: 480,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'Phone: $phone'
                    '${daysSince != null ? ' • Last ordered $daysSince days ago' : ''}'
                    '${favDish.isNotEmpty && favDish != '—' ? ' • Favorite: $favDish' : ''}',
                    style: ViolaType.caption12Semi.copyWith(color: ViolaColors.primary),
                  ),
                  const SizedBox(height: ViolaSpace.s12),
                  SegmentedButton<String>(
                    segments: const [
                      ButtonSegment(value: 'percent', label: Text('% Percent Off')),
                      ButtonSegment(value: 'fixed', label: Text('PKR Fixed Off')),
                    ],
                    selected: {discountType},
                    onSelectionChanged: (s) => setModal(() {
                      discountType = s.first;
                      valCtrl.text = discountType == 'percent' ? '15' : '300';
                    }),
                  ),
                  const SizedBox(height: ViolaSpace.s12),
                  if (discountType == 'percent')
                    Wrap(
                      spacing: ViolaSpace.s8,
                      children: [
                        for (final p in [10, 15, 20, 25])
                          ChoiceChip(
                            label: Text('$p%'),
                            selected: valCtrl.text.trim() == '$p',
                            onSelected: (_) => setModal(() => valCtrl.text = '$p'),
                          ),
                      ],
                    ),
                  const SizedBox(height: ViolaSpace.s8),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: valCtrl,
                          keyboardType: TextInputType.number,
                          onChanged: (_) => setModal(() {}),
                          decoration: InputDecoration(
                            labelText: discountType == 'percent' ? 'Discount %' : 'Discount Amount (PKR)',
                            suffixText: discountType == 'percent' ? '%' : 'PKR',
                          ),
                        ),
                      ),
                      const SizedBox(width: ViolaSpace.s8),
                      Expanded(
                        child: TextField(
                          controller: validDaysCtrl,
                          keyboardType: TextInputType.number,
                          onChanged: (_) => setModal(() {}),
                          decoration: const InputDecoration(
                            labelText: 'Valid for (Days)',
                            suffixText: 'days',
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: ViolaSpace.s8),
                  TextField(
                    controller: reasonCtrl,
                    decoration: const InputDecoration(labelText: 'Offer Note / Reason'),
                  ),
                  const SizedBox(height: ViolaSpace.s12),
                  Container(
                    padding: const EdgeInsets.all(ViolaSpace.s12),
                    decoration: BoxDecoration(
                      color: ViolaColors.surfaceSubtle,
                      borderRadius: BorderRadius.circular(ViolaRadius.md),
                      border: Border.all(color: ViolaColors.border),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            const Expanded(child: Text('Ready-to-Send WhatsApp / SMS Message', style: ViolaType.caption12Semi)),
                            TextButton.icon(
                              onPressed: () async {
                                await Clipboard.setData(ClipboardData(text: buildOfferMessage()));
                                if (dCtx.mounted) {
                                  showToast(dCtx, 'WhatsApp / SMS message copied to clipboard!');
                                }
                              },
                              icon: const Icon(Icons.copy_outlined, size: 16),
                              label: const Text('Copy'),
                            ),
                          ],
                        ),
                        Text(buildOfferMessage(), style: ViolaType.caption12),
                      ],
                    ),
                  ),
                  if (err != null) ...[
                    const SizedBox(height: ViolaSpace.s8),
                    Text(err!, style: ViolaType.caption12Semi.copyWith(color: ViolaColors.danger)),
                  ],
                ],
              ),
            ),
          ),
          actions: [
            if (existingActive && custId != null)
              TextButton(
                onPressed: saving
                    ? null
                    : () async {
                        setModal(() => saving = true);
                        try {
                          await _state.api.post('/api/customers/$custId/winback-discount', {'clear': true});
                          if (dCtx.mounted) Navigator.pop(dCtx, true);
                        } catch (e) {
                          setModal(() {
                            saving = false;
                            err = friendlyError(e);
                          });
                        }
                      },
                child: const Text('Remove Offer', style: TextStyle(color: ViolaColors.danger)),
              ),
            TextButton(onPressed: saving ? null : () => Navigator.pop(dCtx, false), child: const Text('Cancel')),
            ElevatedButton.icon(
              onPressed: saving
                  ? null
                  : () async {
                      final rawVal = int.tryParse(valCtrl.text.trim()) ?? 0;
                      if (rawVal <= 0) {
                        setModal(() => err = 'Enter a discount value greater than 0.');
                        return;
                      }
                      setModal(() {
                        saving = true;
                        err = null;
                      });
                      try {
                        // Ensure customer record exists even for older walk-in phones
                        if (custId == null) {
                          final created = await _state.api.post('/api/customers', {
                            'full_name': fullName,
                            'phone': phone,
                          });
                          custId = toInt((created['customer'] as Map?)?['id']);
                        }
                        final storeValue = discountType == 'percent' ? rawVal : rawVal * 100;
                        await _state.api.post('/api/customers/$custId/winback-discount', {
                          'discount_type': discountType,
                          'discount_value': storeValue,
                          'valid_days': int.tryParse(validDaysCtrl.text.trim()) ?? 7,
                          'reason': reasonCtrl.text.trim(),
                          'contact_note': 'Assigned ${discountType == 'percent' ? '$rawVal%' : 'PKR $rawVal'} win-back offer',
                        });
                        if (dCtx.mounted) Navigator.pop(dCtx, true);
                      } catch (e) {
                        setModal(() {
                          saving = false;
                          err = friendlyError(e);
                        });
                      }
                    },
              icon: const Icon(Icons.local_offer_outlined, size: 18),
              label: Text(saving ? 'Saving...' : 'Activate Discount'),
            ),
          ],
        ),
      ),
    );
    valCtrl.dispose();
    validDaysCtrl.dispose();
    reasonCtrl.dispose();
    if (saved == true && mounted) {
      setState(() => _notice = 'Win-back discount updated for $fullName ($phone). POS will auto-detect it when they order!');
      _loadPeopleHistory();
    }
  }

  void _showPersonDishes(Map<String, dynamic> person) {
    final dishes = (person['dishes_eaten'] as List? ?? []).cast<Map<String, dynamic>>();
    final daysSince = person['days_since_last_order'];
    showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('${person['full_name']} (${person['phone']})'),
        content: SizedBox(
          width: 460,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${toInt(person['order_count'])} orders (${toInt(person['takeaway_orders_count'])} takeaway) · Total Spent ${formatPkr(person['total_spent_paisa'])}',
                  style: ViolaType.body14Semi,
                ),
                if (daysSince != null) ...[
                  const SizedBox(height: 4),
                  Text(
                    'Last ordered: $daysSince ${toInt(daysSince) == 1 ? 'day' : 'days'} ago (${formatDateTimePkt(person['last_visit_at'])})',
                    style: ViolaType.caption12Semi.copyWith(
                      color: toInt(daysSince) >= 7 ? ViolaColors.warning : ViolaColors.success,
                    ),
                  ),
                ],
                if (person['last_contacted_at'] != null) ...[
                  const SizedBox(height: 4),
                  Text(
                    'Last contacted: ${formatDateTimePkt(person['last_contacted_at'])} — ${person['last_contact_note'] ?? ''}',
                    style: ViolaType.caption12.copyWith(color: ViolaColors.muted),
                  ),
                ],
                const SizedBox(height: ViolaSpace.s12),
                const Text('Dishes Eaten:', style: ViolaType.body14Bold),
                const SizedBox(height: ViolaSpace.s8),
                if (dishes.isEmpty)
                  Text('No completed food orders yet.', style: ViolaType.body14.copyWith(color: ViolaColors.muted))
                else
                  for (final d in dishes)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Row(
                        children: [
                          Expanded(child: Text('${d['item_name']}', style: ViolaType.body14Semi)),
                          Text('${toInt(d['qty_eaten'])}×', style: ViolaType.body14Bold),
                          const SizedBox(width: 12),
                          Text(formatPkr(d['spend_paisa']), style: ViolaType.amount14()),
                        ],
                      ),
                    ),
              ],
            ),
          ),
        ),
        actions: [
          OutlinedButton.icon(
            onPressed: () {
              Navigator.pop(ctx);
              _giveWinbackDiscount(person);
            },
            icon: const Icon(Icons.local_offer_outlined, size: 18),
            label: const Text('Give Win-Back Discount'),
          ),
          ElevatedButton(onPressed: () => Navigator.pop(ctx), child: const Text('Close')),
        ],
      ),
    );
  }

  Widget _peopleHistoryView() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Quick Inactive / Win-Back Check Strip
        Wrap(
          spacing: ViolaSpace.s8,
          runSpacing: ViolaSpace.s8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            ChoiceChip(
              label: const Text('All People'),
              selected: _inactiveDaysFilter == 0,
              onSelected: (_) {
                setState(() => _inactiveDaysFilter = 0);
                _loadPeopleHistory();
              },
            ),
            ChoiceChip(
              avatar: const Icon(Icons.schedule_outlined, size: 16),
              label: Text('Inactive 7+ days ($_inactive7dCount)'),
              selected: _inactiveDaysFilter == 7,
              onSelected: (_) {
                setState(() {
                  _inactiveDaysFilter = 7;
                  _historySortBy = 'inactive_days';
                  _historySortDir = 'desc';
                });
                _loadPeopleHistory();
              },
            ),
            ChoiceChip(
              label: Text('14+ days ($_inactive14dCount)'),
              selected: _inactiveDaysFilter == 14,
              onSelected: (_) {
                setState(() {
                  _inactiveDaysFilter = 14;
                  _historySortBy = 'inactive_days';
                  _historySortDir = 'desc';
                });
                _loadPeopleHistory();
              },
            ),
            ChoiceChip(
              label: Text('30+ days ($_inactive30dCount)'),
              selected: _inactiveDaysFilter == 30,
              onSelected: (_) {
                setState(() {
                  _inactiveDaysFilter = 30;
                  _historySortBy = 'inactive_days';
                  _historySortDir = 'desc';
                });
                _loadPeopleHistory();
              },
            ),
            ActionChip(
              avatar: const Icon(Icons.tune_outlined, size: 16),
              label: Text(
                _inactiveDaysFilter > 0 && ![7, 14, 30].contains(_inactiveDaysFilter)
                    ? 'Inactive $_inactiveDaysFilter+ days'
                    : 'Custom Days…',
              ),
              onPressed: _pickCustomInactiveDays,
            ),
            FilterChip(
              label: const Text('Takeaway Only'),
              selected: _orderTypeFilter == 'takeaway',
              onSelected: (sel) {
                setState(() => _orderTypeFilter = sel ? 'takeaway' : 'all');
                _loadPeopleHistory();
              },
            ),
            if (_activeOffersCount > 0)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: ViolaColors.successBg,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: ViolaColors.successBorder),
                ),
                child: Text(
                  '$_activeOffersCount Active Win-Back Offer${_activeOffersCount == 1 ? '' : 's'}',
                  style: ViolaType.caption12Semi.copyWith(color: ViolaColors.success),
                ),
              ),
          ],
        ),
        const SizedBox(height: ViolaSpace.s12),
        Wrap(
          spacing: ViolaSpace.s8,
          runSpacing: ViolaSpace.s8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            SizedBox(
              width: 220,
              child: TextField(
                controller: _historySearch,
                decoration: const InputDecoration(
                  labelText: 'Search phone, name, or dish',
                  prefixIcon: Icon(Icons.search_outlined, size: 18),
                ),
                onSubmitted: (_) => _loadPeopleHistory(),
              ),
            ),
            SizedBox(
              width: 195,
              child: DropdownButtonFormField<String>(
                initialValue: _availableDishes.contains(_dishFilter) ? _dishFilter : '',
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Filter by what they eat'),
                items: [
                  const DropdownMenuItem(value: '', child: Text('All dishes')),
                  for (final dish in _availableDishes)
                    DropdownMenuItem(value: dish, child: Text(dish, overflow: TextOverflow.ellipsis)),
                ],
                onChanged: (v) {
                  setState(() => _dishFilter = v ?? '');
                  _loadPeopleHistory();
                },
              ),
            ),
            SizedBox(
              width: 205,
              child: DropdownButtonFormField<String>(
                initialValue: _historySortBy,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Sort by'),
                items: const [
                  DropdownMenuItem(value: 'inactive_days', child: Text('Days Since Last Order')),
                  DropdownMenuItem(value: 'phone', child: Text('Phone Number')),
                  DropdownMenuItem(value: 'dish', child: Text('What They Eat (Dish)')),
                  DropdownMenuItem(value: 'total_spent', child: Text('Total Spent')),
                  DropdownMenuItem(value: 'total_visits', child: Text('Total Visits')),
                  DropdownMenuItem(value: 'name', child: Text('Customer Name')),
                ],
                onChanged: (v) {
                  if (v == null) return;
                  setState(() => _historySortBy = v);
                  _loadPeopleHistory();
                },
              ),
            ),
            OutlinedButton.icon(
              onPressed: () {
                setState(() => _historySortDir = _historySortDir == 'asc' ? 'desc' : 'asc');
                _loadPeopleHistory();
              },
              icon: Icon(_historySortDir == 'asc' ? Icons.arrow_upward : Icons.arrow_downward, size: 16),
              label: Text(_historySortDir == 'asc' ? 'Asc' : 'Desc'),
            ),
            ElevatedButton.icon(
              onPressed: _loadingHistory ? null : _loadPeopleHistory,
              icon: const Icon(Icons.filter_alt_outlined, size: 18),
              label: const Text('Apply'),
            ),
          ],
        ),
        const SizedBox(height: ViolaSpace.s12),
        if (_loadingHistory) const LinearProgressIndicator(minHeight: 2),
        Expanded(
          child: _peopleHistory.isEmpty
              ? EmptyStatePanel(
                  icon: Icons.restaurant_menu_outlined,
                  title: _inactiveDaysFilter > 0
                      ? 'No customers inactive for $_inactiveDaysFilter+ days'
                      : 'No people history matching filter',
                  message: 'Enter phone number & name on POS Takeaway orders to automatically track every customer, check who hasn\'t ordered in a week, and send win-back discounts.',
                )
              : ListView.separated(
                  itemCount: _peopleHistory.length,
                  separatorBuilder: (_, __) => const SizedBox(height: ViolaSpace.s8),
                  itemBuilder: (_, i) {
                    final p = _peopleHistory[i];
                    final summary = (p['dishes_summary'] ?? '').toString();
                    final daysSince = p['days_since_last_order'];
                    final daysInt = daysSince == null ? null : toInt(daysSince);
                    final hasOffer = p['has_active_winback_discount'] == true;
                    final wbType = (p['winback_discount_type'] ?? '').toString();
                    final wbVal = toInt(p['winback_discount_value']);
                    final wbBadge = wbType == 'percent' ? '$wbVal% OFF Active' : '${formatPkr(wbVal)} OFF Active';

                    Color daysBg = ViolaColors.surfaceSubtle;
                    Color daysFg = ViolaColors.muted;
                    String daysText = 'No orders yet';
                    if (daysInt != null) {
                      daysText = daysInt == 0 ? 'Ordered today' : '$daysInt ${daysInt == 1 ? 'day' : 'days'} ago';
                      if (daysInt >= 14) {
                        daysBg = ViolaColors.dangerBg;
                        daysFg = ViolaColors.danger;
                      } else if (daysInt >= 7) {
                        daysBg = ViolaColors.warningBg;
                        daysFg = ViolaColors.warning;
                      } else {
                        daysBg = ViolaColors.successBg;
                        daysFg = ViolaColors.success;
                      }
                    }

                    return Material(
                      color: ViolaColors.surface,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(ViolaRadius.md),
                        side: BorderSide(
                          color: hasOffer
                              ? ViolaColors.successBorder
                              : (daysInt != null && daysInt >= 7 ? ViolaColors.warningBorder : ViolaColors.border),
                        ),
                      ),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(ViolaRadius.md),
                        onTap: () => _showPersonDishes(p),
                        child: Padding(
                          padding: const EdgeInsets.all(ViolaSpace.s12),
                          child: Row(
                            children: [
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Wrap(
                                      spacing: ViolaSpace.s8,
                                      runSpacing: 4,
                                      crossAxisAlignment: WrapCrossAlignment.center,
                                      children: [
                                        Text('${p['full_name']}', style: ViolaType.body14Bold),
                                        Container(
                                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                          decoration: BoxDecoration(
                                            color: ViolaColors.primaryTint,
                                            borderRadius: BorderRadius.circular(6),
                                          ),
                                          child: Text('${p['phone']}', style: ViolaType.caption12Semi.copyWith(color: ViolaColors.primary)),
                                        ),
                                        Container(
                                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                          decoration: BoxDecoration(
                                            color: daysBg,
                                            borderRadius: BorderRadius.circular(6),
                                          ),
                                          child: Text(daysText, style: ViolaType.caption12Semi.copyWith(color: daysFg)),
                                        ),
                                        if (toInt(p['takeaway_orders_count']) > 0)
                                          Container(
                                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                            decoration: BoxDecoration(
                                              color: ViolaColors.surfaceSubtle,
                                              borderRadius: BorderRadius.circular(6),
                                            ),
                                            child: Text('Takeaway (${toInt(p['takeaway_orders_count'])})', style: ViolaType.caption12),
                                          ),
                                        if (hasOffer)
                                          Container(
                                            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                            decoration: BoxDecoration(
                                              color: ViolaColors.successBg,
                                              borderRadius: BorderRadius.circular(6),
                                              border: Border.all(color: ViolaColors.successBorder),
                                            ),
                                            child: Text(wbBadge, style: ViolaType.caption12Semi.copyWith(color: ViolaColors.success)),
                                          ),
                                      ],
                                    ),
                                    const SizedBox(height: 4),
                                    Text(
                                      'Favorite: ${p['favorite_dish'] ?? '—'}'
                                      '${summary.isNotEmpty ? ' • Eats: $summary' : ''}',
                                      style: ViolaType.caption12.copyWith(color: ViolaColors.ink),
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(width: ViolaSpace.s8),
                              Column(
                                crossAxisAlignment: CrossAxisAlignment.end,
                                children: [
                                  Text(formatPkr(p['total_spent_paisa']), style: ViolaType.amount14()),
                                  Text('${toInt(p['order_count'])} orders', style: ViolaType.caption12),
                                  const SizedBox(height: 4),
                                  OutlinedButton.icon(
                                    style: OutlinedButton.styleFrom(
                                      visualDensity: VisualDensity.compact,
                                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                                    ),
                                    onPressed: () => _giveWinbackDiscount(p),
                                    icon: const Icon(Icons.local_offer_outlined, size: 14),
                                    label: Text(hasOffer ? 'Edit Offer' : 'Give Discount', style: ViolaType.caption12Semi),
                                  ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                ),
        ),
      ],
    );
  }

  // ------------------------------------------------------------- attendance

  Widget _statusPill(String status) {
    final on = status == 'clocked_in';
    return StatusPill(
      label: on ? 'Clocked in' : 'Clocked out',
      fg: on ? ViolaColors.success : ViolaColors.muted,
      bg: on ? ViolaColors.successBg : ViolaColors.surfaceSubtle,
      borderColor: on ? ViolaColors.successBorder : ViolaColors.border,
    );
  }

  Widget _attendanceView() {
    final open = _myOpenShift;
    final since = open == null ? null : DateTime.tryParse(open['clock_in_at']?.toString() ?? '');
    return ListView(
      children: [
        if (_canClock || _canStaff)
          ViolaPanel(
            title: 'My Shift & Fingerprint Biometric Attendance',
            trailing: _statusPill(open == null ? 'clocked_out' : 'clocked_in'),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  open == null
                      ? 'You are not clocked in. Clock in with PIN or Fingerprint scanner.'
                      : 'Clocked in at ${formatTimePkt(open['clock_in_at'])}'
                          '${since == null ? '' : ', ${formatWait(DateTime.now().toUtc().difference(since))} so far'}.',
                  style: ViolaType.body14,
                ),
                const SizedBox(height: ViolaSpace.s12),
                Wrap(
                  spacing: ViolaSpace.s8,
                  runSpacing: ViolaSpace.s8,
                  children: [
                    if (_canClock)
                      ElevatedButton.icon(
                        onPressed: _loading || _clockBusy ? null : () => _clock(open == null),
                        icon: Icon(open == null ? Icons.login_outlined : Icons.logout_outlined, size: 18),
                        label: Text(open == null ? 'Clock in now' : 'Clock out now'),
                      ),
                    OutlinedButton.icon(
                      onPressed: _loading ? null : _fingerprintPunch,
                      icon: const Icon(Icons.fingerprint, size: 18),
                      label: const Text('Fingerprint Punch'),
                    ),
                    if (_canStaff)
                      OutlinedButton.icon(
                        onPressed: _loading ? null : _enrollFingerprint,
                        icon: const Icon(Icons.add_moderator_outlined, size: 18),
                        label: const Text('Enroll Fingerprint'),
                      ),
                  ],
                ),
                if (_clockError != null) ...[
                  const SizedBox(height: ViolaSpace.s12),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Icon(Icons.error_outline, size: 20, color: ViolaColors.danger),
                      const SizedBox(width: ViolaSpace.s8),
                      Expanded(child: Text(_clockError!, style: ViolaType.body14Semi.copyWith(color: ViolaColors.danger))),
                    ],
                  ),
                ],
              ],
            ),
          ),
        if (_canClock || _canStaff) const SizedBox(height: ViolaSpace.s16),
        ViolaPanel(
          title: _seesAllHours ? 'Hours worked, everyone' : 'Hours worked',
          child: _attSummary.isEmpty
              ? Text('No hours recorded yet.', style: ViolaType.body14.copyWith(color: ViolaColors.muted))
              : Column(
                  children: [
                    for (var i = 0; i < _attSummary.length; i++)
                      Container(
                        padding: const EdgeInsets.symmetric(vertical: ViolaSpace.s8),
                        decoration: BoxDecoration(
                          border: i == 0 ? null : const Border(top: BorderSide(color: ViolaColors.border)),
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text('${_attSummary[i]['full_name']}', style: ViolaType.body14Semi),
                                  Text(
                                    '${prettyCode(_attSummary[i]['role'])}, ${toInt(_attSummary[i]['shift_count'])} shift${toInt(_attSummary[i]['shift_count']) == 1 ? '' : 's'}',
                                    style: ViolaType.caption12,
                                  ),
                                ],
                              ),
                            ),
                            Text('${_attSummary[i]['total_hours']} h', style: ViolaType.amount14()),
                          ],
                        ),
                      ),
                  ],
                ),
        ),
        const SizedBox(height: ViolaSpace.s16),
        ViolaPanel(
          title: 'Recent clock records (editable with audit reason)',
          child: _attendance.isEmpty
              ? Text('No clock records yet. They appear after the first clock in.', style: ViolaType.body14.copyWith(color: ViolaColors.muted))
              : Column(
                  children: [
                    for (var i = 0; i < _attendance.length; i++)
                      Container(
                        padding: const EdgeInsets.symmetric(vertical: ViolaSpace.s8),
                        decoration: BoxDecoration(
                          border: i == 0 ? null : const Border(top: BorderSide(color: ViolaColors.border)),
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Wrap(
                                    spacing: 6,
                                    crossAxisAlignment: WrapCrossAlignment.center,
                                    children: [
                                      Text(
                                        '${_attendance[i]['full_name']}, ${formatDayShort(_attendance[i]['business_date'])}',
                                        style: ViolaType.body14Semi,
                                      ),
                                      if ((_attendance[i]['verification_method'] ?? '').toString().isNotEmpty)
                                        Container(
                                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                          decoration: BoxDecoration(
                                            color: _attendance[i]['verification_method'].toString().contains('finger') ||
                                                    _attendance[i]['verification_method'].toString().contains('bio')
                                                ? ViolaColors.successBg
                                                : ViolaColors.surfaceSubtle,
                                            borderRadius: BorderRadius.circular(6),
                                          ),
                                          child: Text(
                                            prettyCode(_attendance[i]['verification_method']),
                                            style: ViolaType.caption12Semi,
                                          ),
                                        ),
                                      if (toInt(_attendance[i]['late_minutes']) > 0)
                                        Text(
                                          'Late ${toInt(_attendance[i]['late_minutes'])}m',
                                          style: ViolaType.caption12Semi.copyWith(color: ViolaColors.warning),
                                        ),
                                    ],
                                  ),
                                  Text(
                                    'In ${formatTimePkt(_attendance[i]['clock_in_at'])}'
                                    '${_attendance[i]['clock_out_at'] == null ? '' : ', out ${formatTimePkt(_attendance[i]['clock_out_at'])}'}'
                                    '${_attendance[i]['status'] == 'clocked_in' ? '' : ', worked ${formatWait(Duration(minutes: toInt(_attendance[i]['worked_minutes'])))}'}',
                                    style: ViolaType.caption12,
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: ViolaSpace.s8),
                            if (_seesAllHours)
                              IconButton(
                                tooltip: 'Edit clock record',
                                onPressed: () => _editAttendance(_attendance[i]),
                                icon: const Icon(Icons.edit_outlined, size: 18, color: ViolaColors.primary),
                              ),
                            _statusPill('${_attendance[i]['status']}'),
                          ],
                        ),
                      ),
                  ],
                ),
        ),
      ],
    );
  }

  // ------------------------------------------------------------------ staff

  Widget _staffView() {
    return ListView(
      children: [
        Text(
          'Owner and Manager accounts can be created or edited here. Permissions are customized under Settings → Access.',
          style: ViolaType.body14.copyWith(color: ViolaColors.muted),
        ),
        if (_state.hasPerm(Permissions.accessManage)) ...[
          const SizedBox(height: ViolaSpace.s8),
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              onPressed: () => _state.openScreen('settings', section: 'access'),
              icon: const Icon(Icons.admin_panel_settings_outlined, size: 20),
              label: const Text('Open Access settings'),
            ),
          ),
        ],
        const SizedBox(height: ViolaSpace.s16),
        if (_staff.isEmpty)
          const EmptyStatePanel(
            icon: Icons.badge_outlined,
            title: 'No staff accounts found',
            message: 'Accounts created under Access in Settings appear here.',
          )
        else
          for (final s in _staff)
            Padding(
              padding: const EdgeInsets.only(bottom: ViolaSpace.s8),
              child: Container(
                padding: const EdgeInsets.all(ViolaSpace.s16),
                decoration: _cardDecoration,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('${s['full_name']}', style: ViolaType.body16Bold),
                          Text('@${s['username']}', style: ViolaType.body14.copyWith(color: ViolaColors.muted)),
                          if ('${s['email'] ?? ''}'.isNotEmpty || '${s['phone'] ?? ''}'.isNotEmpty)
                            Text(
                              [
                                if ('${s['email'] ?? ''}'.isNotEmpty) '${s['email']}',
                                if ('${s['phone'] ?? ''}'.isNotEmpty) '${s['phone']}',
                              ].join(', '),
                              style: ViolaType.caption12,
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(width: ViolaSpace.s8),
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.end,
                      children: [
                        Text(prettyCode(s['role']), style: ViolaType.body14Semi),
                        Text(
                          s['is_active'] == false ? 'Inactive' : 'Active',
                          style: ViolaType.caption12Semi.copyWith(
                            color: s['is_active'] == false ? ViolaColors.warning : ViolaColors.success,
                          ),
                        ),
                        if (_canManageStaff) ...[
                          const SizedBox(height: ViolaSpace.s4),
                          OutlinedButton(
                            onPressed: () => _openStaffForm(s),
                            child: const Text('Edit'),
                          ),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
            ),
      ],
    );
  }

  // --------------------------------------------------------------- activity

  Widget _activityView() {
    if (_audits.isEmpty) {
      return const EmptyStatePanel(
        icon: Icons.fact_check_outlined,
        title: 'No activity recorded yet',
        message: 'Price edits, voids, refunds, stock adjustments and reversals are listed here.',
      );
    }
    return ListView.separated(
      itemCount: _audits.length,
      separatorBuilder: (_, __) => const SizedBox(height: ViolaSpace.s8),
      itemBuilder: (_, i) {
        final a = _audits[i];
        final reason = (a['reason']?.toString() ?? '').trim();
        return Container(
          padding: const EdgeInsets.all(ViolaSpace.s16),
          decoration: _cardDecoration,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      prettyCode('${a['action']}'.replaceAll('.', '_')),
                      style: ViolaType.body14Bold,
                    ),
                  ),
                  const SizedBox(width: ViolaSpace.s8),
                  Text(formatDateTimePkt(a['created_at']), style: ViolaType.caption12),
                ],
              ),
              const SizedBox(height: ViolaSpace.s4),
              Text(
                'By ${a['actor_name'] ?? 'the system'}'
                '${a['approved_by_name'] != null ? ', approved by ${a['approved_by_name']}' : ''}'
                '${reason.isEmpty ? '' : '. Reason: $reason'}',
                style: ViolaType.body14.copyWith(color: ViolaColors.muted),
              ),
            ],
          ),
        );
      },
    );
  }
}
