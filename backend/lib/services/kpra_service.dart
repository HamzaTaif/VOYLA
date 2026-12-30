import 'dart:async';
import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:postgres/postgres.dart';
import 'package:viola_shared/viola_shared.dart';
import '../config/app_config.dart';
import '../db/database.dart';

/// Official KPRA RIMS Integration Service implementing https://posregistration.kpra.gov.pk/docs
///
/// Supports:
/// - Single configured route per branch (`windows_utility` OR `direct_api` OR `simulator`)
/// - Exact JSON schema (`ntn`, `pos_id`, `key`, `invoice_no`, `amount`, `tax_rate`, `tax_amount`, `total_amount`, `date_time`, `payment_mode`)
/// - Credit Note API (`https://kpra.gov.pk/api/kpra-credit-note`) with `full` / `partial` support
/// - Official Verification QR URL (`https://kpra.gov.pk/api/?pos_id=<POS_ID>&invoice_no=<INVOICE_NO>`)
/// - Durable retry queue + duplicate invoice prevention
class KpraService {
  final Database db;
  final AppConfig config;
  final http.Client httpClient;
  Timer? _retryTimer;

  KpraService(this.db, this.config, {http.Client? httpClient})
      : httpClient = httpClient ?? http.Client();

  void startRetryWorker({Duration interval = const Duration(seconds: 15)}) {
    _retryTimer?.cancel();
    _retryTimer = Timer.periodic(interval, (_) async {
      try {
        await processPendingRetries();
      } catch (_) {}
    });
  }

  void stopRetryWorker() {
    _retryTimer?.cancel();
    _retryTimer = null;
  }

  String _resolveInvoiceEndpoint(Map<String, dynamic> branch) {
    final mode = (branch['kpra_route_mode'] as String?) ?? config.kpraRouteMode;
    switch (mode) {
      case 'windows_utility':
        final url = (branch['kpra_utility_url'] as String?) ?? '';
        return url.isNotEmpty ? url : config.kpraUtilityUrl;
      case 'direct_api':
        final url = (branch['kpra_direct_url'] as String?) ?? '';
        return url.isNotEmpty ? url : config.kpraDirectUrl;
      case 'simulator':
      default:
        return '${config.kpraSimulatorUrl}/api/rims-integration';
    }
  }

  String _resolveCreditNoteEndpoint(Map<String, dynamic> branch) {
    final mode = (branch['kpra_route_mode'] as String?) ?? config.kpraRouteMode;
    if (mode == 'simulator') {
      return '${config.kpraSimulatorUrl}/api/kpra-credit-note';
    }
    final url = (branch['kpra_credit_note_url'] as String?) ?? '';
    return url.isNotEmpty ? url : config.kpraCreditNoteUrl;
  }

