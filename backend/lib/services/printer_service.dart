import 'dart:convert';
import 'dart:io';
import 'package:viola_shared/viola_shared.dart';
import '../db/database.dart';

/// Handles 58 mm (32 cols) and 80 mm (48 cols) thermal receipt & kitchen ticket
/// formatting, ESC/POS network TCP delivery, printer test jobs, and safe retries
/// without creating a duplicate sale.
class PrinterService {
  final Database db;

  /// Optional test hook: printer IDs in this set simulate a paper-out / offline error
  /// so staff and automated checks can verify retry-without-duplicate-sale behavior.
  final Set<int> simulatedOfflinePrinterIds = {};

  PrinterService(this.db);

  String formatCustomerReceipt({
    required Map<String, dynamic> business,
    required Map<String, dynamic> branch,
    required Map<String, dynamic> order,
    required List<Map<String, dynamic>> items,
    required List<Map<String, dynamic>> payments,
    Map<String, dynamic>? kpraInvoice,
    int paperWidthMm = 80,
    bool isReprint = false,
  }) {
    final cols = paperWidthMm <= 58 ? 32 : 48;
    final sep = '-' * cols;
    final dsep = '=' * cols;
    final b = StringBuffer();

    String center(String s) {
      if (s.length >= cols) return s.substring(0, cols);
      final pad = (cols - s.length) ~/ 2;
      return '${' ' * pad}$s';
    }

    String lr(String left, String right) {
      final space = cols - left.length - right.length;
      if (space >= 1) return '$left${' ' * space}$right';
      if (right.length >= cols - 1) return '$left\n$right';
      // Wrap cleanly onto two lines for high-value bills (e.g. >= 100,000 PKR on 58mm paper)
      final rightPad = (cols - right.length).clamp(0, cols);
      return '$left\n${' ' * rightPad}$right';
    }

    b.writeln(dsep);
    b.writeln(center((business['name'] as String? ?? 'VIOLA CAFE').toUpperCase()));
    if ((branch['name'] as String? ?? '').isNotEmpty) {
      b.writeln(center(branch['name'] as String));
    }
    if ((branch['address'] as String? ?? '').isNotEmpty) {
      b.writeln(center(branch['address'] as String));
    }
    if ((branch['phone'] as String? ?? '').isNotEmpty) {
      b.writeln(center('Tel: ${branch['phone']}'));
    }
    final ntn = (branch['kpra_ntn'] as String? ?? '').isNotEmpty
        ? branch['kpra_ntn'] as String
        : (business['ntn'] as String? ?? '');
    if (ntn.isNotEmpty) {
      b.writeln(center('NTN: $ntn'));
    }
    if (isReprint) {
      b.writeln(center('*** DUPLICATE / REPRINT ***'));
    }
    b.writeln(dsep);

    b.writeln(lr('Invoice:', (order['invoice_number'] ?? order['order_number']).toString()));
    b.writeln(lr('Order #:', order['order_number'].toString()));
    b.writeln(lr('Type:', '${order['order_type']} (${order['order_source']})'));
    if (order['table_number'] != null) {
      b.writeln(lr('Table / Guests:', '${order['table_number']} (${asInt(order['guest_count'], 1)} pax)'));
    } else if (asInt(order['guest_count'], 1) > 1) {
      b.writeln(lr('Guests:', '${asInt(order['guest_count'], 1)} pax'));
    }
    final serverNo = (order['server_no'] as String? ?? '').trim();
    final waiterName = (order['waiter_name'] as String? ?? '').trim();
    if (serverNo.isNotEmpty || waiterName.isNotEmpty) {
      b.writeln(lr('Server:', serverNo.isNotEmpty ? serverNo : waiterName));
    }
    final completedAt = order['completed_at'] ?? order['created_at'];
    final dt = DateTime.tryParse(completedAt.toString()) ?? DateTime.now();
    b.writeln(lr('Date:', PktTime.formatReceipt(dt)));
    final punchComment = (order['punch_comment'] as String? ?? '').trim();
    if (punchComment.isNotEmpty) {
      b.writeln('Comment: $punchComment');
    }
    b.writeln(sep);

    for (final it in items) {
      if ((it['item_status'] as String? ?? 'active') != 'active') continue;
      final qty = asInt(it['quantity']);
      final name = it['variant_name'] != null && (it['variant_name'] as String).isNotEmpty
          ? '${it['item_name']} (${it['variant_name']})'
          : it['item_name'].toString();
      final totalStr = Money(asInt(it['line_total_paisa'])).format(showSymbol: false);
      b.writeln(lr('${qty}x $name', totalStr));
      final notes = (it['notes'] as String? ?? '').trim();
      if (notes.isNotEmpty) {
        b.writeln('   Note: $notes');
      }
    }
    b.writeln(sep);

    b.writeln(lr('Subtotal:', Money(asInt(order['subtotal_paisa'])).format()));
    final discount = asInt(order['discount_paisa']);
    if (discount > 0) {
      b.writeln(lr('Discount:', '-${Money(discount).format()}'));
    }
    b.writeln(lr(
      'Tax (${asDouble(order['tax_rate']).toStringAsFixed(0)}%):',
      Money(asInt(order['tax_paisa'])).format(),
    ));
    b.writeln(dsep);
    b.writeln(lr('TOTAL:', Money(asInt(order['total_paisa'])).format()));
    b.writeln(dsep);

    for (final p in payments) {
      final method = PaymentMethod.fromCode((p['payment_method'] as String?) ?? 'cash').label;
      b.writeln(lr(
        'Paid ($method):',
        Money(asInt(p['amount_paisa'])).format(),
      ));
    }
    final change = asInt(order['change_paisa']);
    if (change > 0) {
      b.writeln(lr('Change:', Money(change).format()));
    }

    if (kpraInvoice != null) {
      b.writeln(sep);
      b.writeln(center('KPRA RIMS VERIFICATION'));
      b.writeln(lr('POS ID:', kpraInvoice['pos_id'].toString()));
      b.writeln(lr('KPRA Inv:', kpraInvoice['invoice_no'].toString()));
      if (kpraInvoice['kpra_transaction_id'] != null) {
        b.writeln(lr('KPRA TxID:', kpraInvoice['kpra_transaction_id'].toString()));
      }
      b.writeln(lr('Status:', kpraInvoice['status'].toString().toUpperCase()));
      b.writeln('QR: ${kpraInvoice['qr_verification_url']}');
    }

    b.writeln(sep);
    b.writeln(center(business['receipt_footer'] as String? ?? 'Thank you for visiting Viola Cafe!'));
    b.writeln(dsep);
    return b.toString();
  }

