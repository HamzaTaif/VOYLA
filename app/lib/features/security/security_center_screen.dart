import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:viola_shared/viola_shared.dart';
import '../../core/format/labels.dart';
import '../../core/security/security_capture.dart';
import '../../core/state/app_state.dart';
import '../../core/theme/viola_theme.dart';
import '../../core/widgets/common_widgets.dart';
import '../pos/pos_dialogs.dart' show OptionChip;

/// Owner-only Anti-Theft & Security Center:
/// 1. Suspicious Incidents & Automatically Captured Screenshots (with SHA-256 hash chain verification)
/// 2. Full Staff Login Report (login count, PKT timestamps, failed attempts & every action done)
/// 3. Security Guard Rules (High-Value Bill Threshold, Sensitive Access PIN, Repeated Login Alert, Auto-Screenshot)
class SecurityCenterScreen extends StatefulWidget {
  final ViolaAppState state;
  const SecurityCenterScreen({super.key, required this.state});

  @override
  State<SecurityCenterScreen> createState() => _SecurityCenterScreenState();
}

class _SecurityCenterScreenState extends State<SecurityCenterScreen> {
  String _tab = 'incidents';
  bool _loading = true;
  String? _error;

  Map<String, dynamic> _incidentsData = {};
  Map<String, dynamic> _loginReport = {};
  Map<String, dynamic> _bizSettings = {};

  final _thresholdCtrl = TextEditingController();
  final _pinCtrl = TextEditingController();
  final _maxLoginsCtrl = TextEditingController();
  bool _autoScreenshot = true;
  bool _savingRules = false;

  int _lastTick = 0;
  Timer? _tickDebounce;

  @override
  void initState() {
    super.initState();
    _lastTick = widget.state.realtimeTick;
    widget.state.addListener(_onAppState);
    _load();
  }

  @override
  void dispose() {
    _tickDebounce?.cancel();
    widget.state.removeListener(_onAppState);
    _thresholdCtrl.dispose();
    _pinCtrl.dispose();
    _maxLoginsCtrl.dispose();
    super.dispose();
  }