  /// Creates the durable KPRA invoice record inside the sale transaction so even if
  /// the server crashes or the network is down, the invoice is never lost and never duplicated.
  Future<Map<String, dynamic>> queueInvoiceForOrder({
    required int branchId,
    required int orderId,
    required String invoiceNo,
    required int taxExclusiveAmountPaisa,
    required double taxRate,
    required int taxAmountPaisa,
    required int totalAmountPaisa,
    required int paymentMode,
    String paymentChannel = 'cash',
    List<Map<String, dynamic>> paymentBreakdown = const [],
    required DateTime invoiceTimeUtc,
    Session? session,
  }) async {
    // Prevent duplicate queuing for the same order
    final existing = await db.queryOne(
      'SELECT * FROM kpra_invoices WHERE order_id = @oid',
      params: {'oid': orderId},
      session: session,
    );
    if (existing != null) return existing;

    final branch = await db.queryOne(
      'SELECT * FROM branches WHERE id = @id',
      params: {'id': branchId},
      session: session,
    );
    if (branch == null) throw StateError('Branch $branchId not found');

    final posId = ((branch['kpra_pos_id'] as String?) ?? '').isNotEmpty
        ? branch['kpra_pos_id'] as String
        : 'K123456';
    final ntn = ((branch['kpra_ntn'] as String?) ?? '').isNotEmpty
        ? branch['kpra_ntn'] as String
        : 'K123456';
    final routeMode = (branch['kpra_route_mode'] as String?) ?? config.kpraRouteMode;
    final endpoint = _resolveInvoiceEndpoint(branch);
    final dateTimePkt = PktTime.formatKpraDateTime(invoiceTimeUtc);
    final qrUrl = buildKpraVerificationQrUrl(posId: posId, invoiceNo: invoiceNo);

    final row = await db.queryOne(
      '''
      INSERT INTO kpra_invoices (
        branch_id, order_id, invoice_no, pos_id, ntn, route_mode, endpoint_url,
        amount_paisa, tax_rate, tax_amount_paisa, total_amount_paisa,
        payment_mode, payment_channel, payment_breakdown_json, date_time_pkt, qr_verification_url, status
      ) VALUES (
        @bid, @oid, @inv, @pos_id, @ntn, @mode, @endpoint,
        @amt, @rate, @tax, @total,
        @pmode, @pchan, CAST(@pjson AS JSONB), @dt, @qr, 'pending'
      ) RETURNING *
      ''',
      params: {
        'bid': branchId,
        'oid': orderId,
        'inv': invoiceNo.length > 50 ? invoiceNo.substring(0, 50) : invoiceNo,
        'pos_id': posId,
        'ntn': ntn,
        'mode': routeMode,
        'endpoint': endpoint,
        'amt': taxExclusiveAmountPaisa,
        'rate': taxRate,
        'tax': taxAmountPaisa,
        'total': totalAmountPaisa,
        'pmode': paymentMode == 2 ? 2 : 1,
        'pchan': paymentChannel,
        'pjson': jsonEncode(paymentBreakdown),
        'dt': dateTimePkt,
        'qr': qrUrl,
      },
      session: session,
    );

    return row!;
  }