  String formatKitchenTicket({
    required Map<String, dynamic> order,
    required List<Map<String, dynamic>> stationItems,
    required String station,
    String kotNumber = '',
    int paperWidthMm = 80,
  }) {
    final cols = paperWidthMm <= 58 ? 32 : 48;
    final sep = '=' * cols;
    final b = StringBuffer();
    b.writeln(sep);
    b.writeln('KOT ${kotNumber.isNotEmpty ? kotNumber : ''} — ${station.toUpperCase()}');
    b.writeln('Order: ${order['order_number']} | ${order['order_type']}');
    if (order['table_number'] != null) {
      b.writeln('TABLE: ${order['table_number']} | GUESTS: ${asInt(order['guest_count'], 1)}');
    } else {
      b.writeln('GUESTS: ${asInt(order['guest_count'], 1)}');
    }
    final serverNo = (order['server_no'] as String? ?? '').trim();
    if (serverNo.isNotEmpty) {
      b.writeln('SERVER: $serverNo');
    }
    b.writeln('Time: ${PktTime.formatReceipt(DateTime.now())}');
    final punchComment = (order['punch_comment'] as String? ?? '').trim();
    if (punchComment.isNotEmpty) {
      b.writeln('ORDER COMMENT: $punchComment');
    }
    b.writeln(sep);
    for (final it in stationItems) {
      b.writeln('[${it['quantity']}x] ${it['item_name']} ${it['variant_name'] ?? ''}');
      if ((it['notes'] as String? ?? '').isNotEmpty) {
        b.writeln('   >> NOTE: ${it['notes']}');
      }
    }
    b.writeln(sep);
    return b.toString();
  }

  /// Creates and dispatches a print job. If the printer fails, the job is saved as `failed`
  /// so the cashier can click "Retry Print" without creating a second sale.
  Future<Map<String, dynamic>> dispatchPrintJob({
    required int branchId,
    int? printerId,
    int? orderId,
    required String jobType,
    required String payloadText,
    int? paperWidthMm,
  }) async {
    Map<String, dynamic>? printer;
    if (printerId != null) {
      printer = await db.queryOne('SELECT * FROM printers WHERE id = @id', params: {'id': printerId});
    } else {
      final role = jobType == 'kitchen_ticket' ? 'kitchen' : 'receipt';
      printer = await db.queryOne(
        'SELECT * FROM printers WHERE branch_id = @bid AND role = @role AND is_active = TRUE ORDER BY is_default DESC, id ASC LIMIT 1',
        params: {'bid': branchId, 'role': role},
      );
    }

    final width = paperWidthMm ?? asInt(printer?['paper_width_mm'], 80);
    final job = await db.queryOne(
      '''
      INSERT INTO print_jobs (branch_id, printer_id, order_id, job_type, paper_width_mm, payload_text, status)
      VALUES (@bid, @pid, @oid, @jtype, @w, @txt, 'queued')
      RETURNING *
      ''',
      params: {
        'bid': branchId,
        'pid': printer == null ? null : asInt(printer['id']),
        'oid': orderId,
        'jtype': jobType,
        'w': width,
        'txt': payloadText,
      },
    );

    return _executeJob(asInt(job!['id']), printer);
  }

