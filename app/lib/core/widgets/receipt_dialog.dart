import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:viola_shared/viola_shared.dart';
import '../format/labels.dart';
import '../state/app_state.dart';
import '../theme/viola_theme.dart';
import 'common_widgets.dart';

enum _Tone { good, warn, bad, neutral }

/// Shows what happened after a sale (or a test print), as three separate,
/// text-labelled rows: Sale, Printer and KPRA. The receipt text goes below.
///
/// * With [orderId] (or [order]) the Sale and KPRA rows are shown, and
///   "Retry print" reprints the SAME sale through the reprint endpoint.
/// * Without an order (printer test) only the Printer row and receipt text show.
/// * [order], [printJob] and [kpraInvoice] are optional: whatever is missing is
///   loaded from the server.
class ReceiptStatusDialog extends StatefulWidget {
  final ViolaAppState state;
  final String? title;
  final String receiptText;
  final Map<String, dynamic>? printJob;
  final Map<String, dynamic>? order;
  final Map<String, dynamic>? kpraInvoice;
  final int? orderId;

  /// True right after checkout: the Sale row reads "Saved" with the bill number.
  final bool justSaved;

  const ReceiptStatusDialog({
    super.key,
    required this.state,
    this.title,
    this.receiptText = '',
    this.printJob,
    this.order,
    this.kpraInvoice,
    this.orderId,
    this.justSaved = false,
  });

  /// Opens the dialog for an existing sale, loading everything from the server.
  static Future<void> showForOrder(BuildContext context, ViolaAppState state, int orderId) {
    return showDialog<void>(
      context: context,
      builder: (_) => ReceiptStatusDialog(state: state, orderId: orderId),
    );
  }

  @override
  State<ReceiptStatusDialog> createState() => _ReceiptStatusDialogState();
}

class _ReceiptStatusDialogState extends State<ReceiptStatusDialog> {
  Map<String, dynamic>? _order;
  Map<String, dynamic>? _printJob;
  Map<String, dynamic>? _kpra;
  String _receiptText = '';

  bool _loading = false;
  String? _loadError;
  bool _retryingPrint = false;
  bool _retryingKpra = false;
  String? _printError;
  String? _kpraError;

  int? get _orderId {
    if (widget.orderId != null) return widget.orderId;
    final o = _order;
    return o == null ? null : toInt(o['id']);
  }

  bool get _hasSale => widget.orderId != null || widget.order != null;