  /// Submits a single queued KPRA invoice using credentials loaded strictly server-side.
  /// Never re-submits an already `submitted` invoice (duplicate protection).
  Future<Map<String, dynamic>> submitInvoice(int kpraInvoiceId) async {
    final row = await db.queryOne('SELECT * FROM kpra_invoices WHERE id = @id',
        params: {'id': kpraInvoiceId});
    if (row == null) throw StateError('KPRA invoice $kpraInvoiceId not found');
    if (row['status'] == 'submitted') {
      return row; // Already submitted — DO NOT duplicate!
    }

    final branch = await db.queryOne('SELECT * FROM branches WHERE id = @id',
        params: {'id': asInt(row['branch_id'])});
    final apiKey = ((branch?['kpra_api_key'] as String?) ?? '').isNotEmpty
        ? branch!['kpra_api_key'] as String
        : 'KPRA@123a';

    final routeMode = (branch?['kpra_route_mode'] as String?) ?? config.kpraRouteMode;
    final endpoint = _resolveInvoiceEndpoint(branch!);
    final amountPkr = Money(asInt(row['amount_paisa'])).pkr;
    final taxPkr = Money(asInt(row['tax_amount_paisa'])).pkr;
    final totalPkr = Money(asInt(row['total_amount_paisa'])).pkr;

    // Exact official KPRA RIMS payload (same keys for live API and Windows utility)
    final payload = {
      'ntn': row['ntn'],
      'pos_id': row['pos_id'],
      'key': apiKey,
      'invoice_no': row['invoice_no'],
      'amount': amountPkr,
      'tax_rate': asDouble(row['tax_rate']),
      'tax_amount': taxPkr,
      'total_amount': totalPkr,
      'date_time': row['date_time_pkt'],
      'payment_mode': asInt(row['payment_mode'], 1),
    };

    final attempts = asInt(row['attempt_count']) + 1;
    if (routeMode == 'simulator' && config.kpraBuiltinSimulator) {
      final simBody = {
        'status': 201,
        'message': 'Invoice recorded in built-in KPRA simulator',
        'data': {'transaction_id': 'SIM-${row['invoice_no']}'},
      };
      final updated = await db.queryOne(
        '''
        UPDATE kpra_invoices
        SET status = 'submitted',
            kpra_transaction_id = @txid,
            http_status = 201,
            response_message = @msg,
            response_json = CAST(@rjson AS JSONB),
            attempt_count = @att,
            last_attempt_at = NOW(),
            submitted_at = NOW(),
            endpoint_url = @ep
        WHERE id = @id
        RETURNING *
        ''',
        params: {
          'id': kpraInvoiceId,
          'txid': 'SIM-${row['invoice_no']}',
          'msg': simBody['message'],
          'rjson': jsonEncode(simBody),
          'att': attempts,
          'ep': 'builtin://kpra-simulator',
        },
      );
      return updated!;
    }
    try {
      final resp = await httpClient
          .post(
            Uri.parse(endpoint),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode(payload),
          )
          .timeout(const Duration(seconds: 10));

      Map<String, dynamic>? body;
      try {
        body = jsonDecode(resp.body) as Map<String, dynamic>;
      } catch (_) {
        body = {'raw': resp.body};
      }

      final logicalStatus = asInt(body['status'], resp.statusCode);
      final message = (body['message'] as String?) ?? 'HTTP ${resp.statusCode}';

      if (resp.statusCode == 201 || logicalStatus == 201) {
        final data = body['data'] as Map<String, dynamic>?;
        final txId = data?['transaction_id']?.toString();
        final updated = await db.queryOne(
          '''
          UPDATE kpra_invoices
          SET status = 'submitted',
              kpra_transaction_id = @txid,
              http_status = @http,
              response_message = @msg,
              response_json = CAST(@rjson AS JSONB),
              attempt_count = @att,
              last_attempt_at = NOW(),
              submitted_at = NOW(),
              endpoint_url = @ep
          WHERE id = @id
          RETURNING *
          ''',
          params: {
            'id': kpraInvoiceId,
            'txid': txId,
            'http': resp.statusCode,
            'msg': message,
            'rjson': jsonEncode(body),
            'att': attempts,
            'ep': endpoint,
          },
        );
        return updated!;
      }

      // 500 = retryable; 400/401/403/405 = actionable staff/config error
      final retryable = resp.statusCode >= 500 || resp.statusCode == 429;
      final nextRetrySeconds = retryable ? (10 * attempts).clamp(10, 300) : 3600;
      final actionableError = _actionableMessage(resp.statusCode, message);

      final updated = await db.queryOne(
        '''
        UPDATE kpra_invoices
        SET status = @status,
            http_status = @http,
            response_message = @msg,
            response_json = CAST(@rjson AS JSONB),
            attempt_count = @att,
            last_attempt_at = NOW(),
            next_retry_at = NOW() + (@secs || ' seconds')::INTERVAL,
            endpoint_url = @ep
        WHERE id = @id
        RETURNING *
        ''',
        params: {
          'id': kpraInvoiceId,
          'status': retryable ? 'pending' : 'failed',
          'http': resp.statusCode,
          'msg': actionableError,
          'rjson': jsonEncode(body),
          'att': attempts,
          'secs': nextRetrySeconds.toString(),
          'ep': endpoint,
        },
      );
      return updated!;
    } catch (e) {
      final backoffSecs = (10 * attempts).clamp(10, 300);
      final updated = await db.queryOne(
        '''
        UPDATE kpra_invoices
        SET status = 'pending',
            http_status = 0,
            response_message = @msg,
            attempt_count = @att,
            last_attempt_at = NOW(),
            next_retry_at = NOW() + (@secs || ' seconds')::INTERVAL
        WHERE id = @id
        RETURNING *
        ''',
        params: {
          'id': kpraInvoiceId,
          'msg': 'Network/utility unreachable ($endpoint): $e. Queued for automatic retry.',
          'att': attempts,
          'secs': backoffSecs.toString(),
        },
      );
      return updated!;
    }
  }

