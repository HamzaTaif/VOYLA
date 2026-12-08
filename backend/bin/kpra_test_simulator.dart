import 'dart:convert';
import 'dart:io';
import 'package:shelf/shelf.dart';
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:shelf_router/shelf_router.dart';

/// Spec-compliant KPRA RIMS + Credit Note Test Simulator implementing
/// https://posregistration.kpra.gov.pk/docs
///
/// Endpoints:
/// - POST /api/rims-integration  (simulates Live KPRA API)
/// - POST /api/invoice           (simulates KPRA RIMS Windows utility on localhost:3000)
/// - POST /api/kpra-credit-note  (simulates KPRA Credit Note API)
class KpraTestSimulator {
  HttpServer? _server;
  int _nextTxId = 8843500;
  int _nextCnId = 1001;
  bool forceServerError = false;

  /// Key: "$posId::$invoiceNo" -> transaction record
  final Map<String, Map<String, dynamic>> invoices = {};

  /// Key: "$posId::$creditNoteNo" -> credit note record
  final Map<String, Map<String, dynamic>> creditNotes = {};

  static const validTestNtn = 'K123456';
  static const validTestPosId = 'K123456';
  static const validTestKey = 'KPRA@123a';

  int get port => _server?.port ?? 0;
  String get baseUrl => 'http://127.0.0.1:$port';

  Future<void> start({int port = 8099}) async {
    final router = Router();

    Future<Response> handleInvoice(Request req) async {
      if (forceServerError) {
        return _json(500, {'status': 500, 'message': 'Server error. Please try again later.'});
      }
      final body = jsonDecode(await req.readAsString()) as Map<String, dynamic>;
      // Validate exact official fields (NOT sales_tax or date!)
      for (final f in ['ntn', 'pos_id', 'key', 'invoice_no', 'amount', 'tax_rate', 'tax_amount', 'total_amount', 'date_time']) {
        if (!body.containsKey(f) || body[f] == null || body[f].toString().trim().isEmpty) {
          return _json(400, {'status': 400, 'message': 'Missing required field: $f'});
        }
      }
      if (body['ntn'] != validTestNtn || body['pos_id'] != validTestPosId || body['key'] != validTestKey) {
        return _json(401, {'status': 401, 'message': 'Unauthorized: invalid NTN, POS ID, or key'});
      }
      final invNo = body['invoice_no'].toString();
      if (invNo.length > 50) {
        return _json(400, {'status': 400, 'message': 'invoice_no exceeds 50 characters'});
      }
      final dtRegex = RegExp(r'^\d{4}-\d{2}-\d{2} \d{2}:\d{2}:\d{2}$');
      if (!dtRegex.hasMatch(body['date_time'].toString())) {
        return _json(400, {'status': 400, 'message': 'date_time must match YYYY-MM-DD HH:MM:SS'});
      }
      final amount = (body['amount'] as num).toDouble();
      final total = (body['total_amount'] as num).toDouble();
      final rate = (body['tax_rate'] as num).toDouble();
      if (amount <= 0 || total <= 0 || rate < 0 || rate > 100) {
        return _json(400, {'status': 400, 'message': 'Invalid amount, total_amount, or tax_rate'});
      }

      final key = '${body['pos_id']}::$invNo';
      if (invoices.containsKey(key)) {
        return _json(201, {
          'status': 201,
          'message': 'Invoice already recorded (idempotent).',
          'data': invoices[key],
        });
      }

      final txId = _nextTxId++;
      final record = {
        'transaction_id': txId,
        'invoice_no': invNo,
        'pos_id': body['pos_id'],
        'date_time': body['date_time'],
        'amount': amount,
        'tax_amount': body['tax_amount'],
        'total_amount': total,
        'payment_mode': body['payment_mode'] ?? 1,
      };
      invoices[key] = record;
      return _json(201, {
        'status': 201,
        'message': 'Invoice created successfully.',
        'data': {
          'transaction_id': txId,
          'invoice_no': invNo,
          'pos_id': body['pos_id'],
          'date_time': body['date_time'],
        },
      });
    }

    router.post('/api/rims-integration', handleInvoice);
    router.post('/api/invoice', handleInvoice);

    router.post('/api/kpra-credit-note', (Request req) async {
      if (forceServerError) {
        return _json(500, {'status': 500, 'message': 'Server error'});
      }
      final body = jsonDecode(await req.readAsString()) as Map<String, dynamic>;
      if (body.containsKey('transaction_id')) {
        return _json(400, {'status': 400, 'message': 'Do not send transaction_id to Credit Note API'});
      }
      for (final f in ['ntn', 'pos_id', 'key', 'invoice_no', 'credit_note_no', 'amount', 'tax_rate', 'tax_amount', 'total_amount']) {
        if (!body.containsKey(f) || body[f] == null) {
          return _json(400, {'status': 400, 'message': 'Missing required field: $f'});
        }
      }
      if (body['ntn'] != validTestNtn || body['pos_id'] != validTestPosId || body['key'] != validTestKey) {
        return _json(401, {'status': 401, 'message': 'Invalid credentials'});
      }
      final invKey = '${body['pos_id']}::${body['invoice_no']}';
      final orig = invoices[invKey];
      if (orig == null) {
        return _json(404, {'status': 404, 'message': 'Original invoice was not found for this branch'});
      }

      final cnKey = '${body['pos_id']}::${body['credit_note_no']}';
      if (creditNotes.containsKey(cnKey)) {
        return _json(200, {
          'status': 200,
          'message': 'Credit note already recorded',
          'data': creditNotes[cnKey],
        });
      }

      final cnId = _nextCnId++;
      final cnRecord = {
        'credit_note_id': cnId,
        'transaction_id': orig['transaction_id'],
        'invoice_no': body['invoice_no'],
        'credit_note_no': body['credit_note_no'],
        'note_type': body['note_type'] ?? 'full',
        'amount': body['amount'],
        'tax_rate': body['tax_rate'],
        'tax_amount': body['tax_amount'],
        'total_amount': body['total_amount'],
        'note_date': body['note_date'] ?? '',
      };
      creditNotes[cnKey] = cnRecord;
      return _json(201, {
        'status': 201,
        'message': 'Credit note recorded',
        'data': cnRecord,
      });
    });

    router.get('/status', (Request req) => _json(200, {
          'invoices_count': invoices.length,
          'credit_notes_count': creditNotes.length,
        }));

    _server = await shelf_io.serve(router.call, InternetAddress.loopbackIPv4, port);
  }

  Future<void> stop() async {
    await _server?.close(force: true);
    _server = null;
  }

  static Response _json(int code, Map<String, dynamic> map) => Response(
        code,
        body: jsonEncode(map),
        headers: {'content-type': 'application/json'},
      );
}

Future<void> main(List<String> args) async {
  final port = args.isNotEmpty ? int.parse(args.first) : 8099;
  final sim = KpraTestSimulator();
  await sim.start(port: port);
  stdout.writeln('KPRA RIMS Test Simulator running on ${sim.baseUrl}');
}