  @override
  void initState() {
    super.initState();
    _order = widget.order;
    _printJob = widget.printJob;
    _kpra = widget.kpraInvoice ?? (widget.order?['kpra_invoice'] as Map<String, dynamic>?);
    _receiptText = widget.receiptText.isNotEmpty
        ? widget.receiptText
        : (widget.printJob?['payload_text']?.toString() ?? '');
    if (_hasSale && (_order == null || _order!['items'] == null || _printJob == null || _receiptText.isEmpty)) {
      _load();
    }
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _loadError = null;
    });
    try {
      final id = _orderId!;
      if (_order == null || _order!['items'] == null) {
        final res = await widget.state.api.get('/api/orders/$id');
        _order = res['order'] as Map<String, dynamic>?;
        _kpra = (_order?['kpra_invoice'] as Map<String, dynamic>?) ?? _kpra;
      }
      if (_printJob == null) {
        try {
          final res = await widget.state.api.get('/api/print-jobs');
          final jobs = (res['print_jobs'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();
          _printJob = jobs.where((j) => toInt(j['order_id']) == id && j['job_type'] == 'customer_receipt').firstOrNull;
        } catch (_) {
          // The print history is a nice-to-have; the sale itself loaded fine.
        }
      }
      if (_receiptText.isEmpty) {
        _receiptText = _printJob?['payload_text']?.toString() ?? _fallbackReceipt();
      }
    } catch (e) {
      _loadError = e.toString();
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  /// Plain receipt built from the saved sale, used when no print job text exists.
  String _fallbackReceipt() {
    final o = _order;
    if (o == null) return '';
    final b = StringBuffer();
    b.writeln('Bill: ${o['invoice_number'] ?? o['order_number']}');
    b.writeln('Order: ${o['order_number']}');
    if (o['completed_at'] != null) b.writeln('Date: ${formatDateTimePkt(o['completed_at'])}');
    b.writeln('------------------------------');
    for (final it in (o['items'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>()) {
      final variant = (it['variant_name'] ?? '').toString();
      b.writeln('${it['quantity']}x ${it['item_name']}${variant.isEmpty ? '' : ' ($variant)'}   ${formatPkr(it['line_total_paisa'])}');
    }
    b.writeln('------------------------------');
    b.writeln('Subtotal: ${formatPkr(o['subtotal_paisa'])}');
    if (toInt(o['discount_paisa']) > 0) b.writeln('Discount: -${formatPkr(o['discount_paisa'])}');
    b.writeln('Sales tax: ${formatPkr(o['tax_paisa'])}');
    b.writeln('TOTAL: ${formatPkr(o['total_paisa'])}');
    for (final p in (o['payments'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>()) {
      b.writeln('Paid (${prettyCode(p['payment_method'])}): ${formatPkr(p['amount_paisa'])}');
    }
    return b.toString();
  }

  Future<void> _retryPrint() async {
    setState(() {
      _retryingPrint = true;
      _printError = null;
    });
    try {
      final width = toInt(_printJob?['paper_width_mm'], 80);
      Map<String, dynamic> res;
      final orderId = _orderId;
      if (orderId != null) {
        // Same sale, new print attempt. Never creates a second sale.
        res = await widget.state.api.post('/api/orders/$orderId/reprint', {'paper_width_mm': width});
      } else {
        res = await widget.state.api.post('/api/print-jobs/${_printJob!['id']}/retry');
      }
      final job = res['print_job'] as Map<String, dynamic>?;
      if (!mounted) return;
      setState(() {
        _printJob = job ?? _printJob;
        final txt = job?['payload_text']?.toString() ?? '';
        if (txt.isNotEmpty) _receiptText = txt;
        if (job?['status'] == 'failed') {
          _printError = (job?['error_message'] ?? 'The printer did not accept the job.').toString();
        }
      });
    } catch (e) {
      if (mounted) setState(() => _printError = e.toString());
    } finally {
      if (mounted) setState(() => _retryingPrint = false);
    }
  }

  Future<void> _reprint(int width) async {
    final orderId = _orderId;
    if (orderId == null) return;
    setState(() {
      _retryingPrint = true;
      _printError = null;
    });
    try {
      final res = await widget.state.api.post('/api/orders/$orderId/reprint', {'paper_width_mm': width});
      final job = res['print_job'] as Map<String, dynamic>?;
      if (!mounted) return;
      setState(() {
        _printJob = job ?? _printJob;
        final txt = job?['payload_text']?.toString() ?? '';
        if (txt.isNotEmpty) _receiptText = txt;
        if (job?['status'] == 'failed') {
          _printError = (job?['error_message'] ?? 'The printer did not accept the job.').toString();
        }
      });
    } catch (e) {
      if (mounted) setState(() => _printError = e.toString());
    } finally {
      if (mounted) setState(() => _retryingPrint = false);
    }
  }

  Future<void> _retryKpra() async {
    final id = _kpra?['id'];
    if (id == null) return;
    setState(() {
      _retryingKpra = true;
      _kpraError = null;
    });
    try {
      final res = await widget.state.api.post('/api/kpra/invoices/$id/retry');
      final inv = res['invoice'] as Map<String, dynamic>?;
      if (!mounted) return;
      setState(() {
        _kpra = inv ?? _kpra;
        final status = (_kpra?['status'] ?? '').toString();
        final reason = (_kpra?['response_message'] ?? '').toString();
        if (status == 'failed') {
          _kpraError = reason.isEmpty ? 'KPRA did not accept the invoice.' : reason;
        } else if (status != 'submitted') {
          _kpraError = 'Tried just now and could not reach KPRA'
              '${reason.isEmpty ? '' : ': $reason'}. The invoice stays queued and retries automatically.';
        }
      });
    } catch (e) {
      if (mounted) setState(() => _kpraError = e.toString());
    } finally {
      if (mounted) setState(() => _retryingKpra = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final phone = isPhoneWidth(context);
    final size = MediaQuery.of(context).size;
    final o = _order;
    final isDemo = o?['is_demo'] == true;
    final title = widget.title ??
        (_hasSale
            ? (!phone && (o?['invoice_number'] ?? o?['order_number']) != null)
                ? 'Receipt ${o?['invoice_number'] ?? o?['order_number']}'
                : 'Receipt'
            : 'Print result');

    return Dialog(
      insetPadding: EdgeInsets.symmetric(
        horizontal: phone ? ViolaSpace.s16 : ViolaSpace.s24,
        vertical: phone ? ViolaSpace.s24 : ViolaSpace.s16,
      ),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: 560, maxHeight: size.height - ViolaSpace.s48),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(ViolaSpace.s24, ViolaSpace.s16, ViolaSpace.s16, ViolaSpace.s12),
              child: Row(
                children: [
                  const Icon(Icons.receipt_long_outlined, color: ViolaColors.primary, size: 24),
                  const SizedBox(width: ViolaSpace.s8),
                  Expanded(child: Text(title, style: ViolaType.title20, maxLines: 2, overflow: TextOverflow.ellipsis)),
                  if (isDemo) ...[
                    const SizedBox(width: ViolaSpace.s8),
                    StatusPill.fromStatus('demo data'),
                  ],
                  const SizedBox(width: ViolaSpace.s4),
                  IconButton(
                    tooltip: 'Close',
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close_outlined),
                  ),
                ],
              ),
            ),
            const Divider(),
            Flexible(
              child: SingleChildScrollView(
                padding: EdgeInsets.all(phone ? ViolaSpace.s16 : ViolaSpace.s24),
                child: _loading && o == null
                    ? const Padding(
                        padding: EdgeInsets.all(ViolaSpace.s24),
                        child: Center(child: CircularProgressIndicator()),
                      )
                    : _loadError != null && o == null
                        ? _loadFailed()
                        : _body(),
              ),
            ),
            const Divider(),
            Padding(
              padding: const EdgeInsets.all(ViolaSpace.s12),
              child: Wrap(
                alignment: WrapAlignment.end,
                spacing: ViolaSpace.s8,
                runSpacing: ViolaSpace.s8,
                children: [
                  if (_orderId != null)
                    PopupMenuButton<int>(
                      tooltip: 'Print another copy',
                      enabled: !_retryingPrint,
                      onSelected: _reprint,
                      itemBuilder: (_) => const [
                        PopupMenuItem(value: 80, child: Text('Reprint on 80 mm paper')),
                        PopupMenuItem(value: 58, child: Text('Reprint on 58 mm paper')),
                      ],
                      child: Semantics(
                       button: true,
                       label: 'Reprint',
                       excludeSemantics: true,
                       child: Container(
                        height: 48,
                        padding: const EdgeInsets.symmetric(horizontal: ViolaSpace.s16),
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(ViolaRadius.md),
                          border: Border.all(color: ViolaColors.borderStrong),
                        ),
                        child: const Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.print_outlined, size: 18),
                            SizedBox(width: ViolaSpace.s8),
                            Text('Reprint', style: ViolaType.body14Semi),
                            Icon(Icons.arrow_drop_down_outlined, size: 20),
                          ],
                        ),
                      ),
                      ),
                    ),
                  ElevatedButton(
                    autofocus: true,
                    onPressed: () => Navigator.pop(context),
                    child: const Text('Done'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _loadFailed() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Could not load this sale.', style: ViolaType.body16Bold.copyWith(color: ViolaColors.danger)),
        const SizedBox(height: ViolaSpace.s4),
        Text(_loadError ?? '', style: ViolaType.body14),
        const SizedBox(height: ViolaSpace.s12),
        ElevatedButton.icon(
          onPressed: _load,
          icon: const Icon(Icons.refresh_outlined, size: 18),
          label: const Text('Retry'),
        ),
      ],
    );
  }

  Widget _body() {
    final o = _order;
    final children = <Widget>[];
    final rows = <Widget>[];

    if (_hasSale && o != null) rows.add(_saleRow(o));
    rows.add(_printerRow());
    if (_hasSale && o != null) rows.add(_kpraRow(o));

    children.add(Container(
      decoration: BoxDecoration(
        color: ViolaColors.surfaceSubtle,
        borderRadius: BorderRadius.circular(ViolaRadius.md),
        border: Border.all(color: ViolaColors.border),
      ),
      child: Column(
        children: [
          for (var i = 0; i < rows.length; i++) ...[
            if (i > 0) const Divider(),
            Padding(padding: const EdgeInsets.all(ViolaSpace.s12), child: rows[i]),
          ],
        ],
      ),
    ));

    if (_receiptText.isNotEmpty) {
      children.add(const SizedBox(height: ViolaSpace.s16));
      children.add(Row(
        children: [
          const Expanded(child: Text('Receipt', style: ViolaType.body14Bold)),
          TextButton.icon(
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: _receiptText));
              if (mounted) showToast(context, 'Receipt text copied.');
            },
            icon: const Icon(Icons.copy_outlined, size: 16),
            label: const Text('Copy text'),
          ),
        ],
      ));
      children.add(const SizedBox(height: ViolaSpace.s4));
      children.add(Container(
        padding: const EdgeInsets.all(ViolaSpace.s12),
        decoration: BoxDecoration(
          color: ViolaColors.surface,
          border: Border.all(color: ViolaColors.border),
          borderRadius: BorderRadius.circular(ViolaRadius.md),
        ),
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: SelectableText(
            _receiptText,
            style: ViolaType.caption12.copyWith(fontFamily: 'monospace', color: ViolaColors.ink),
          ),
        ),
      ));
    }

    final qr = _kpra?['qr_verification_url']?.toString() ?? '';
    if (qr.isNotEmpty) {
      children.add(const SizedBox(height: ViolaSpace.s16));
      children.add(Center(
        child: Column(
          children: [
            Container(
              color: Colors.white,
              padding: const EdgeInsets.all(ViolaSpace.s8),
              child: QrImageView(data: qr, version: QrVersions.auto, size: 144),
            ),
            const SizedBox(height: ViolaSpace.s8),
            const Text('KPRA verification QR', style: ViolaType.body14Semi),
            const SizedBox(height: ViolaSpace.s4),
            SelectableText(qr, style: ViolaType.caption12, textAlign: TextAlign.center),
          ],
        ),
      ));
    }

    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children);
  }

  // ---- Sale row ----
  Widget _saleRow(Map<String, dynamic> o) {
    final status = (o['status'] ?? 'completed').toString();
    final saved = widget.justSaved || status == 'completed';
    final bill = (o['invoice_number'] ?? o['order_number'] ?? '').toString();
    return _StatusRow(
      icon: Icons.check_circle_outline,
      label: 'Sale',
      pillLabel: saved ? 'Saved' : prettyCode(status),
      tone: saved ? _Tone.good : (status == 'voided' || status == 'refunded' ? _Tone.bad : _Tone.warn),
      lines: [
        'Bill $bill - ${formatPkr(o['total_paisa'])}',
        if (status != 'completed' && !widget.justSaved) 'Sale status: ${prettyCode(status)}',
      ],
    );
  }

  // ---- Printer row ----
  Widget _printerRow() {
    final job = _printJob;
    if (job == null) {
      return _StatusRow(
        icon: Icons.print_outlined,
        label: 'Printer',
        pillLabel: 'Not printed',
        tone: _Tone.neutral,
        lines: const ['No receipt print is recorded for this sale.'],
        error: _printError,
        action: _orderId == null ? null : _actionButton('Print receipt', Icons.print_outlined, _retryingPrint ? null : () => _reprint(80), busy: _retryingPrint),
      );
    }
    final status = (job['status'] ?? '').toString();
    final simulated = job['simulated'] == true;
    final delivery = (job['delivery'] ?? '').toString();
    final confirmed = job['confirmed'] == true;
    final width = toInt(job['paper_width_mm'], 80);

    String pill;
    _Tone tone;
    String detail;
    switch (status) {
      case 'failed':
        pill = 'Failed';
        tone = _Tone.bad;
        detail = 'The receipt did not print. The sale is already saved.';
      case 'queued':
        pill = 'Queued';
        tone = _Tone.warn;
        detail = 'Waiting for the printer.';
      default:
        if (simulated) {
          pill = 'Simulated';
          tone = _Tone.neutral;
          detail = 'Simulated - no paper printed ($width mm).';
        } else if (confirmed) {
          pill = 'Confirmed';
          tone = _Tone.good;
          detail = 'The printer confirmed the receipt ($width mm).';
        } else if (delivery == 'sent_to_network_printer') {
          pill = 'Sent';
          tone = _Tone.good;
          detail = 'Sent to the network printer ($width mm).';
        } else if (delivery == 'handed_to_windows_spooler') {
          pill = 'Sent';
          tone = _Tone.good;
          detail = 'Sent to the Windows printer ($width mm).';
        } else {
          pill = 'Sent';
          tone = _Tone.good;
          detail = 'Sent to the printer ($width mm).';
        }
    }
    final failed = status == 'failed';
    final reason = failed ? (job['error_message'] ?? '').toString() : '';
    return _StatusRow(
      icon: Icons.print_outlined,
      label: 'Printer',
      pillLabel: pill,
      tone: tone,
      lines: [detail],
      error: _printError ?? (failed ? (reason.isEmpty ? 'The printer is offline or out of paper.' : reason) : null),
      action: failed || _printError != null
          ? _actionButton('Retry print', Icons.refresh_outlined, _retryingPrint ? null : _retryPrint, busy: _retryingPrint)
          : null,
    );
  }

  // ---- KPRA row ----
  Widget _kpraRow(Map<String, dynamic> o) {
    final inv = _kpra;
    if (inv == null) {
      return const _StatusRow(
        icon: Icons.qr_code_2_outlined,
        label: 'KPRA',
        pillLabel: 'Not required',
        tone: _Tone.neutral,
        lines: ['No KPRA invoice was created for this sale.'],
      );
    }
    final status = (inv['status'] ?? 'pending').toString().toLowerCase();
    final simulatorMode = (inv['route_mode'] ?? '').toString() == 'simulator';
    final invoiceNo = (inv['invoice_no'] ?? '').toString();
    final message = (inv['response_message'] ?? '').toString();
    final canRetry = widget.state.hasPerm(Permissions.kpraRetry);

    String pill;
    _Tone tone;
    final lines = <String>[];
    String? error;
    switch (status) {
      case 'submitted':
        if (simulatorMode) {
          pill = 'Simulated';
          tone = _Tone.neutral;
          lines.add('Accepted by the KPRA simulator. Not sent to KPRA.');
        } else {
          pill = 'Submitted';
          tone = _Tone.good;
          lines.add('Accepted by KPRA.');
        }
      case 'failed':
        pill = 'Failed';
        tone = _Tone.bad;
        lines.add('KPRA did not accept the invoice.');
        error = _kpraError ?? (message.isEmpty ? 'No reason was returned.' : message);
      default:
        pill = 'Pending';
        tone = _Tone.warn;
        lines.add(simulatorMode
            ? 'Waiting to send to the KPRA simulator. It retries automatically.'
            : 'Waiting to send to KPRA. It retries automatically.');
        error = _kpraError;
    }
    if (invoiceNo.isNotEmpty) lines.add('KPRA invoice $invoiceNo');
    if (inv['kpra_transaction_id'] != null && status == 'submitted') {
      lines.add('KPRA reference ${inv['kpra_transaction_id']}');
    }
    final showRetry = canRetry && status != 'submitted';
    return _StatusRow(
      icon: Icons.qr_code_2_outlined,
      label: 'KPRA',
      pillLabel: pill,
      tone: tone,
      lines: lines,
      error: error,
      action: showRetry
          ? _actionButton(status == 'failed' ? 'Retry KPRA' : 'Send to KPRA now', Icons.refresh_outlined,
              _retryingKpra ? null : _retryKpra,
              busy: _retryingKpra)
          : null,
    );
  }

  Widget _actionButton(String label, IconData icon, VoidCallback? onPressed, {bool busy = false}) {
    return OutlinedButton.icon(
      onPressed: onPressed,
      icon: busy
          ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
          : Icon(icon, size: 18),
      label: Text(label),
    );
  }
}