  /// Queues a KPRA Credit Note when an order is voided or refunded (full or partial).
  Future<Map<String, dynamic>> queueCreditNoteForRefund({
    required int branchId,
    required int orderId,
    required int orderRefundId,
    required String invoiceNo,
    required String creditNoteNo,
    required String noteType, // full | partial
    required String reason,
    required int amountPaisa,
    required double taxRate,
    required int taxAmountPaisa,
    required int totalAmountPaisa,
    required DateTime noteTimeUtc,
    Session? session,
  }) async {
    final existing = await db.queryOne(
      'SELECT * FROM kpra_credit_notes WHERE order_refund_id = @rid',
      params: {'rid': orderRefundId},
      session: session,
    );
    if (existing != null) return existing;

    final branch = await db.queryOne('SELECT * FROM branches WHERE id = @id',
        params: {'id': branchId}, session: session);
    final posId = ((branch?['kpra_pos_id'] as String?) ?? '').isNotEmpty
        ? branch!['kpra_pos_id'] as String
        : 'K123456';
    final ntn = ((branch?['kpra_ntn'] as String?) ?? '').isNotEmpty
        ? branch!['kpra_ntn'] as String
        : 'K123456';
    final endpoint = _resolveCreditNoteEndpoint(branch!);

    final row = await db.queryOne(
      '''
      INSERT INTO kpra_credit_notes (
        branch_id, order_id, order_refund_id, invoice_no, credit_note_no,
        pos_id, ntn, note_type, reason, amount_paisa, tax_rate, tax_amount_paisa,
        total_amount_paisa, note_date_pkt, endpoint_url, status
      ) VALUES (
        @bid, @oid, @rid, @inv, @cn,
        @pos_id, @ntn, @ntype, @reason, @amt, @rate, @tax,
        @total, @dt, @ep, 'pending'
      ) RETURNING *
      ''',
      params: {
        'bid': branchId,
        'oid': orderId,
        'rid': orderRefundId,
        'inv': invoiceNo,
        'cn': creditNoteNo.length > 100 ? creditNoteNo.substring(0, 100) : creditNoteNo,
        'pos_id': posId,
        'ntn': ntn,
        'ntype': noteType == 'partial' ? 'partial' : 'full',
        'reason': reason.length > 255 ? reason.substring(0, 255) : reason,
        'amt': amountPaisa,
        'rate': taxRate,
        'tax': taxAmountPaisa,
        'total': totalAmountPaisa,
        'dt': PktTime.formatKpraDateTime(noteTimeUtc),
        'ep': endpoint,
      },
      session: session,
    );
    return row!;
  }

