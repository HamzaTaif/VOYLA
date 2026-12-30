import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:viola_shared/viola_shared.dart';
import '../../core/format/labels.dart';
import '../../core/state/app_state.dart';
import '../../core/theme/viola_theme.dart';
import '../../core/widgets/common_widgets.dart';

/// Screen id used by deep links (`state.openScreen('kpra', args: {'status': 'failed', 'kpra_invoice_id': 7})`).
const String kKpraScreenId = 'kpra';

class KpraScreen extends StatefulWidget {
  final ViolaAppState state;
  const KpraScreen({super.key, required this.state});

  @override
  State<KpraScreen> createState() => _KpraScreenState();
}

const Map<String, String> _routeLabels = {
  'simulator': 'Simulated',
  'windows_utility': 'Windows utility',
  'direct_api': 'Direct to KPRA',
};

bool _isSimulated(Map<String, dynamic>? inv) => inv != null && inv['route_mode']?.toString() == 'simulator';

String _statusOf(Map<String, dynamic> r) => (r['status'] ?? '').toString().toLowerCase();

bool _needsAttention(Map<String, dynamic> r) => _statusOf(r) != 'submitted';

String _statusLabel(String s) => switch (s) {
      'submitted' => 'Submitted',
      'pending' => 'Pending',
      'failed' => 'Failed',
      _ => prettyCode(s),
    };

String _reasonOf(Map<String, dynamic> r) {
  final msg = (r['response_message'] ?? '').toString().trim();
  final http = r['http_status'];
  if (msg.isNotEmpty) return msg;
  if (http != null) {
    final code = toInt(http);
    if (code >= 500) return 'KPRA servers are temporarily unavailable. Please retry.';
    if (code == 401 || code == 403) return 'KPRA rejected the POS ID or API key. Check Settings → KPRA.';
    return 'KPRA did not accept the request. Check settings and retry.';
  }
  return 'No reason was returned. Check the connection and retry.';
}

class _KpraScreenState extends State<KpraScreen> {
  List<Map<String, dynamic>> _invoices = [];
  List<Map<String, dynamic>> _creditNotes = [];
  Map<String, dynamic>? _summary;
  bool _loading = true;
  bool _refreshing = false;
  bool _reloadQueued = false;
  bool _bulkRetrying = false;
  String? _loadError;
  DateTime? _updatedAt;

  String _view = 'invoices'; // invoices | credit
  String _filter = 'all'; // all | attention | failed | pending | submitted
  final Set<String> _retrying = {};

  int? _pendingOpenInvoice;
  int _lastNavId = -1;
  int _lastTick = 0;
  bool _wasActive = true;
  Timer? _tickDebounce;

  bool get _canRetry => widget.state.hasPerm(Permissions.kpraRetry);
  bool get _hasData => _updatedAt != null;

  @override
  void initState() {
    super.initState();
    _lastTick = widget.state.realtimeTick;
    widget.state.addListener(_onStateChanged);
    widget.state.navRequest.addListener(_onNavRequest);
    final pending = widget.state.navRequest.value;
    if (pending != null && pending.screen == kKpraScreenId) {
      _lastNavId = pending.id;
      _applyNav(pending, inInit: true);
    }
    _load();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final active = TickerMode.valuesOf(context).enabled;
    if (active && !_wasActive && _hasData) _load(silent: true);
    _wasActive = active;
  }

  @override
  void dispose() {
    _tickDebounce?.cancel();
    widget.state.removeListener(_onStateChanged);
    widget.state.navRequest.removeListener(_onNavRequest);
    super.dispose();
  }

  void _onStateChanged() {
    if (!mounted) return;
    final tick = widget.state.realtimeTick;
    if (tick != _lastTick) {
      _lastTick = tick;
      _tickDebounce?.cancel();
      _tickDebounce = Timer(const Duration(seconds: 1), () {
        if (mounted) _load(silent: true);
      });
    }
    setState(() {}); // permissions may have changed
  }

  void _onNavRequest() {
    final req = widget.state.navRequest.value;
    if (req == null || req.screen != kKpraScreenId || req.id == _lastNavId) return;
    _lastNavId = req.id;
    _applyNav(req);
  }

  void _applyNav(NavRequest req, {bool inInit = false}) {
    void apply() {
      final status = req.args['status']?.toString();
      final id = req.args['kpra_invoice_id'];
      _view = 'invoices';
      if (status == 'failed' || status == 'pending' || status == 'submitted') {
        _filter = status!;
      } else if (status == 'attention') {
        _filter = 'attention';
      }
      if (id != null) _pendingOpenInvoice = toInt(id);
    }

    if (inInit) {
      apply();
    } else {
      setState(apply);
      if (_pendingOpenInvoice != null && _hasData) _openPendingInvoice();
    }
  }