class _StatusRow extends StatelessWidget {
  final IconData icon;
  final String label;
  final String pillLabel;
  final _Tone tone;
  final List<String> lines;
  final String? error;
  final Widget? action;

  const _StatusRow({
    required this.icon,
    required this.label,
    required this.pillLabel,
    required this.tone,
    required this.lines,
    this.error,
    this.action,
  });

  @override
  Widget build(BuildContext context) {
    final (fg, bg, border) = switch (tone) {
      _Tone.good => (ViolaColors.success, ViolaColors.successBg, ViolaColors.successBorder),
      _Tone.warn => (ViolaColors.warning, ViolaColors.warningBg, ViolaColors.warningBorder),
      _Tone.bad => (ViolaColors.danger, ViolaColors.dangerBg, ViolaColors.dangerBorder),
      _Tone.neutral => (ViolaColors.ink, ViolaColors.surface, ViolaColors.border),
    };
    return Semantics(
      container: true,
      label: '$label: $pillLabel',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 20, color: ViolaColors.muted),
              const SizedBox(width: ViolaSpace.s8),
              Expanded(child: Text(label, style: ViolaType.body16Bold)),
              StatusPill(label: pillLabel, fg: fg, bg: bg, borderColor: border),
            ],
          ),
          const SizedBox(height: ViolaSpace.s4),
          Padding(
            padding: const EdgeInsets.only(left: ViolaSpace.s24 + ViolaSpace.s4),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                for (final l in lines) Text(l, style: ViolaType.body14),
                if (error != null && error!.isNotEmpty) ...[
                  const SizedBox(height: ViolaSpace.s4),
                  Text('Reason: $error', style: ViolaType.body14Semi.copyWith(color: ViolaColors.danger)),
                ],
                if (action != null) ...[
                  const SizedBox(height: ViolaSpace.s8),
                  action!,
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }
}