  /// Submits a queued KPRA Credit Note per official Credit Note API spec.
  /// Handles 201 (created), 200 (already recorded - idempotent), 409 (concurrent duplicate - idempotent).
  Future<Map<String, dynamic>> submitCreditNote(int creditNoteId) async {
    final row = await db.queryOne('SELECT * FROM kpra_credit_notes WHERE id = @id',
        params: {'id': creditNoteId});
    if (row == null) throw StateError('KPRA credit note $creditNoteId not found');
    if (row['status'] == 'submitted') return row;

    final branch = await db.queryOne('SELECT * FROM branches WHERE id = @id',
        params: {'id': asInt(row['branch_id'])});
    final apiKey = ((branch?['kpra_api_key'] as String?) ?? '').isNotEmpty
        ? branch!['kpra_api_key'] as String
        : 'KPRA@123a';
    final routeMode = (branch?['kpra_route_mode'] as String?) ?? config.kpraRouteMode;
    final endpoint = _resolveCreditNoteEndpoint(branch!);

    // Official Credit Note JSON (explicitly omits transaction_id per KPRA docs!)
    final payload = {
      'ntn': row['ntn'],
      'pos_id': row['pos_id'],
      'key': apiKey,
      'invoice_no': row['invoice_no'],
      'credit_note_no': row['credit_note_no'],
      'note_type': row['note_type'],
      'reason': row['reason'],
      'amount': Money(asInt(row['amount_paisa'])).pkr,
      'tax_rate': asDouble(row['tax_rate']),
      'tax_amount': Money(asInt(row['tax_amount_paisa'])).pkr,
      'total_amount': Money(asInt(row['total_amount_paisa'])).pkr,
      'note_date': row['note_date_pkt'],
    };

    final attempts = asInt(row['attempt_count']) + 1;
    if (routeMode == 'simulator' && config.kpraBuiltinSimulator) {
      final simBody = {
        'status': 201,
        'message': 'Credit note recorded in built-in KPRA simulator',
        'data': {'credit_note_id': 'SIM-CN-${row['credit_note_no']}'},
      };
      final updated = await db.queryOne(
        '''
        UPDATE kpra_credit_notes
        SET status = 'submitted',
            kpra_credit_note_id = @cnid,
            http_status = 201,
            response_message = @msg,
            response_json = CAST(@rjson AS JSONB),
            attempt_count = @att,
            last_attempt_at = NOW(),
            submitted_at = NOW()
        WHERE id = @id
        RETURNING *
        ''',
        params: {
          'id': creditNoteId,
          'cnid': 'SIM-CN-${row['credit_note_no']}',
          'msg': simBody['message'],
          'rjson': jsonEncode(simBody),
          'att': attempts,
        },
      );
      return updated!;
    }
    try {
      final resp = await httpClient
          .post(
            Uri.parse(endpoint),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode(payload),
          )
          .timeout(const Duration(seconds: 10));

      Map<String, dynamic>? body;
      try {
        body = jsonDecode(resp.body) as Map<String, dynamic>;
      } catch (_) {
        body = {'raw': resp.body};
      }
      final message = (body['message'] as String?) ?? 'HTTP ${resp.statusCode}';

      if (resp.statusCode == 201 || resp.statusCode == 200 || resp.statusCode == 409) {
        final data = body['data'] as Map<String, dynamic>?;
        final updated = await db.queryOne(
          '''
          UPDATE kpra_credit_notes
          SET status = 'submitted',
              kpra_credit_note_id = @cnid,
              kpra_transaction_id = @txid,
              http_status = @http,
              response_message = @msg,
              response_json = CAST(@rjson AS JSONB),
              attempt_count = @att,
              last_attempt_at = NOW(),
              submitted_at = NOW()
          WHERE id = @id
          RETURNING *
          ''',
          params: {
            'id': creditNoteId,
            'cnid': data?['credit_note_id']?.toString(),
            'txid': data?['transaction_id']?.toString(),
            'http': resp.statusCode,
            'msg': message,
            'rjson': jsonEncode(body),
            'att': attempts,
          },
        );
        return updated!;
      }

      final retryable = resp.statusCode >= 500 || resp.statusCode == 404;
      final updated = await db.queryOne(
        '''
        UPDATE kpra_credit_notes
        SET status = @status,
            http_status = @http,
            response_message = @msg,
            response_json = CAST(@rjson AS JSONB),
            attempt_count = @att,
            last_attempt_at = NOW(),
            next_retry_at = NOW() + INTERVAL '15 seconds'
        WHERE id = @id
        RETURNING *
        ''',
        params: {
          'id': creditNoteId,
          'status': retryable ? 'pending' : 'failed',
          'http': resp.statusCode,
          'msg': _actionableMessage(resp.statusCode, message),
          'rjson': jsonEncode(body),
          'att': attempts,
        },
      );
      return updated!;
    } catch (e) {
      final updated = await db.queryOne(
        '''
        UPDATE kpra_credit_notes
        SET status = 'pending',
            http_status = 0,
            response_message = @msg,
            attempt_count = @att,
            last_attempt_at = NOW(),
            next_retry_at = NOW() + INTERVAL '15 seconds'
        WHERE id = @id
        RETURNING *
        ''',
        params: {
          'id': creditNoteId,
          'msg': 'Network error submitting credit note: $e',
          'att': attempts,
        },
      );
      return updated!;
    }
  }

  Future<Map<String, int>> processPendingRetries({
    bool includeFailed = false,
    bool ignoreBackoff = false,
  }) async {
    var invoicesProcessed = 0;
    var creditNotesProcessed = 0;

    final statusClause = includeFailed ? "status IN ('pending', 'failed')" : "status = 'pending'";
    final dueClause = ignoreBackoff ? '' : ' AND next_retry_at <= NOW()';

    final dueInvoices = await db.queryMaps(
      'SELECT id FROM kpra_invoices WHERE $statusClause$dueClause ORDER BY id ASC LIMIT 50',
    );
    for (final inv in dueInvoices) {
      await submitInvoice(asInt(inv['id']));
      invoicesProcessed++;
    }

    final dueNotes = await db.queryMaps(
      'SELECT id FROM kpra_credit_notes WHERE $statusClause$dueClause ORDER BY id ASC LIMIT 50',
    );
    for (final cn in dueNotes) {
      await submitCreditNote(asInt(cn['id']));
      creditNotesProcessed++;
    }

    return {
      'invoices_processed': invoicesProcessed,
      'credit_notes_processed': creditNotesProcessed,
    };
  }