  void _openPendingInvoice() {
    final id = _pendingOpenInvoice;
    if (id == null) return;
    _pendingOpenInvoice = null;
    final found = _invoices.where((i) => toInt(i['id']) == id).toList();
    if (found.isEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) showToast(context, 'That invoice is not in the latest 100. Use Refresh or check older sales.', isError: true);
      });
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _openInvoice(found.first);
    });
  }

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
      final r = await Future.wait([
        api.get('/api/kpra/invoices'),
        api.get('/api/kpra/credit-notes'),
        api.get('/api/kpra/summary'),
      ]);
      _invoices = (r[0]['invoices'] as List? ?? []).cast<Map<String, dynamic>>();
      _creditNotes = (r[1]['credit_notes'] as List? ?? []).cast<Map<String, dynamic>>();
      _summary = r[2];
      _updatedAt = DateTime.now();
      _loadError = null;
    } catch (e) {
      if (!_hasData) {
        _loadError = e.toString();
      } else if (!silent && mounted) {
        showToast(context, 'Could not refresh. Showing the last loaded list. $e', isError: true);
      }
    } finally {
      if (mounted) {
        setState(() {
          _loading = false;
          _refreshing = false;
        });
        if (_hasData) _openPendingInvoice();
        if (_reloadQueued) {
          _reloadQueued = false;
          _load(silent: true);
        }
      }
    }
  }

  Future<void> _retryInvoice(Map<String, dynamic> inv) async {
    final key = 'i${inv['id']}';
    if (_retrying.contains(key)) return;
    setState(() => _retrying.add(key));
    try {
      final res = await widget.state.api.post('/api/kpra/invoices/${inv['id']}/retry');
      final updated = (res['invoice'] as Map?)?.cast<String, dynamic>();
      if (mounted) {
        if (updated != null && _statusOf(updated) == 'submitted') {
          showToast(context, 'Invoice ${inv['invoice_no']} submitted.');
        } else {
          showToast(context, 'Invoice ${inv['invoice_no']} is still not accepted. ${updated == null ? '' : _reasonOf(updated)}', isError: true);
        }
      }
    } catch (e) {
      if (mounted) showToast(context, 'Retry failed. $e', isError: true);
    } finally {
      if (mounted) setState(() => _retrying.remove(key));
      _load(silent: true);
    }
  }

  Future<void> _retryCreditNote(Map<String, dynamic> cn) async {
    final key = 'c${cn['id']}';
    if (_retrying.contains(key)) return;
    setState(() => _retrying.add(key));
    try {
      final res = await widget.state.api.post('/api/kpra/credit-notes/${cn['id']}/retry');
      final updated = (res['credit_note'] as Map?)?.cast<String, dynamic>();
      if (mounted) {
        if (updated != null && _statusOf(updated) == 'submitted') {
          showToast(context, 'Credit note ${cn['credit_note_no']} submitted.');
        } else {
          showToast(context, 'Credit note ${cn['credit_note_no']} is still not accepted. ${updated == null ? '' : _reasonOf(updated)}', isError: true);
        }
      }
    } catch (e) {
      if (mounted) showToast(context, 'Retry failed. $e', isError: true);
    } finally {
      if (mounted) setState(() => _retrying.remove(key));
      _load(silent: true);
    }
  }

  Future<void> _retryAll() async {
    setState(() => _bulkRetrying = true);
    try {
      final r = await widget.state.api.post('/api/kpra/retry-all');
      if (mounted) {
        showToast(context, 'Processed ${r['invoices_processed']} invoice(s) and ${r['credit_notes_processed']} credit note(s).');
      }
    } catch (e) {
      if (mounted) showToast(context, 'Retry failed. $e', isError: true);
    } finally {
      if (mounted) setState(() => _bulkRetrying = false);
      _load(silent: true);
    }
  }

  void _openInvoice(Map<String, dynamic> inv) {
    final detail = _InvoiceDetail(
      state: widget.state,
      invoice: inv,
      canRetry: _canRetry,
      onChanged: () => _load(silent: true),
    );
    if (isPhoneWidth(context)) {
      showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        showDragHandle: true,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(ViolaRadius.lg)),
        ),
        builder: (_) => detail,
      );
    } else {
      showDialog<void>(
        context: context,
        builder: (_) => Dialog(
          child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 600, maxHeight: 720), child: detail),
        ),
      );
    }
  }

  // ---------------------------------------------------------------- build

  List<Map<String, dynamic>> get _current => _view == 'invoices' ? _invoices : _creditNotes;

  bool _matches(Map<String, dynamic> r, String filter) {
    switch (filter) {
      case 'attention':
        return _needsAttention(r);
      case 'failed':
      case 'pending':
      case 'submitted':
        return _statusOf(r) == filter;
      default:
        return true;
    }
  }

  @override
  Widget build(BuildContext context) {
    final gutter = pageGutter(context);
    final attention = _invoices.where(_needsAttention).length + _creditNotes.where(_needsAttention).length;
    final updated = _updatedAt == null ? null : 'Updated ${formatTimePkt(_updatedAt!.toUtc())}';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(gutter, ViolaSpace.s16, gutter, ViolaSpace.s8),
          child: PageHeader(
            title: 'KPRA invoices',
            subtitle: updated ?? 'Tax invoices sent to KPRA for every sale',
            actions: [
              OutlinedButton.icon(
                onPressed: _refreshing ? null : () => _load(),
                icon: const Icon(Icons.refresh_outlined, size: 18),
                label: const Text('Refresh'),
              ),
            ],
            primaryAction: (_canRetry && attention > 0)
                ? ElevatedButton.icon(
                    onPressed: _bulkRetrying ? null : _retryAll,
                    icon: _bulkRetrying
                        ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                        : const Icon(Icons.sync_outlined, size: 18),
                    label: Text('Retry all ($attention)'),
                  )
                : null,
          ),
        ),
        if (_refreshing)
          const LinearProgressIndicator(minHeight: 2, color: ViolaColors.primary)
        else
          const SizedBox(height: 2),
        Expanded(
          child: _loading
              ? const Center(child: CircularProgressIndicator())
              : _loadError != null
                  ? ErrorRetryPanel(message: _loadError!, onRetry: () => _load())
                  : _buildBody(gutter),
        ),
      ],
    );
  }

  Widget _buildBody(double gutter) {
    final phone = isPhoneWidth(context);
    final all = _current;
    final rows = all.where((r) => _matches(r, _filter)).toList();

    int count(String f) => all.where((r) => _matches(r, f)).length;

    final selector = SizedBox(
      width: phone ? double.infinity : 360,
      child: SegmentedButton<String>(
        showSelectedIcon: false,
        segments: [
          ButtonSegment(value: 'invoices', label: Text('Invoices (${_invoices.length})')),
          ButtonSegment(value: 'credit', label: Text('Credit notes (${_creditNotes.length})')),
        ],
        selected: {_view},
        onSelectionChanged: (s) => setState(() {
          _view = s.first;
          _filter = 'all';
        }),
      ),
    );

    final chips = Wrap(
      spacing: ViolaSpace.s8,
      runSpacing: ViolaSpace.s8,
      children: [
        for (final (id, label) in [
          ('all', 'All'),
          ('attention', 'Needs attention'),
          ('failed', 'Failed'),
          ('pending', 'Pending'),
          ('submitted', 'Submitted'),
        ])
          ChoiceChip(
            label: Text('$label (${count(id)})'),
            selected: _filter == id,
            onSelected: (_) => setState(() => _filter = id),
          ),
      ],
    );

    final simulatedCount = _invoices.where(_isSimulated).length;
    final cashMode = (_summary?['cash_mode'] as Map<String, dynamic>?) ?? const {};
    final cardMode = (_summary?['card_digital_mode'] as Map<String, dynamic>?) ?? const {};
    final channels = (_summary?['by_payment_channel'] as List? ?? []).cast<Map<String, dynamic>>();

    return ListView(
      key: PageStorageKey('kpra-$_view'),
      padding: EdgeInsets.fromLTRB(gutter, ViolaSpace.s8, gutter, ViolaSpace.s24),
      children: [
        if (_summary != null) ...[
          ViolaPanel(
            title: 'KPRA Breakdown — Cash vs Credit Card (CC) vs SadaPay',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: ViolaSpace.s12,
                  runSpacing: ViolaSpace.s8,
                  children: [
                    _summaryChip(
                      'Cash Invoices',
                      '${toInt(cashMode['invoice_count'])} bills',
                      formatPkr(cashMode['total_amount_paisa']),
                      'Tax ${formatPkr(cashMode['tax_amount_paisa'])}',
                      ViolaColors.success,
                    ),
                    _summaryChip(
                      'CC / Digital Invoices',
                      '${toInt(cardMode['invoice_count'])} bills',
                      formatPkr(cardMode['total_amount_paisa']),
                      'Tax ${formatPkr(cardMode['tax_amount_paisa'])}',
                      ViolaColors.primary,
                    ),
                    for (final ch in channels)
                      _summaryChip(
                        (ch['label'] ?? prettyCode(ch['channel'])).toString(),
                        '${toInt(ch['invoice_count'])} inv',
                        formatPkr(ch['total_amount_paisa']),
                        'Tax ${formatPkr(ch['tax_amount_paisa'])}',
                        ch['channel'] == 'sadapay'
                            ? const Color(0xFF00897B)
                            : ch['channel'] == 'card'
                                ? ViolaColors.primary
                                : ViolaColors.ink,
                      ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: ViolaSpace.s12),
        ],
        Align(alignment: Alignment.centerLeft, child: selector),
        const SizedBox(height: ViolaSpace.s12),
        chips,
        if (simulatedCount > 0) ...[
          const SizedBox(height: ViolaSpace.s8),
          Text(
            'Records marked Simulated were made in test mode and were not sent to the real KPRA system.',
            style: ViolaType.caption12,
          ),
        ],
        const SizedBox(height: ViolaSpace.s12),
        if (all.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: ViolaSpace.s24),
            child: EmptyStatePanel(
              icon: _view == 'invoices' ? Icons.qr_code_2_outlined : Icons.assignment_return_outlined,
              title: _view == 'invoices' ? 'No KPRA invoices yet' : 'No credit notes yet',
              message: _view == 'invoices'
                  ? 'Each completed sale creates an invoice and is sent to KPRA automatically.'
                  : 'A refund creates a credit note that is sent to KPRA automatically.',
            ),
          )
        else if (rows.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: ViolaSpace.s24),
            child: EmptyStatePanel(
              icon: Icons.check_circle_outline,
              title: _filter == 'failed' || _filter == 'attention' ? 'Nothing needs attention' : 'No records with this status',
              message: _filter == 'failed' || _filter == 'attention'
                  ? 'Every invoice has been accepted by KPRA.'
                  : 'Choose another status to see more.',
              actionLabel: 'Show all',
              onAction: () => setState(() => _filter = 'all'),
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
                  ViolaTableHeader(
                    children: [
                      Expanded(flex: 3, child: Text(_view == 'invoices' ? 'Invoice' : 'Credit note', style: ViolaType.caption12Semi)),
                      const Expanded(flex: 2, child: Text('Amount', textAlign: TextAlign.right, style: ViolaType.caption12Semi)),
                      const Expanded(flex: 2, child: Padding(padding: EdgeInsets.only(left: ViolaSpace.s16), child: Text('Status', style: ViolaType.caption12Semi))),
                      const Expanded(flex: 4, child: Text('Details', style: ViolaType.caption12Semi)),
                      const SizedBox(width: 136),
                    ],
                  ),
                for (var i = 0; i < rows.length; i++)
                  _view == 'invoices'
                      ? _invoiceRow(rows[i], phone, last: i == rows.length - 1)
                      : _creditRow(rows[i], phone, last: i == rows.length - 1),
              ],
            ),
          ),
      ],
    );
  }

  Widget _summaryChip(String label, String count, String total, String tax, Color accent) {
    return Container(
      constraints: const BoxConstraints(minWidth: 165),
      padding: const EdgeInsets.symmetric(horizontal: ViolaSpace.s12, vertical: ViolaSpace.s8),
      decoration: BoxDecoration(
        color: ViolaColors.surfaceSubtle,
        borderRadius: BorderRadius.circular(ViolaRadius.md),
        border: Border.all(color: ViolaColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(label, style: ViolaType.caption12Semi.copyWith(color: accent)),
          const SizedBox(height: 2),
          Text(total, style: ViolaType.amount14()),
          Text('$count · $tax', style: ViolaType.caption12.copyWith(color: ViolaColors.muted)),
        ],
      ),
    );
  }

  Widget _statusCell(Map<String, dynamic> r, {bool simulated = false}) {
    final st = _statusOf(r);
    final channel = (r['payment_channel'] ?? '').toString();
    return Wrap(
      spacing: ViolaSpace.s8,
      runSpacing: ViolaSpace.s4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        _pill(_statusLabel(st), st),
        if (channel.isNotEmpty)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            decoration: BoxDecoration(
              color: ViolaColors.primaryTint,
              borderRadius: BorderRadius.circular(6),
            ),
            child: Text(
              prettyCode(channel),
              style: ViolaType.caption12Semi.copyWith(color: ViolaColors.primary),
            ),
          ),
        if (simulated) const Text('Simulated', style: ViolaType.caption12Semi),
      ],
    );
  }

  Widget _pill(String label, String st) {
    final base = StatusPill.fromStatus(st);
    return StatusPill(label: label, fg: base.fg, bg: base.bg, borderColor: base.borderColor);
  }

  String _detailLine(Map<String, dynamic> r) {
    final st = _statusOf(r);
    if (st == 'failed') return 'Reason: ${_reasonOf(r)}';
    if (st == 'pending') {
      final n = toInt(r['attempt_count']);
      final next = formatDateTimePkt(r['next_retry_at']);
      if (n == 0) return 'Waiting to be sent.';
      return 'Tried $n ${n == 1 ? 'time' : 'times'}; next automatic retry ${next.isEmpty ? 'soon' : next}.';
    }
    final tx = r['kpra_transaction_id'] ?? r['kpra_credit_note_id'];
    return tx == null ? 'Accepted by KPRA.' : 'Accepted by KPRA. Reference $tx.';
  }

  Widget _retryButton(String key, bool failed, VoidCallback onTap) {
    final busy = _retrying.contains(key);
    return OutlinedButton.icon(
      onPressed: (busy || _bulkRetrying) ? null : onTap,
      icon: busy
          ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2))
          : const Icon(Icons.refresh_outlined, size: 18),
      label: Text(failed ? 'Retry' : 'Send now'),
    );
  }

  Widget _invoiceRow(Map<String, dynamic> inv, bool phone, {required bool last}) {
    final st = _statusOf(inv);
    final canRetryRow = _canRetry && st != 'submitted';
    final simulated = _isSimulated(inv);
    final border = last ? null : const Border(bottom: BorderSide(color: ViolaColors.border));
    final when = formatDateTimePkt(inv['created_at']);

    final Widget content;
    if (phone) {
      content = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(child: Text(inv['invoice_no'].toString(), style: ViolaType.body14Bold)),
              const SizedBox(width: ViolaSpace.s8),
              Text(formatPkr(inv['total_amount_paisa']), style: ViolaType.amount14()),
            ],
          ),
          const SizedBox(height: ViolaSpace.s4),
          _statusCell(inv, simulated: simulated),
          const SizedBox(height: ViolaSpace.s4),
          Text(_detailLine(inv), style: ViolaType.body14.copyWith(color: ViolaColors.muted)),
          Text(when, style: ViolaType.caption12),
          if (canRetryRow) ...[
            const SizedBox(height: ViolaSpace.s8),
            _retryButton('i${inv['id']}', st == 'failed', () => _retryInvoice(inv)),
          ],
        ],
      );
    } else {
      content = Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            flex: 3,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(inv['invoice_no'].toString(), style: ViolaType.body14Bold),
                Text(when, style: ViolaType.caption12),
              ],
            ),
          ),
          Expanded(
            flex: 2,
            child: Text(formatPkr(inv['total_amount_paisa']), textAlign: TextAlign.right, style: ViolaType.amount14()),
          ),
          Expanded(
            flex: 2,
            child: Padding(
              padding: const EdgeInsets.only(left: ViolaSpace.s16),
              child: _statusCell(inv, simulated: simulated),
            ),
          ),
          Expanded(
            flex: 4,
            child: Text(_detailLine(inv), style: ViolaType.body14.copyWith(color: ViolaColors.muted)),
          ),
          const SizedBox(width: ViolaSpace.s12),
          SizedBox(
            width: 136,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                if (canRetryRow)
                  Flexible(child: _retryButton('i${inv['id']}', st == 'failed', () => _retryInvoice(inv))),
                const SizedBox(width: ViolaSpace.s4),
                const Icon(Icons.chevron_right_outlined, size: 18, color: ViolaColors.muted),
              ],
            ),
          ),
        ],
      );
    }

    return Semantics(
      button: true,
      label: 'Invoice ${inv['invoice_no']}, ${_statusLabel(st)}${simulated ? ', simulated' : ''}. Open details',
      child: InkWell(
        onTap: () => _openInvoice(inv),
        focusColor: ViolaColors.primaryBorder,
        hoverColor: ViolaColors.surfaceSubtle,
        child: Container(
          constraints: const BoxConstraints(minHeight: 56),
          padding: const EdgeInsets.symmetric(horizontal: ViolaSpace.s16, vertical: ViolaSpace.s12),
          decoration: BoxDecoration(border: border),
          child: content,
        ),
      ),
    );
  }

  Widget _creditRow(Map<String, dynamic> cn, bool phone, {required bool last}) {
    final st = _statusOf(cn);
    final canRetryRow = _canRetry && st != 'submitted';
    final inv = _invoices.cast<Map<String, dynamic>?>().firstWhere(
          (i) => i!['invoice_no'] == cn['invoice_no'],
          orElse: () => null,
        );
    final simulated = _isSimulated(inv);
    final border = last ? null : const Border(bottom: BorderSide(color: ViolaColors.border));
    final type = prettyCode(cn['note_type']);
    final reason = (cn['reason'] ?? '').toString();
    final detail = '${_detailLine(cn)}${reason.isEmpty ? '' : ' Refund reason: $reason.'}';

    final Widget content;
    if (phone) {
      content = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(child: Text(cn['credit_note_no'].toString(), style: ViolaType.body14Bold)),
              const SizedBox(width: ViolaSpace.s8),
              Text(formatPkr(cn['total_amount_paisa']), style: ViolaType.amount14()),
            ],
          ),
          Text('$type refund of invoice ${cn['invoice_no']}', style: ViolaType.body14),
          const SizedBox(height: ViolaSpace.s4),
          _statusCell(cn, simulated: simulated),
          const SizedBox(height: ViolaSpace.s4),
          Text(detail, style: ViolaType.body14.copyWith(color: ViolaColors.muted)),
          Text(formatDateTimePkt(cn['created_at']), style: ViolaType.caption12),
          if (canRetryRow) ...[
            const SizedBox(height: ViolaSpace.s8),
            _retryButton('c${cn['id']}', st == 'failed', () => _retryCreditNote(cn)),
          ],
        ],
      );
    } else {
      content = Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            flex: 3,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(cn['credit_note_no'].toString(), style: ViolaType.body14Bold),
                Text('$type refund of ${cn['invoice_no']}', style: ViolaType.caption12),
              ],
            ),
          ),
          Expanded(flex: 2, child: Text(formatPkr(cn['total_amount_paisa']), textAlign: TextAlign.right, style: ViolaType.amount14())),
          Expanded(
            flex: 2,
            child: Padding(padding: const EdgeInsets.only(left: ViolaSpace.s16), child: _statusCell(cn, simulated: simulated)),
          ),
          Expanded(flex: 4, child: Text(detail, style: ViolaType.body14.copyWith(color: ViolaColors.muted))),
          const SizedBox(width: ViolaSpace.s12),
          SizedBox(
            width: 136,
            child: canRetryRow
                ? Align(alignment: Alignment.topRight, child: _retryButton('c${cn['id']}', st == 'failed', () => _retryCreditNote(cn)))
                : null,
          ),
        ],
      );
    }
    return Container(
      constraints: const BoxConstraints(minHeight: 56),
      padding: const EdgeInsets.symmetric(horizontal: ViolaSpace.s16, vertical: ViolaSpace.s12),
      decoration: BoxDecoration(border: border),
      child: content,
    );
  }
}