  Future<Map<String, dynamic>> retryPrintJob(int jobId) async {
    final job = await db.queryOne('SELECT * FROM print_jobs WHERE id = @id', params: {'id': jobId});
    if (job == null) throw StateError('Print job $jobId not found');
    Map<String, dynamic>? printer;
    if (job['printer_id'] != null) {
      printer = await db.queryOne('SELECT * FROM printers WHERE id = @id',
          params: {'id': asInt(job['printer_id'])});
    }
    return _executeJob(jobId, printer);
  }

  Future<Map<String, dynamic>> _executeJob(int jobId, Map<String, dynamic>? printer) async {
    final job = await db.queryOne('SELECT * FROM print_jobs WHERE id = @id', params: {'id': jobId});
    final payload = job!['payload_text'] as String;
    final attempts = asInt(job['attempt_count']) + 1;

    try {
      if (printer != null && simulatedOfflinePrinterIds.contains(asInt(printer['id']))) {
        throw const SocketException('Printer offline / paper cover open (simulated)');
      }

      if (printer != null && printer['connection_type'] == 'network') {
        final host = printer['host'] as String;
        final port = asInt(printer['port'], 9100);
        final socket = await Socket.connect(host, port, timeout: const Duration(seconds: 3));
        // ESC/POS init + text + feed + partial cut
        socket.add([0x1B, 0x40]);
        socket.add(utf8.encode('$payload\n\n\n'));
        socket.add([0x1D, 0x56, 0x42, 0x00]);
        await socket.flush();
        await socket.close();
      }
      // For 'simulated' or 'windows_spooler' (delivered via Windows client), mark printed
      final updated = await db.queryOne(
        '''
        UPDATE print_jobs
        SET status = 'printed', error_message = '', attempt_count = @att, printed_at = NOW()
        WHERE id = @id RETURNING *
        ''',
        params: {'id': jobId, 'att': attempts},
      );
      return _withDelivery(updated!, printer);
    } catch (e) {
      final updated = await db.queryOne(
        '''
        UPDATE print_jobs
        SET status = 'failed', error_message = @err, attempt_count = @att
        WHERE id = @id RETURNING *
        ''',
        params: {'id': jobId, 'err': 'Printer error: $e', 'att': attempts},
      );
      return _withDelivery(updated!, printer);
    }
  }

  /// A job is "simulated" when no real device took it: no printer is configured or
  /// the printer is the built-in test adapter. Network printers get the bytes over
  /// raw TCP (port 9100) and Windows spooler jobs are handed to the Windows app;
  /// neither can confirm paper actually came out, so `confirmed` stays false.
  Map<String, dynamic> _withDelivery(Map<String, dynamic> job, Map<String, dynamic>? printer) {
    final type = printer?['connection_type'] as String?;
    final simulated = printer == null || type == null || type == 'simulated';
    return {
      ...job,
      'simulated': simulated,
      'delivery': simulated ? 'simulated' : (type == 'network' ? 'sent_to_network_printer' : 'handed_to_windows_spooler'),
      'confirmed': false,
    };
  }

  Future<Map<String, dynamic>> testPrinter(int printerId) async {
    final printer = await db.queryOne('SELECT * FROM printers WHERE id = @id', params: {'id': printerId});
    if (printer == null) throw StateError('Printer $printerId not found');
    final width = asInt(printer['paper_width_mm'], 80);
    final cols = width <= 58 ? 32 : 48;
    final testText = [
      '=' * cols,
      'VIOLA CAFE PRINTER SELF-TEST (${width}mm)',
      'Printer: ${printer['name']}',
      'Role: ${printer['role']} | Station: ${printer['station']}',
      'Time: ${PktTime.formatReceipt(DateTime.now())}',
      'KPRA QR Check: https://kpra.gov.pk/api/?pos_id=K123456&invoice_no=TEST-1',
      '=' * cols,
    ].join('\n');

    final job = await dispatchPrintJob(
      branchId: asInt(printer['branch_id']),
      printerId: printerId,
      jobType: 'test_print',
      payloadText: testText,
      paperWidthMm: width,
    );

    await db.execute(
      'UPDATE printers SET last_test_status = @st, last_test_at = NOW() WHERE id = @id',
      params: {'st': job['status'], 'id': printerId},
    );
    return job;
  }
}