  /// Returns KPRA invoice totals broken down by payment mode (Cash, CC/Card, SadaPay, JazzCash, EasyPaisa, Split).
  Future<Map<String, dynamic>> getKpraPaymentSummary({
    String? fromDate,
    String? toDate,
    int? branchId,
  }) async {
    final where = <String>['TRUE'];
    final params = <String, dynamic>{};
    if (fromDate != null && fromDate.isNotEmpty) {
      where.add('o.business_date >= CAST(@from AS DATE)');
      params['from'] = fromDate;
    }
    if (toDate != null && toDate.isNotEmpty) {
      where.add('o.business_date <= CAST(@to AS DATE)');
      params['to'] = toDate;
    }
    if (branchId != null) {
      where.add('ki.branch_id = @bid');
      params['bid'] = branchId;
    }

    final byChannel = await db.queryMaps(
      '''
      SELECT op.payment_method AS channel,
             COUNT(DISTINCT ki.id)::INTEGER AS invoice_count,
             COALESCE(SUM(op.amount_paisa), 0)::BIGINT AS total_amount_paisa,
             COALESCE(SUM(ROUND(op.amount_paisa * ki.tax_amount_paisa / NULLIF(ki.total_amount_paisa, 0))), 0)::BIGINT AS tax_amount_paisa
      FROM kpra_invoices ki
      JOIN orders o ON o.id = ki.order_id
      JOIN order_payments op ON op.order_id = ki.order_id
      WHERE ${where.join(' AND ')}
      GROUP BY op.payment_method
      ORDER BY total_amount_paisa DESC
      ''',
      params: params,
    );

    final byKpraMode = await db.queryMaps(
      '''
      SELECT ki.payment_mode,
             COUNT(*)::INTEGER AS invoice_count,
             COALESCE(SUM(ki.amount_paisa), 0)::BIGINT AS amount_paisa,
             COALESCE(SUM(ki.tax_amount_paisa), 0)::BIGINT AS tax_amount_paisa,
             COALESCE(SUM(ki.total_amount_paisa), 0)::BIGINT AS total_amount_paisa
      FROM kpra_invoices ki
      JOIN orders o ON o.id = ki.order_id
      WHERE ${where.join(' AND ')}
      GROUP BY ki.payment_mode
      ORDER BY ki.payment_mode ASC
      ''',
      params: params,
    );

    final enrichedChannels = byChannel
        .map((r) => {
              ...r,
              'label': PaymentMethod.fromCode(r['channel'] as String).label,
            })
        .toList();

    final cashRow = byKpraMode.where((r) => asInt(r['payment_mode']) == 1).firstOrNull;
    final cardRow = byKpraMode.where((r) => asInt(r['payment_mode']) == 2).firstOrNull;

    return {
      'from_date': fromDate,
      'to_date': toDate,
      'cash_mode': {
        'invoice_count': asInt(cashRow?['invoice_count']),
        'amount_paisa': asInt(cashRow?['amount_paisa']),
        'tax_amount_paisa': asInt(cashRow?['tax_amount_paisa']),
        'total_amount_paisa': asInt(cashRow?['total_amount_paisa']),
      },
      'card_digital_mode': {
        'invoice_count': asInt(cardRow?['invoice_count']),
        'amount_paisa': asInt(cardRow?['amount_paisa']),
        'tax_amount_paisa': asInt(cardRow?['tax_amount_paisa']),
        'total_amount_paisa': asInt(cardRow?['total_amount_paisa']),
      },
      'by_payment_channel': enrichedChannels,
    };
  }

  String _actionableMessage(int statusCode, String rawMessage) {
    switch (statusCode) {
      case 400:
        return 'KPRA 400 Bad Request: $rawMessage. Check invoice amounts, tax rate, and PKT timestamp.';
      case 401:
        return 'KPRA 401 Unauthorized: Invalid NTN, POS ID, or API key, or branch inactive. Check branch KPRA settings.';
      case 403:
        return 'KPRA 403 HTTPS Required: Live KPRA endpoint must use HTTPS.';
      case 404:
        return 'KPRA 404 Original invoice not yet found at KPRA. Ensure original invoice is submitted first, then retry.';
      case 500:
        return 'KPRA 500 Server Error: Temporary KPRA outage. Automatic retry scheduled.';
      default:
        return 'KPRA HTTP $statusCode: $rawMessage';
    }
  }
}