// -------------------------------------------------------------------- invoice detail

class _InvoiceDetail extends StatefulWidget {
  final ViolaAppState state;
  final Map<String, dynamic> invoice;
  final bool canRetry;
  final VoidCallback onChanged;

  const _InvoiceDetail({required this.state, required this.invoice, required this.canRetry, required this.onChanged});

  @override
  State<_InvoiceDetail> createState() => _InvoiceDetailState();
}

class _InvoiceDetailState extends State<_InvoiceDetail> {
  late Map<String, dynamic> _inv;
  bool _retrying = false;
  String? _message;
  bool _messageIsError = false;

  @override
  void initState() {
    super.initState();
    _inv = widget.invoice;
  }

  Future<void> _retry() async {
    setState(() {
      _retrying = true;
      _message = null;
    });
    try {
      final res = await widget.state.api.post('/api/kpra/invoices/${_inv['id']}/retry');
      final updated = (res['invoice'] as Map?)?.cast<String, dynamic>();
      if (!mounted) return;
      setState(() {
        if (updated != null) _inv = {..._inv, ...updated};
        _retrying = false;
        if (_statusOf(_inv) == 'submitted') {
          _message = 'Submitted. KPRA accepted this invoice.';
          _messageIsError = false;
        } else {
          _message = 'Still not accepted. ${_reasonOf(_inv)}';
          _messageIsError = true;
        }
      });
      widget.onChanged();
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _retrying = false;
        _message = 'Retry failed. ${friendlyError(e)}';
        _messageIsError = true;
      });
    }
  }

  String _paymentMode(dynamic v) {
    final s = (v ?? '').toString().toLowerCase().trim();
    if (s == '2' || s == 'card') return 'Card';
    if (s == '1' || s == 'cash') return 'Cash';
    return prettyCode(s);
  }

  Widget _field(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: ViolaSpace.s4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(flex: 2, child: Text(label, style: ViolaType.body14.copyWith(color: ViolaColors.muted))),
          const SizedBox(width: ViolaSpace.s12),
          Expanded(flex: 3, child: Text(value, textAlign: TextAlign.right, style: ViolaType.body14Semi)),
        ],
      ),
    );
  }

  Widget _amountField(String label, dynamic paisa) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: ViolaSpace.s4),
      child: Row(
        children: [
          Expanded(child: Text(label, style: ViolaType.body14.copyWith(color: ViolaColors.muted))),
          Text(formatPkr(paisa), style: ViolaType.amount14(bold: false)),
        ],
      ),
    );
  }

  List<(String, String)> _log() {
    final inv = _inv;
    final out = <(String, String)>[];
    final created = formatDateTimePkt(inv['created_at']);
    if (created.isNotEmpty) out.add((created, 'Invoice created from the sale.'));
    final attempts = toInt(inv['attempt_count']);
    final last = formatDateTimePkt(inv['last_attempt_at']);
    if (attempts > 0 && last.isNotEmpty) {
      final route = _routeLabels[inv['route_mode']] ?? prettyCode(inv['route_mode']);
      out.add((last, 'Attempt $attempts via $route. ${_reasonOf(inv)}'));
    }
    final submitted = formatDateTimePkt(inv['submitted_at']);
    if (submitted.isNotEmpty) out.add((submitted, 'Accepted by KPRA.'));
    if (_statusOf(inv) != 'submitted') {
      final next = formatDateTimePkt(inv['next_retry_at']);
      if (next.isNotEmpty) out.add((next, 'Next automatic retry.'));
    }
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final inv = _inv;
    final st = _statusOf(inv);
    final simulated = _isSimulated(inv);
    final url = (inv['qr_verification_url'] ?? '').toString();
    final log = _log();
    final response = inv['response_json'];
    final pretty = response == null ? null : const JsonEncoder.withIndent('  ').convert(response);
    final base = StatusPill.fromStatus(st);

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(ViolaSpace.s24, ViolaSpace.s16, ViolaSpace.s8, ViolaSpace.s8),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Invoice ${inv['invoice_no']}', style: ViolaType.title20),
                    const SizedBox(height: ViolaSpace.s8),
                    Wrap(
                      spacing: ViolaSpace.s8,
                      runSpacing: ViolaSpace.s4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        StatusPill(label: _statusLabel(st), fg: base.fg, bg: base.bg, borderColor: base.borderColor),
                        if (simulated) const Text('Simulated', style: ViolaType.caption12Semi),
                      ],
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: 'Close',
                icon: const Icon(Icons.close_outlined),
                onPressed: () => Navigator.pop(context),
              ),
            ],
          ),
        ),
        const Divider(),
        Flexible(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(ViolaSpace.s24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (simulated) ...[
                  Container(
                    padding: const EdgeInsets.all(ViolaSpace.s12),
                    decoration: BoxDecoration(
                      color: ViolaColors.surfaceSubtle,
                      borderRadius: BorderRadius.circular(ViolaRadius.md),
                      border: Border.all(color: ViolaColors.border),
                    ),
                    child: const Text(
                      'Simulated record. This invoice was sent to the test simulator, not to the real KPRA system.',
                      style: ViolaType.body14,
                    ),
                  ),
                  const SizedBox(height: ViolaSpace.s16),
                ],
                if (st == 'failed') ...[
                  Container(
                    padding: const EdgeInsets.all(ViolaSpace.s12),
                    decoration: BoxDecoration(
                      color: ViolaColors.dangerBg,
                      borderRadius: BorderRadius.circular(ViolaRadius.md),
                      border: Border.all(color: ViolaColors.dangerBorder),
                    ),
                    child: Text('Failed. ${_reasonOf(inv)}', style: ViolaType.body14Semi.copyWith(color: ViolaColors.danger)),
                  ),
                  const SizedBox(height: ViolaSpace.s16),
                ],
                const Text('Invoice', style: ViolaType.body16Bold),
                const SizedBox(height: ViolaSpace.s8),
                _amountField('Amount before tax', inv['amount_paisa']),
                _amountField('Tax (${_trimRate(inv['tax_rate'])}%)', inv['tax_amount_paisa']),
                _amountField('Total', inv['total_amount_paisa']),
                const SizedBox(height: ViolaSpace.s8),
                _field('Sale time', formatDateTimePkt(inv['created_at'])),
                _field('Payment', _paymentMode(inv['payment_mode'])),
                _field('POS ID', inv['pos_id'].toString()),
                _field('KPRA reference', (inv['kpra_transaction_id'] ?? 'Not issued yet').toString()),
                _field('Sent via', _routeLabels[inv['route_mode']] ?? prettyCode(inv['route_mode'])),
                const SizedBox(height: ViolaSpace.s16),
                const Text('Verification QR', style: ViolaType.body16Bold),
                const SizedBox(height: ViolaSpace.s8),
                if (url.isEmpty)
                  Text('No verification link was created for this invoice.', style: ViolaType.body14.copyWith(color: ViolaColors.muted))
                else if (isPhoneWidth(context))
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Container(
                        padding: const EdgeInsets.all(ViolaSpace.s8),
                        color: Colors.white,
                        child: QrImageView(data: url, size: 144, padding: EdgeInsets.zero),
                      ),
                      const SizedBox(height: ViolaSpace.s12),
                      SelectableText(url, style: ViolaType.caption12, textAlign: TextAlign.center),
                      const SizedBox(height: ViolaSpace.s8),
                      OutlinedButton.icon(
                        onPressed: () async {
                          await Clipboard.setData(ClipboardData(text: url));
                          if (context.mounted) showToast(context, 'Link copied.');
                        },
                        icon: const Icon(Icons.copy_outlined, size: 18),
                        label: const Text('Copy link'),
                      ),
                    ],
                  )
                else
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        padding: const EdgeInsets.all(ViolaSpace.s8),
                        color: Colors.white,
                        child: QrImageView(data: url, size: 144, padding: EdgeInsets.zero),
                      ),
                      const SizedBox(width: ViolaSpace.s16),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            SelectableText(url, style: ViolaType.caption12),
                            const SizedBox(height: ViolaSpace.s8),
                            OutlinedButton.icon(
                              onPressed: () async {
                                await Clipboard.setData(ClipboardData(text: url));
                                if (context.mounted) showToast(context, 'Link copied.');
                              },
                              icon: const Icon(Icons.copy_outlined, size: 18),
                              label: const Text('Copy link'),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                const SizedBox(height: ViolaSpace.s16),
                const Text('Submission log', style: ViolaType.body16Bold),
                const SizedBox(height: ViolaSpace.s8),
                for (final (time, text) in log)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: ViolaSpace.s4),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SizedBox(width: 120, child: Text(time, style: ViolaType.caption12)),
                        const SizedBox(width: ViolaSpace.s12),
                        Expanded(child: Text(text, style: ViolaType.body14)),
                      ],
                    ),
                  ),
                if (pretty != null)
                  Theme(
                    data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
                    child: ExpansionTile(
                      tilePadding: EdgeInsets.zero,
                      title: const Text('Technical response from KPRA', style: ViolaType.body14Semi),
                      children: [
                        Container(
                          padding: const EdgeInsets.all(ViolaSpace.s12),
                          color: ViolaColors.surfaceSubtle,
                          child: SelectableText(pretty, style: ViolaType.caption12.copyWith(color: ViolaColors.ink)),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
        const Divider(),
        Padding(
          padding: const EdgeInsets.all(ViolaSpace.s16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_message != null)
                Padding(
                  padding: const EdgeInsets.only(bottom: ViolaSpace.s8),
                  child: Text(
                    _message!,
                    style: ViolaType.body14Semi.copyWith(color: _messageIsError ? ViolaColors.danger : ViolaColors.success),
                  ),
                ),
              Wrap(
                alignment: WrapAlignment.end,
                spacing: ViolaSpace.s8,
                runSpacing: ViolaSpace.s8,
                children: [
                  OutlinedButton(onPressed: () => Navigator.pop(context), child: const Text('Close')),
                  if (widget.canRetry && st != 'submitted')
                    ElevatedButton.icon(
                      onPressed: _retrying ? null : _retry,
                      icon: _retrying
                          ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                          : const Icon(Icons.refresh_outlined, size: 18),
                      label: const Text('Retry submission'),
                    ),
                ],
              ),
            ],
          ),
        ),
      ],
    );
  }

  String _trimRate(dynamic v) {
    final d = toDouble(v);
    return d == d.roundToDouble() ? d.round().toString() : d.toString();
  }
}