  void _onAppState() {
    if (!mounted) return;
    if (widget.state.realtimeTick != _lastTick) {
      _lastTick = widget.state.realtimeTick;
      final ev = widget.state.lastRealtimeEvent;
      if (ev == null || ev == 'security.incident' || ev == 'settings.updated' || ev == 'staff.updated') {
        _tickDebounce?.cancel();
        _tickDebounce = Timer(const Duration(seconds: 1), () {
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
      final results = await Future.wait([
        widget.state.api.get('/api/security/incidents'),
        widget.state.api.get('/api/security/login-report'),
        widget.state.api.get('/api/settings/business'),
      ]);
      final biz = (results[2]['business'] as Map<String, dynamic>?) ?? {};
      if (mounted) {
        setState(() {
          _incidentsData = results[0];
          _loginReport = results[1];
          _bizSettings = biz;
          _thresholdCtrl.text = (toInt(biz['high_value_bill_threshold_paisa'], 1200000) / 100).toStringAsFixed(0);
          _maxLoginsCtrl.text = toInt(biz['max_logins_per_hour_alert'], 5).toString();
          _autoScreenshot = biz['auto_screenshot_on_suspicious'] != false;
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

  Future<void> _markReviewed(int id) async {
    try {
      await widget.state.api.patch('/api/security/incidents/$id/review');
      if (mounted) showToast(context, 'Incident marked reviewed.');
      await _load();
    } catch (e) {
      if (mounted) showToast(context, friendlyError(e), isError: true);
    }
  }

  Future<void> _saveSecurityRules() async {
    setState(() => _savingRules = true);
    try {
      final thresholdPkr = double.tryParse(_thresholdCtrl.text.trim()) ?? 12000;
      final maxLogins = int.tryParse(_maxLoginsCtrl.text.trim()) ?? 5;
      await widget.state.api.put('/api/settings/business', {
        'high_value_bill_threshold_paisa': (thresholdPkr * 100).round(),
        'max_logins_per_hour_alert': maxLogins.clamp(2, 50),
        'auto_screenshot_on_suspicious': _autoScreenshot,
        if (_pinCtrl.text.trim().isNotEmpty) 'sensitive_access_pin': _pinCtrl.text.trim(),
      });
      _pinCtrl.clear();
      if (mounted) showToast(context, 'Security guard settings saved!');
      await _load();
    } catch (e) {
      if (mounted) showToast(context, friendlyError(e), isError: true);
    } finally {
      if (mounted) setState(() => _savingRules = false);
    }
  }

  void _viewScreenshot(String b64, String title) {
    try {
      final bytes = base64Decode(b64);
      showDialog(
        context: context,
        builder: (dCtx) => AlertDialog(
          title: Text('Captured Evidence — $title'),
          content: SizedBox(
            width: 720,
            child: InteractiveViewer(child: Image.memory(bytes, fit: BoxFit.contain)),
          ),
          actions: [
            ElevatedButton(onPressed: () => Navigator.pop(dCtx), child: const Text('Close')),
          ],
        ),
      );
    } catch (_) {
      showToast(context, 'Screenshot data could not be decoded.', isError: true);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.state.hasPerm(Permissions.securityView)) {
      return const EmptyStatePanel(
        icon: Icons.lock_outline,
        title: 'Owner Access Only',
        message: 'Security incidents, login history, and captured screenshots are restricted to the Owner.',
      );
    }

    final gutter = pageGutter(context);
    final integrity = (_incidentsData['integrity'] as Map<String, dynamic>?) ?? {};
    final isIntact = integrity['is_intact'] != false;
    final incidents = (_incidentsData['incidents'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();
    final unreviewed = toInt(_incidentsData['unreviewed_count']);

    return Scaffold(
      backgroundColor: ViolaColors.canvas,
      body: RefreshIndicator(
        onRefresh: _load,
        child: ListView(
          padding: EdgeInsets.all(gutter),
          children: [
            PageHeader(
              title: 'Security & Anti-Theft Center',
              subtitle: 'Tamper-evident audit chain, login frequency monitor, and automatic suspicious screenshots',
              actions: [
                OutlinedButton.icon(
                  onPressed: () async {
                    await SecurityCaptureService.instance.captureAndReport(
                      state: widget.state,
                      incidentType: 'suspicious_screenshot',
                      severity: 'medium',
                      title: 'Manual Owner Security Snapshot',
                      description: 'Owner triggered a live screen audit capture.',
                      routeName: 'security',
                    );
                    if (!context.mounted) return;
                    showToast(context, 'Live screen snapshot captured & hash-chained.');
                    await _load();
                  },
                  icon: const Icon(Icons.camera_alt_outlined, size: 18),
                  label: const Text('Test Auto-Screenshot'),
                ),
                IconButton(onPressed: _load, icon: const Icon(Icons.refresh)),
              ],
            ),
            const SizedBox(height: ViolaSpace.s12),
            // Integrity & alert status banner
            Container(
              padding: const EdgeInsets.all(ViolaSpace.s12),
              decoration: BoxDecoration(
                color: isIntact ? ViolaColors.successBg : ViolaColors.dangerBg,
                borderRadius: BorderRadius.circular(ViolaRadius.md),
                border: Border.all(color: isIntact ? ViolaColors.successBorder : ViolaColors.dangerBorder),
              ),
              child: Wrap(
                spacing: ViolaSpace.s16,
                runSpacing: ViolaSpace.s8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        isIntact ? Icons.verified_user_outlined : Icons.gpp_bad_outlined,
                        color: isIntact ? ViolaColors.success : ViolaColors.danger,
                      ),
                      const SizedBox(width: 8),
                      Text(
                        isIntact
                            ? 'Audit & Incident Hash Chain: VERIFIED INTACT (${toInt(integrity['checked_incidents'])} records)'
                            : 'WARNING: Tampered security records detected!',
                        style: ViolaType.body14Bold.copyWith(
                          color: isIntact ? ViolaColors.success : ViolaColors.danger,
                        ),
                      ),
                    ],
                  ),
                  Text('Unreviewed alerts: $unreviewed', style: ViolaType.body14Semi),
                ],
              ),
            ),
            const SizedBox(height: ViolaSpace.s12),
            Wrap(
              spacing: ViolaSpace.s8,
              runSpacing: ViolaSpace.s8,
              children: [
                OptionChip(
                  label: 'Incidents & Screenshots (${incidents.length})',
                  selected: _tab == 'incidents',
                  onTap: () => setState(() => _tab = 'incidents'),
                ),
                OptionChip(
                  label: 'Login & Action Timeline',
                  selected: _tab == 'logins',
                  onTap: () => setState(() => _tab = 'logins'),
                ),
                OptionChip(
                  label: 'PIN & Guard Rules',
                  selected: _tab == 'rules',
                  onTap: () => setState(() => _tab = 'rules'),
                ),
              ],
            ),
            const SizedBox(height: ViolaSpace.s16),
            if (_loading)
              const Center(child: Padding(padding: EdgeInsets.all(40), child: CircularProgressIndicator()))
            else if (_error != null)
              ErrorRetryPanel(message: _error!, onRetry: _load)
            else if (_tab == 'incidents')
              _buildIncidentsTab(incidents)
            else if (_tab == 'logins')
              _buildLoginsTab()
            else
              _buildRulesTab(),
          ],
        ),
      ),
    );
  }

  Widget _buildIncidentsTab(List<Map<String, dynamic>> incidents) {
    if (incidents.isEmpty) {
      return const EmptyStatePanel(
        icon: Icons.shield_outlined,
        title: 'No Security Incidents',
        message: 'Suspicious logins, unauthorized post-KOT violations, safe withdrawal attempts, and auto-captured screenshots will appear here.',
      );
    }
    return Column(
      children: [
        for (final inc in incidents)
          Container(
            margin: const EdgeInsets.only(bottom: ViolaSpace.s12),
            padding: const EdgeInsets.all(ViolaSpace.s16),
            decoration: BoxDecoration(
              color: ViolaColors.surface,
              borderRadius: BorderRadius.circular(ViolaRadius.md),
              border: Border.all(
                color: inc['severity'] == 'critical' ? ViolaColors.dangerBorder : ViolaColors.border,
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(
                        color: inc['severity'] == 'critical' ? ViolaColors.dangerBg : ViolaColors.warningBg,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Text(
                        (inc['severity'] ?? 'high').toString().toUpperCase(),
                        style: ViolaType.caption12Semi.copyWith(
                          color: inc['severity'] == 'critical' ? ViolaColors.danger : ViolaColors.warning,
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(child: Text((inc['title'] ?? '').toString(), style: ViolaType.body16Bold)),
                    Text(formatDateTimePkt(inc['created_at']), style: ViolaType.caption12),
                  ],
                ),
                const SizedBox(height: 6),
                Text((inc['description'] ?? '').toString(), style: ViolaType.body14),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 12,
                  runSpacing: 4,
                  children: [
                    Text('Actor: ${inc['actor_full_name'] ?? inc['actor_username'] ?? 'Unknown'}', style: ViolaType.caption12Semi),
                    if (toInt(inc['amount_paisa']) > 0)
                      Text('Amount: ${formatPkr(inc['amount_paisa'])}', style: ViolaType.caption12Semi),
                    Text('Type: ${prettyCode(inc['incident_type'])}', style: ViolaType.caption12),
                  ],
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: ViolaSpace.s8,
                  children: [
                    if ((inc['screenshot_base64'] ?? '').toString().isNotEmpty)
                      OutlinedButton.icon(
                        onPressed: () => _viewScreenshot(
                          inc['screenshot_base64'].toString(),
                          (inc['title'] ?? 'Incident').toString(),
                        ),
                        icon: const Icon(Icons.image_outlined, size: 18),
                        label: const Text('View Captured Screenshot'),
                      ),
                    if (inc['is_reviewed'] != true)
                      ElevatedButton.icon(
                        onPressed: () => _markReviewed(toInt(inc['id'])),
                        icon: const Icon(Icons.check_outlined, size: 18),
                        label: const Text('Mark Reviewed'),
                      )
                    else
                      Chip(
                        avatar: const Icon(Icons.check_circle, size: 16, color: ViolaColors.success),
                        label: Text('Reviewed by ${inc['reviewed_by_name'] ?? 'Owner'}'),
                      ),
                  ],
                ),
              ],
            ),
          ),
      ],
    );
  }

  Widget _buildLoginsTab() {
    final summary = (_loginReport['summary_by_user'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();
    final events = (_loginReport['login_events'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();
    final actions = (_loginReport['user_actions'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ViolaCard(
          title: 'Login Frequency & Suspicion Summary by Person',
          subtitle: 'Flags repeated logins, failed password attempts, and invalid manager PIN entries',
          child: summary.isEmpty
              ? const Text('No login events logged yet.')
              : SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: DataTable(
                    columns: const [
                      DataColumn(label: Text('Staff / User')),
                      DataColumn(label: Text('Role')),
                      DataColumn(label: Text('Logins'), numeric: true),
                      DataColumn(label: Text('Failed Logins'), numeric: true),
                      DataColumn(label: Text('Failed PINs'), numeric: true),
                      DataColumn(label: Text('Suspicious'), numeric: true),
                      DataColumn(label: Text('Last Activity (PKT)')),
                    ],
                    rows: summary.map((s) {
                      final susp = toInt(s['suspicious_count']);
                      return DataRow(cells: [
                        DataCell(Text('${s['full_name']} (@${s['username']})', style: ViolaType.body14Semi)),
                        DataCell(Text(prettyCode(s['role']))),
                        DataCell(Text('${toInt(s['login_count'])}')),
                        DataCell(Text('${toInt(s['failed_login_count'])}')),
                        DataCell(Text('${toInt(s['failed_pin_count'])}')),
                        DataCell(Text(
                          '$susp',
                          style: ViolaType.body14Bold.copyWith(color: susp > 0 ? ViolaColors.danger : ViolaColors.success),
                        )),
                        DataCell(Text(formatDateTimePkt(s['last_event_at']))),
                      ]);
                    }).toList(),
                  ),
                ),
        ),
        const SizedBox(height: ViolaSpace.s16),
        ViolaCard(
          title: 'Exact Login & PIN Event Log (PKT)',
          child: Column(
            children: [
              for (final e in events.take(30))
                ListTile(
                  dense: true,
                  leading: Icon(
                    e['is_suspicious'] == true ? Icons.warning_amber_rounded : Icons.login,
                    color: e['is_suspicious'] == true ? ViolaColors.danger : ViolaColors.primary,
                  ),
                  title: Text('${e['full_name'] ?? e['username_attempted']} — ${prettyCode(e['event_type'])}'),
                  subtitle: Text(
                    '${formatDateTimePkt(e['created_at'])}${(e['suspicious_reason'] ?? '').toString().isNotEmpty ? ' • ${e['suspicious_reason']}' : ''}',
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: ViolaSpace.s16),
        ViolaCard(
          title: 'What Every Person Did (Tamper-Evident Action Log)',
          child: Column(
            children: [
              for (final a in actions.take(40))
                ListTile(
                  dense: true,
                  leading: const Icon(Icons.history, size: 18),
                  title: Text('${a['actor_name'] ?? 'System'} • ${a['action']} (${a['entity_type']} #${a['entity_id']})'),
                  subtitle: Text(
                    '${formatDateTimePkt(a['created_at'])}${(a['reason'] ?? '').toString().isNotEmpty ? ' — ${a['reason']}' : ''}',
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildRulesTab() {
    return ViolaCard(
      title: 'High-Value Table PIN & Anti-Theft Guard Settings',
      subtitle: 'Protect high-value tables (e.g. >= PKR 12,000), Safe withdrawals, and Profit ("Munafa") records',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: _thresholdCtrl,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(
              labelText: 'High-Value Table / Bill Protection Threshold (PKR)',
              helperText: 'Tables/orders at or above this amount require the Security PIN before inspection or editing.',
              prefixText: 'PKR ',
            ),
          ),
          const SizedBox(height: ViolaSpace.s12),
          TextField(
            controller: _pinCtrl,
            obscureText: true,
            keyboardType: TextInputType.number,
            decoration: InputDecoration(
              labelText: _bizSettings['sensitive_pin_configured'] == true
                  ? 'New Security / High-Value PIN (leave blank to keep current)'
                  : 'Set Security / High-Value Access PIN (4-8 digits)',
              helperText: 'Required for high-value bills, Safe withdrawals, and sensitive actions.',
            ),
          ),
          const SizedBox(height: ViolaSpace.s12),
          TextField(
            controller: _maxLoginsCtrl,
            keyboardType: TextInputType.number,
            decoration: const InputDecoration(
              labelText: 'Repeated Login Alert Threshold (logins per hour)',
              helperText: 'Triggers a suspicious security alert when one user signs in more than this many times in 1 hour.',
            ),
          ),
          const SizedBox(height: ViolaSpace.s12),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Automatic Screenshot on Suspicious Activity'),
            subtitle: const Text('Silently captures the live screen when failed PINs, unauthorized violations, or tampering attempts happen.'),
            value: _autoScreenshot,
            onChanged: (v) => setState(() => _autoScreenshot = v),
          ),
          const SizedBox(height: ViolaSpace.s16),
          Align(
            alignment: Alignment.centerLeft,
            child: ElevatedButton.icon(
              onPressed: _savingRules ? null : _saveSecurityRules,
              icon: const Icon(Icons.save_outlined),
              label: Text(_savingRules ? 'Saving...' : 'Save Security Settings'),
            ),
          ),
        ],
      ),
    );
  }
}
