import 'dart:convert';
import 'dart:io';
import 'package:excel/excel.dart';
import 'package:http/http.dart' as http;
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:test/test.dart';
import 'package:viola_cafe_backend/config/app_config.dart';
import 'package:viola_cafe_backend/db/database.dart';
import 'package:viola_cafe_backend/routes/api_router.dart';
import 'package:viola_cafe_backend/routes/app_context.dart';

import '../bin/kpra_test_simulator.dart';
import '../bin/seed.dart';

void main() {
  late Database db;
  late AppContext ctx;
  late HttpServer server;
  late KpraTestSimulator kpraSim;
  late String baseUrl;

  Future<Map<String, dynamic>> login(String username, String password) async {
    final resp = await http.post(
      Uri.parse('$baseUrl/api/auth/login'),
      headers: {'content-type': 'application/json'},
      body: jsonEncode({'username': username, 'password': password}),
    );
    expect(resp.statusCode, 200, reason: 'Login failed for $username: ${resp.body}');
    return jsonDecode(resp.body) as Map<String, dynamic>;
  }

  Future<http.Response> apiGet(String path, String token) => http.get(
        Uri.parse('$baseUrl$path'),
        headers: {'authorization': 'Bearer $token'},
      );

  Future<http.Response> apiPost(String path, String token, Map<String, dynamic> body) =>
      http.post(
        Uri.parse('$baseUrl$path'),
        headers: {
          'authorization': 'Bearer $token',
          'content-type': 'application/json',
        },
        body: jsonEncode(body),
      );

  Future<http.Response> apiPatch(String path, String token, Map<String, dynamic> body) =>
      http.patch(
        Uri.parse('$baseUrl$path'),
        headers: {
          'authorization': 'Bearer $token',
          'content-type': 'application/json',
        },
        body: jsonEncode(body),
      );

  setUpAll(() async {
    kpraSim = KpraTestSimulator();
    await kpraSim.start(port: 0);

    final config = AppConfig.fromEnv({
      'PG_DATABASE': 'viola_cafe_test',
      'KPRA_ROUTE_MODE': 'simulator',
      'KPRA_SIMULATOR_URL': kpraSim.baseUrl,
    });
    db = await Database.connect(config);

    // Reset clean test schema
    await db.execute('DROP SCHEMA public CASCADE');
    await db.execute('CREATE SCHEMA public');
    await db.runMigrations('migrations');

    ctx = AppContext.create(config, db);
    await seedDatabase(ctx, templatesDir: '../templates');

    final handler = buildApiHandler(ctx);
    server = await shelf_io.serve(handler, InternetAddress.loopbackIPv4, 0);
    baseUrl = 'http://127.0.0.1:${server.port}';
  });

  tearDownAll(() async {
    await server.close(force: true);
    await kpraSim.stop();
    await db.close();
  });

  test('Acceptance Check 1: Waiter table order -> KDS -> Cashier checkout -> KPRA test receipt -> 600 mL milk deduction -> Owner phone dashboard -> Printer retry without duplicate sale', () async {
    final waiterAuth = await login('manager', 'manager123');
    final kitchenAuth = await login('manager', 'manager123');
    final cashierAuth = await login('manager', 'manager123');
    final ownerAuth = await login('owner', 'owner123');

    final waiterTok = waiterAuth['token'] as String;
    final kitchenTok = kitchenAuth['token'] as String;
    final cashierTok = cashierAuth['token'] as String;
    final ownerTok = ownerAuth['token'] as String;

    // 1. Check initial milk balance
    final stockBefore = jsonDecode((await apiGet('/api/inventory/overview', ownerTok)).body) as Map<String, dynamic>;
    final milkBefore = (stockBefore['summary_by_ingredient'] as List)
        .firstWhere((i) => i['sku'] == 'ING-MILK')['total_quantity_base'] as num;

    // 2. Cashier opens shift with PKR 5,000 float
    final shiftResp = await apiPost('/api/shifts/open', cashierTok, {
      'branch_id': 1,
      'register_id': 1,
      'opening_cash_paisa': 500000,
    });
    expect(shiftResp.statusCode, 201);

    // 3. Get Café Latte (Regular) and Table T1
    final menu = jsonDecode((await apiGet('/api/menu', waiterTok)).body) as Map<String, dynamic>;
    final latte = (menu['items'] as List).firstWhere((i) => i['sku'] == 'COF-LATTE');
    final regVariant = (latte['variants'] as List).firstWhere((v) => v['name'] == 'Regular');
    final tables = jsonDecode((await apiGet('/api/tables', waiterTok)).body)['tables'] as List;
    final table1 = tables.firstWhere((t) => t['table_number'] == 'T1');

    // 4. Waiter opens dine-in order for 3 Regular Café Lattes (3 x 200 mL = 600 mL milk!)
    final ordResp = await apiPost('/api/orders', waiterTok, {
      'branch_id': 1,
      'order_type': 'dine_in',
      'order_source': 'waiter_app',
      'table_id': table1['id'],
      'guest_count': 3,
      'items': [
        {
          'menu_item_id': latte['id'],
          'variant_id': regVariant['id'],
          'quantity': 3,
          'notes': 'Extra hot',
          'guest_label': 'Guest 1',
        },
      ],
    });
    expect(ordResp.statusCode, 201, reason: ordResp.body);
    final order = jsonDecode(ordResp.body)['order'] as Map<String, dynamic>;
    final orderId = order['id'] as int;

    // 5. Kitchen receives order in KDS and updates status new -> preparing -> ready -> served
    final kdsResp = await apiGet('/api/kitchen/tickets?station=espresso_bar', kitchenTok);
    expect(kdsResp.statusCode, 200);
    final tickets = jsonDecode(kdsResp.body)['tickets'] as List;
    final ticket = tickets.firstWhere((t) => t['order_id'] == orderId);
    expect(ticket['table_number'], 'T1');
    expect(ticket['kitchen_status'], 'new');

    for (final st in ['preparing', 'ready', 'served']) {
      final upd = await apiPatch('/api/kitchen/items/${ticket['id']}/status', kitchenTok, {'kitchen_status': st});
      expect(upd.statusCode, 200);
    }

    // 6. Simulate printer offline first during checkout, then retry print without duplicating sale!
    ctx.printer.simulatedOfflinePrinterIds.add(1);
    final totalPaisa = order['total_paisa'] as int;
    final checkoutResp = await apiPost('/api/orders/$orderId/checkout', cashierTok, {
      'register_id': 1,
      'payments': [
        {'payment_method': 'cash', 'amount_paisa': totalPaisa, 'tendered_paisa': 200000},
      ],
      'print_receipt': true,
      'receipt_printer_id': 1,
    });
    expect(checkoutResp.statusCode, 200, reason: checkoutResp.body);
    final checkoutData = jsonDecode(checkoutResp.body) as Map<String, dynamic>;

    // KPRA invoice submitted & has valid verification QR URL
    final kpraInv = checkoutData['kpra_invoice'] as Map<String, dynamic>;
    expect(kpraInv['status'], 'submitted');
    expect(kpraInv['kpra_transaction_id'], isNotNull);
    expect(
      kpraInv['qr_verification_url'],
      'https://kpra.gov.pk/api/?pos_id=K123456&invoice_no=${kpraInv['invoice_no']}',
    );

    // Printer failed gracefully without losing the sale, then retry prints cleanly!
    final printJob = checkoutData['print_job'] as Map<String, dynamic>;
    expect(printJob['status'], 'failed');
    expect(printJob['payload_text'].toString(), contains(kpraInv['qr_verification_url']));

    ctx.printer.simulatedOfflinePrinterIds.remove(1);
    final retryPrint = await apiPost('/api/print-jobs/${printJob['id']}/retry', cashierTok, {});
    expect(retryPrint.statusCode, 200);
    expect(jsonDecode(retryPrint.body)['print_job']['status'], 'printed');

    // 7. Verify recipe stock deducted EXACTLY 600 mL of milk!
    final stockAfter = jsonDecode((await apiGet('/api/inventory/overview', ownerTok)).body) as Map<String, dynamic>;
    final milkAfter = (stockAfter['summary_by_ingredient'] as List)
        .firstWhere((i) => i['sku'] == 'ING-MILK')['total_quantity_base'] as num;
    expect((milkBefore - milkAfter).round(), 600, reason: '3 lattes x 200 mL should deduct 600 mL milk');

    // 8. Verify sale appears on Owner's phone dashboard & Trial Balance is balanced
    final dash = jsonDecode((await apiGet('/api/reports/owner-dashboard', ownerTok)).body) as Map<String, dynamic>;
    expect(dash['today_summary']['order_count'], greaterThanOrEqualTo(1));
    expect(dash['today_summary']['gross_sales_paisa'], greaterThanOrEqualTo(totalPaisa));
    expect(dash['kpra_status']['submitted'], greaterThanOrEqualTo(1));
    expect(dash['synced_at'], isNotNull);

    final tb = jsonDecode((await apiGet('/api/accounting/trial-balance', ownerTok)).body) as Map<String, dynamic>;
    expect(tb['is_balanced'], isTrue);
  });

  test('Acceptance Check 2 & 3: Supplier invoice Excel upload (mapped columns) -> preview -> confirm -> receive stock -> partial payment -> open both vouchers from Supplier Ledger + duplicate rejection + bulk recipe Excel import with invalid unit row error', () async {
    final purchTok = (await login('manager', 'manager123'))['token'] as String;
    final accTok = (await login('manager', 'manager123'))['token'] as String;
    final ownerTok = (await login('owner', 'owner123'))['token'] as String;

    // Build custom-header supplier spreadsheet to test column mapping!
    final invExcel = Excel.createExcel();
    final sheet = invExcel[invExcel.getDefaultSheet()!];
    sheet.appendRow([
      TextCellValue('Vendor'),
      TextCellValue('Bill #'),
      TextCellValue('Date'),
      TextCellValue('Item'),
      TextCellValue('Qty'),
      TextCellValue('UOM'),
      TextCellValue('Rate'),
    ]);
    sheet.appendRow([
      TextCellValue('SUP-DAIRY'),
      TextCellValue('KDF-9001'),
      TextCellValue('2026-12-07'),
      TextCellValue('ING-MILK'),
      IntCellValue(10),
      TextCellValue('L'),
      IntCellValue(250),
    ]);
    final invBytes = invExcel.encode()!;
    final invB64 = base64Encode(invBytes);
    final colMap = {
      'supplier_code': 'Vendor',
      'invoice_number': 'Bill #',
      'invoice_date': 'Date',
      'ingredient_sku': 'Item',
      'quantity': 'Qty',
      'unit': 'UOM',
      'unit_price_pkr': 'Rate',
    };

    // Preview supplier invoice Excel
    final prevResp = await apiPost('/api/supplier-invoices/import/preview', purchTok, {
      'file_base64': invB64,
      'column_map': colMap,
    });
    expect(prevResp.statusCode, 200, reason: prevResp.body);
    final prevData = jsonDecode(prevResp.body) as Map<String, dynamic>;
    expect(prevData['error_count'], 0);
    expect(prevData['valid_invoices_count'], 1);

    // Confirm & post supplier invoice (without receiving stock yet)
    final commitResp = await apiPost('/api/supplier-invoices/import/commit', purchTok, {
      'file_base64': invB64,
      'column_map': colMap,
      'branch_id': 1,
      'receive_stock_now': false,
    });
    expect(commitResp.statusCode, 201, reason: commitResp.body);
    final postedVoucher = (jsonDecode(commitResp.body)['vouchers'] as List).first as Map<String, dynamic>;
    final invoiceId = postedVoucher['id'] as int;
    final supplierId = postedVoucher['supplier_id'] as int;
    expect(postedVoucher['total_paisa'], 250000); // 10 L x PKR 250 = PKR 2,500

    // Re-uploading the exact same supplier invoice MUST fail with 409 & NOT create a duplicate!
    final dupResp = await apiPost('/api/supplier-invoices/import/commit', purchTok, {
      'file_base64': invB64,
      'column_map': colMap,
      'branch_id': 1,
    });
    expect(dupResp.statusCode, 409, reason: 'Duplicate supplier invoice must be rejected');

    // Receive stock (10 L = 10,000 mL milk added!)
    final milkBeforeGrn = ((jsonDecode((await apiGet('/api/inventory/overview', purchTok)).body)['summary_by_ingredient']) as List)
        .firstWhere((i) => i['sku'] == 'ING-MILK')['total_quantity_base'] as num;
    final recResp = await apiPost('/api/supplier-invoices/$invoiceId/receive', purchTok, {});
    expect(recResp.statusCode, 200, reason: recResp.body);
    expect(jsonDecode(recResp.body)['voucher']['stock_received'], isTrue);
    final milkAfterGrn = ((jsonDecode((await apiGet('/api/inventory/overview', purchTok)).body)['summary_by_ingredient']) as List)
        .firstWhere((i) => i['sku'] == 'ING-MILK')['total_quantity_base'] as num;
    expect((milkAfterGrn - milkBeforeGrn).round(), 10000);

    // Record partial payment of PKR 1,000 from Meezan Bank account
    final accounts = jsonDecode((await apiGet('/api/accounting/accounts', accTok)).body)['accounts'] as List;
    final bankAcc = accounts.firstWhere((a) => a['code'] == '1020');
    final payResp = await apiPost('/api/supplier-payments', accTok, {
      'branch_id': 1,
      'supplier_id': supplierId,
      'payment_date': '2026-12-07',
      'payment_account_id': bankAcc['id'],
      'payment_method': 'bank_transfer',
      'reference_no': 'IBFT-778899',
      'allocations': [
        {'supplier_invoice_id': invoiceId, 'allocated_paisa': 100000},
      ],
    });
    expect(payResp.statusCode, 201, reason: payResp.body);
    final paymentId = jsonDecode(payResp.body)['voucher']['id'] as int;

    // Open Supplier Ledger and verify running balance & opening BOTH vouchers!
    final ledger = jsonDecode((await apiGet('/api/suppliers/$supplierId/ledger', accTok)).body) as Map<String, dynamic>;
    final entries = ledger['ledger'] as List;
    final purchaseEntry = entries.firstWhere((e) => e['entry_type'] == 'purchase' && e['voucher_id'] == invoiceId);
    final paymentEntry = entries.firstWhere((e) => e['entry_type'] == 'payment' && e['voucher_id'] == paymentId);
    expect(purchaseEntry['credit_paisa'], 250000);
    expect(paymentEntry['debit_paisa'], 100000);

    // Open Purchase Voucher from ledger
    final pv = jsonDecode((await apiGet('/api/supplier-invoices/${purchaseEntry['voucher_id']}/voucher', accTok)).body)['voucher'];
    expect(pv['invoice_number'], 'KDF-9001');
    expect(pv['balance_paisa'], 150000); // PKR 1,500 remaining!

    // Open Payment Voucher from ledger -> shows original details + linked invoice!
    final spv = jsonDecode((await apiGet('/api/supplier-payments/${paymentEntry['voucher_id']}/voucher', accTok)).body)['voucher'];
    expect(spv['reference_no'], 'IBFT-778899');
    expect((spv['linked_invoices'] as List).first['invoice_number'], 'KDF-9001');

    // Acceptance Check 3a: Valid bulk multi-ingredient recipe Excel import
    final recExcel = Excel.createExcel();
    final rs = recExcel[recExcel.getDefaultSheet()!];
    rs.appendRow([TextCellValue('menu_item_sku'), TextCellValue('variant_name'), TextCellValue('ingredient_sku'), TextCellValue('quantity'), TextCellValue('unit')]);
    rs.appendRow([TextCellValue('COF-MOCHA'), TextCellValue(''), TextCellValue('ING-MILK'), IntCellValue(220), TextCellValue('mL')]);
    rs.appendRow([TextCellValue('COF-MOCHA'), TextCellValue(''), TextCellValue('ING-BEANS'), IntCellValue(18), TextCellValue('g')]);
    rs.appendRow([TextCellValue('COF-MOCHA'), TextCellValue(''), TextCellValue('ING-CHOC'), IntCellValue(35), TextCellValue('mL')]);
    final recCommit = await apiPost('/api/recipes/import/commit', purchTok, {
      'file_base64': base64Encode(recExcel.encode()!),
    });
    expect(recCommit.statusCode, 201, reason: recCommit.body);
    expect(jsonDecode(recCommit.body)['saved_recipes_count'], 1);

    // Acceptance Check 3b: Invalid unit in recipe Excel identifies EXACT row (row 3)!
    final badRec = Excel.createExcel();
    final bs = badRec[badRec.getDefaultSheet()!];
    bs.appendRow([TextCellValue('menu_item_sku'), TextCellValue('variant_name'), TextCellValue('ingredient_sku'), TextCellValue('quantity'), TextCellValue('unit')]);
    bs.appendRow([TextCellValue('COF-CAP'), TextCellValue(''), TextCellValue('ING-BEANS'), IntCellValue(18), TextCellValue('g')]);
    bs.appendRow([TextCellValue('COF-CAP'), TextCellValue(''), TextCellValue('ING-MILK'), IntCellValue(2), TextCellValue('buckets')]); // Row 3 invalid!
    final badPrev = await apiPost('/api/recipes/import/preview', purchTok, {
      'file_base64': base64Encode(badRec.encode()!),
    });
    expect(badPrev.statusCode, 200);
    final badData = jsonDecode(badPrev.body) as Map<String, dynamic>;
    expect(badData['error_count'], 1);
    expect((badData['errors'] as List).first['row'], 3);
    expect((badData['errors'] as List).first['errors'].toString(), contains('buckets'));

    // Also verify Trial Balance remains balanced after supplier postings
    final tb = jsonDecode((await apiGet('/api/accounting/trial-balance', ownerTok)).body);
    expect(tb['is_balanced'], isTrue);
  });

  test('Acceptance Check 4: Same-hour sales on two different days stay separate in monthly hourly report & Excel export, and payment totals match shift close', () async {
    final cashierTok = (await login('manager', 'manager123'))['token'] as String;
    final ownerTok = (await login('owner', 'owner123'))['token'] as String;

    // Close any open shift on register 1, open fresh shift on register 2
    final shiftOpen = await apiPost('/api/shifts/open', cashierTok, {
      'branch_id': 1,
      'register_id': 2,
      'opening_cash_paisa': 200000,
    });
    expect(shiftOpen.statusCode, 201);
    final shiftId = jsonDecode(shiftOpen.body)['shift']['id'] as int;

    final menu = jsonDecode((await apiGet('/api/menu', cashierTok)).body) as Map<String, dynamic>;
    final karak = (menu['items'] as List).firstWhere((i) => i['sku'] == 'CHAI-KARAK');

    // Sale A: 2026-12-03 at 14:15 PKT (09:15 UTC) — paid by Cash
    final ordA = jsonDecode((await apiPost('/api/orders', cashierTok, {
      'branch_id': 1,
      'register_id': 2,
      'order_type': 'takeaway',
      'order_source': 'counter',
      'created_at': '2026-12-03T09:15:00Z',
      'items': [{'menu_item_id': karak['id'], 'quantity': 2}],
    })).body)['order'];
    final chkA = await apiPost('/api/orders/${ordA['id']}/checkout', cashierTok, {
      'register_id': 2,
      'completed_at': '2026-12-03T09:15:00Z',
      'payments': [{'payment_method': 'cash', 'amount_paisa': ordA['total_paisa']}],
      'print_receipt': false,
    });
    expect(chkA.statusCode, 200);

    // Sale B: 2026-12-04 at 14:35 PKT (09:35 UTC) — SAME HOUR (14), DIFFERENT DAY! Paid by Card
    final ordB = jsonDecode((await apiPost('/api/orders', cashierTok, {
      'branch_id': 1,
      'register_id': 2,
      'order_type': 'takeaway',
      'order_source': 'counter',
      'created_at': '2026-12-04T09:35:00Z',
      'items': [{'menu_item_id': karak['id'], 'quantity': 1}],
    })).body)['order'];
    final chkB = await apiPost('/api/orders/${ordB['id']}/checkout', cashierTok, {
      'register_id': 2,
      'completed_at': '2026-12-04T09:35:00Z',
      'payments': [{'payment_method': 'card', 'amount_paisa': ordB['total_paisa']}],
      'print_receipt': false,
    });
    expect(chkB.statusCode, 200);

    // Monthly hourly report MUST keep 2026-12-03 hour 14 and 2026-12-04 hour 14 SEPARATE!
    final hourlyResp = await apiGet('/api/reports/hourly?from_date=2026-12-01&to_date=2026-12-31', ownerTok);
    expect(hourlyResp.statusCode, 200);
    final hourlyRows = (jsonDecode(hourlyResp.body)['rows'] as List).cast<Map<String, dynamic>>();
    final dec3Hr14 = hourlyRows.where((r) => r['business_date'] == '2026-12-03' && r['hour'] == 14).toList();
    final dec4Hr14 = hourlyRows.where((r) => r['business_date'] == '2026-12-04' && r['hour'] == 14).toList();
    expect(dec3Hr14.length, 1);
    expect(dec4Hr14.length, 1);
    expect(dec3Hr14.first['total_sales_paisa'], ordA['total_paisa']);
    expect(dec4Hr14.first['total_sales_paisa'], ordB['total_paisa']);

    // Drill down into 2026-12-03 hour 14 transactions
    final txDrill = jsonDecode((await apiGet('/api/reports/hourly/transactions?business_date=2026-12-03&hour=14', ownerTok)).body);
    expect((txDrill['transactions'] as List).any((t) => t['id'] == ordA['id']), isTrue);

    // Excel export preserves BOTH separate rows!
    final xlsxResp = await apiGet('/api/reports/hourly/export.xlsx?from_date=2026-12-01&to_date=2026-12-31', ownerTok);
    expect(xlsxResp.statusCode, 200);
    final decoded = Excel.decodeBytes(xlsxResp.bodyBytes);
    final exportSheet = decoded[decoded.tables.keys.first];
    final dateHourPairs = exportSheet.rows
        .skip(1)
        .map((r) => '${r[0]?.value}::${r[1]?.value}')
        .toList();
    expect(dateHourPairs, contains('2026-12-03::14'));
    expect(dateHourPairs, contains('2026-12-04::14'));

    // Register shift close payment totals match Sales A (cash) + Sales B (card)
    final closeResp = await apiPost('/api/shifts/$shiftId/close', cashierTok, {
      'counted_cash_paisa': 200000 + (ordA['total_paisa'] as int),
    });
    expect(closeResp.statusCode, 200);
    final closedShift = jsonDecode(closeResp.body)['shift'];
    expect(closedShift['cash_difference_paisa'], 0);
    expect(closedShift['total_sales_paisa'], (ordA['total_paisa'] as int) + (ordB['total_paisa'] as int));
  });

  test('Acceptance Check 5: Offline till sale persists across restart and syncs exactly once', () async {
    final cashierTok = (await login('manager', 'manager123'))['token'] as String;
    final menu = jsonDecode((await apiGet('/api/menu', cashierTok)).body) as Map<String, dynamic>;
    final croissant = (menu['items'] as List).firstWhere((i) => i['sku'] == 'BAK-CROIS');

    // Simulate Windows till writing offline sale to local JSON queue file, then restarting & reading it back
    final tempFile = File('${Directory.systemTemp.path}/viola_cafe_offline_queue_test.json');
    final unitPaisa = (croissant['base_price_paisa'] as num).toInt();
    final sub = unitPaisa * 2;
    final expectedTotal = sub + ((sub * 16 + 50) ~/ 100);
    final offlinePayload = {
      'idempotency_key': 'offline-pos1-20261207-0001',
      'branch_id': 1,
      'register_id': 1,
      'order_type': 'takeaway',
      'order_source': 'counter',
      'created_at': DateTime.now().toUtc().toIso8601String(),
      'items': [
        {
          'menu_item_id': croissant['id'],
          'quantity': 2,
          'expected_unit_price_paisa': unitPaisa,
        },
      ],
      'payments': [
        {'payment_method': 'cash', 'amount_paisa': expectedTotal},
      ],
    };
    tempFile.writeAsStringSync(jsonEncode([offlinePayload]));

    // Simulate app restart by reading queue from disk
    final reloaded = (jsonDecode(tempFile.readAsStringSync()) as List).first as Map<String, dynamic>;
    tempFile.deleteSync();

    // First sync succeeds (201)
    final sync1 = await apiPost('/api/sync/offline-sale', cashierTok, reloaded);
    expect(sync1.statusCode, 201, reason: sync1.body);
    final data1 = jsonDecode(sync1.body);
    expect(data1['deduplicated'], isFalse);

    // Duplicate retry after timeout returns SAME order (200, deduplicated=true)
    final sync2 = await apiPost('/api/sync/offline-sale', cashierTok, reloaded);
    expect(sync2.statusCode, 200);
    final data2 = jsonDecode(sync2.body);
    expect(data2['deduplicated'], isTrue);
    expect(data2['order']['id'], data1['order']['id']);
  });

  test('Acceptance Check 6: Manager permissions are enforced by the API (Owner-only areas, assigned permissions, inactive roles); approved refund updates sales, accounting, non-restocked inventory, and KPRA credit note', () async {
    final managerTok = (await login('manager', 'manager123'))['token'] as String;
    final ownerTok = (await login('owner', 'owner123'))['token'] as String;

    // Default Manager can run the day but not Owner-only areas.
    expect((await apiGet('/api/access/users', managerTok)).statusCode, 403);
    expect((await apiPost('/api/staff', managerTok, {'username': 'x', 'email': 'x@x.pk', 'full_name': 'X', 'role': 'manager', 'password': 'pw123456'})).statusCode, 403);
    final bizPut = await http.put(
      Uri.parse('$baseUrl/api/settings/business'),
      headers: {'authorization': 'Bearer $managerTok', 'content-type': 'application/json'},
      body: jsonEncode({'name': 'Hacked Cafe'}),
    );
    expect(bizPut.statusCode, 403);
    final branchPut = await http.put(
      Uri.parse('$baseUrl/api/branches/1'),
      headers: {'authorization': 'Bearer $managerTok', 'content-type': 'application/json'},
      body: jsonEncode({'name': 'Renamed'}),
    );
    expect(branchPut.statusCode, 403);
    expect((await apiGet('/api/reports/owner-dashboard', managerTok)).statusCode, 200);

    // Owner creates a restricted Manager and assigns only a few permissions.
    final created = await apiPost('/api/staff', ownerTok, {
      'username': 'floor',
      'email': 'floor@violacafe.pk',
      'full_name': 'Floor Manager',
      'role': 'manager',
      'password': 'floor12345',
    });
    expect(created.statusCode, 201, reason: created.body);
    final floorId = jsonDecode(created.body)['staff']['id'] as int;
    // Owner-only keys can never be assigned.
    final badAssign = await http.put(
      Uri.parse('$baseUrl/api/access/users/$floorId'),
      headers: {'authorization': 'Bearer $ownerTok', 'content-type': 'application/json'},
      body: jsonEncode({'permissions': ['pos.operate', 'settings.manage']}),
    );
    expect(badAssign.statusCode, 400);
    final assign = await http.put(
      Uri.parse('$baseUrl/api/access/users/$floorId'),
      headers: {'authorization': 'Bearer $ownerTok', 'content-type': 'application/json'},
      body: jsonEncode({'permissions': ['pos.operate', 'tables.operate', 'kitchen.view']}),
    );
    expect(assign.statusCode, 200, reason: assign.body);
    final floorTok = (await login('floor', 'floor12345'))['token'] as String;
    final floorMe = jsonDecode((await apiGet('/api/auth/me', floorTok)).body)['user'];
    expect(floorMe['permissions_customized'], isTrue);
    expect((floorMe['permissions'] as List).contains('pos.refund'), isFalse);
    expect((await apiGet('/api/accounting/trial-balance', floorTok)).statusCode, 403);
    expect((await apiGet('/api/reports/owner-dashboard', floorTok)).statusCode, 403);
    expect((await apiGet('/api/reports/overview', floorTok)).statusCode, 403);
    expect((await apiGet('/api/suppliers', floorTok)).statusCode, 403);

    // Create & pay a test Latte order
    final menu = jsonDecode((await apiGet('/api/menu', managerTok)).body) as Map<String, dynamic>;
    final latte = (menu['items'] as List).firstWhere((i) => i['sku'] == 'COF-LATTE');
    final regVar = (latte['variants'] as List).firstWhere((v) => v['name'] == 'Regular');

    final ord = jsonDecode((await apiPost('/api/orders', floorTok, {
      'branch_id': 1,
      'order_type': 'takeaway',
      'order_source': 'counter',
      'items': [{'menu_item_id': latte['id'], 'variant_id': regVar['id'], 'quantity': 1}],
    })).body)['order'];
    final orderId = ord['id'] as int;
    await apiPost('/api/orders/$orderId/checkout', floorTok, {
      'payments': [{'payment_method': 'cash', 'amount_paisa': ord['total_paisa']}],
      'print_receipt': false,
    });

    // Restricted Manager attempts refund WITHOUT approval -> BLOCKED (403)!
    final blockedRefund = await apiPost('/api/orders/$orderId/refund', floorTok, {
      'refund_type': 'full',
      'reason': 'Customer disliked drink',
    });
    expect(blockedRefund.statusCode, 403);

    // Record milk stock BEFORE refund
    final milkBeforeRefund = ((jsonDecode((await apiGet('/api/inventory/overview', ownerTok)).body)['summary_by_ingredient']) as List)
        .firstWhere((i) => i['sku'] == 'ING-MILK')['total_quantity_base'] as num;

    // Manager with approval right refunds (prepared coffee -> restock_inventory: false!)
    final refundResp = await apiPost('/api/orders/$orderId/refund', managerTok, {
      'refund_type': 'full',
      'reason': 'Spilled drink / customer remake refund',
      'payment_method': 'cash',
      'restock_inventory': false,
    });
    expect(refundResp.statusCode, 200, reason: refundResp.body);
    final refundData = jsonDecode(refundResp.body) as Map<String, dynamic>;
    expect(refundData['order']['status'], 'refunded');

    // KPRA Credit Note submitted & linked!
    final cn = refundData['kpra_credit_note'] as Map<String, dynamic>;
    expect(cn['status'], 'submitted');
    expect(cn['kpra_credit_note_id'], isNotNull);

    // Prepared milk did NOT automatically return to inventory!
    final milkAfterRefund = ((jsonDecode((await apiGet('/api/inventory/overview', ownerTok)).body)['summary_by_ingredient']) as List)
        .firstWhere((i) => i['sku'] == 'ING-MILK')['total_quantity_base'] as num;
    expect(milkAfterRefund, milkBeforeRefund);

    // Sales report reflects refund, accounting Trial Balance stays balanced, audit log has entry!
    final salesRep = jsonDecode((await apiGet('/api/reports/sales', ownerTok)).body);
    expect(salesRep['summary']['total_refunds_paisa'], greaterThanOrEqualTo(ord['total_paisa']));
    final tb = jsonDecode((await apiGet('/api/accounting/trial-balance', ownerTok)).body);
    expect(tb['is_balanced'], isTrue);
    final audits = jsonDecode((await apiGet('/api/audit-logs', ownerTok)).body)['audit_logs'] as List;
    expect(audits.any((a) => a['action'] == 'order.full' && a['entity_id'] == '$orderId'), isTrue);

    // Deactivating the Manager takes effect immediately, even for a token already issued.
    final deactivate = await http.put(
      Uri.parse('$baseUrl/api/access/users/$floorId'),
      headers: {'authorization': 'Bearer $ownerTok', 'content-type': 'application/json'},
      body: jsonEncode({'is_active': false}),
    );
    expect(deactivate.statusCode, 200);
    expect((await apiGet('/api/auth/me', floorTok)).statusCode, 401);
    final relogin = await http.post(
      Uri.parse('$baseUrl/api/auth/login'),
      headers: {'content-type': 'application/json'},
      body: jsonEncode({'username': 'floor', 'password': 'floor12345'}),
    );
    expect(relogin.statusCode, 403);

    // Legacy roles (cashier, waiter, ...) cannot sign in on this deployment.
    await ctx.db.execute(
      "INSERT INTO users (business_id, branch_id, username, email, full_name, role, password_hash) VALUES (1, 1, 'oldcashier', 'oc@violacafe.pk', 'Old Cashier', 'cashier', @h)",
      params: {'h': ctx.security.hashSecret('cashier123')},
    );
    final legacyLogin = await http.post(
      Uri.parse('$baseUrl/api/auth/login'),
      headers: {'content-type': 'application/json'},
      body: jsonEncode({'username': 'oldcashier', 'password': 'cashier123'}),
    );
    expect(legacyLogin.statusCode, 403);
  });

  test('Acceptance Check 7: customer QR menu and public ordering are disabled; reservations, attendance and loyalty still work for Manager', () async {
    final managerTok = (await login('manager', 'manager123'))['token'] as String;
    final ownerTok = (await login('owner', 'owner123'))['token'] as String;

    final menu = jsonDecode((await apiGet('/api/menu', managerTok)).body) as Map<String, dynamic>;
    final panini = (menu['items'] as List).firstWhere((i) => i['sku'] == 'KIT-PANINI');
    final tables = jsonDecode((await apiGet('/api/tables', managerTok)).body)['tables'] as List;
    final table2 = tables.firstWhere((t) => t['table_number'] == 'T2');

    // 1. Old QR links and public endpoints answer 410 Gone and create nothing.
    Future<int> orderCount() async =>
        (await ctx.db.queryOne('SELECT COUNT(*)::INT AS n FROM orders'))!['n'] as int;
    final before = await orderCount();
    for (final path in ['/qr', '/qr/PSH-MAIN', '/api/public/qr-menu/PSH-MAIN']) {
      expect((await http.get(Uri.parse('$baseUrl$path'))).statusCode, 410, reason: path);
    }
    final qrOrderResp = await http.post(
      Uri.parse('$baseUrl/api/public/qr-orders'),
      headers: {'content-type': 'application/json'},
      body: jsonEncode({
        'branch_code': 'PSH-MAIN',
        'order_type': 'dine_in',
        'table_id': table2['id'],
        'customer_name': 'Zara Ahmed',
        'items': [{'menu_item_id': panini['id'], 'quantity': 1}],
      }),
    );
    expect(qrOrderResp.statusCode, 410, reason: qrOrderResp.body);
    expect(jsonDecode(qrOrderResp.body)['code'], 'public_ordering_disabled');
    // Even a signed-in user cannot create an "online menu" order any more.
    final sneaky = await apiPost('/api/orders', managerTok, {
      'branch_id': 1,
      'order_type': 'dine_in',
      'order_source': 'online_menu',
      'table_id': table2['id'],
      'items': [{'menu_item_id': panini['id'], 'quantity': 1}],
    });
    expect(sneaky.statusCode, 410, reason: sneaky.body);
    expect(await orderCount(), before);

    // 2. Manager creates & seats a reservation
    final table3 = tables.firstWhere((t) => t['table_number'] == 'T3');
    final resResp = await apiPost('/api/reservations', managerTok, {
      'branch_id': 1,
      'table_id': table3['id'],
      'customer_name': 'Fawad Khan',
      'customer_phone': '0300-4445566',
      'party_size': 4,
      'reserved_for': DateTime.now().add(const Duration(hours: 1)).toUtc().toIso8601String(),
    });
    expect(resResp.statusCode, 201);
    final resId = jsonDecode(resResp.body)['reservation']['id'];
    final seatResp = await apiPost('/api/reservations/$resId/seat', managerTok, {'table_id': table3['id']});
    expect(seatResp.statusCode, 200);
    expect(jsonDecode(seatResp.body)['reservation']['status'], 'seated');

    // 3. Clock in/out -> attendance report records shift
    final ciResp = await apiPost('/api/attendance/clock-in', managerTok, {'branch_id': 1});
    expect(ciResp.statusCode, 201);
    final coResp = await apiPost('/api/attendance/clock-out', managerTok, {});
    expect(coResp.statusCode, 200);
    expect(jsonDecode(coResp.body)['attendance']['status'], 'clocked_out');
    final attRep = jsonDecode((await apiGet('/api/attendance/report', managerTok)).body);
    expect((attRep['records'] as List).isNotEmpty, isTrue);

    // 4. Customer earns and redeems loyalty points on test sales (internal loyalty records kept)
    final customers = jsonDecode((await apiGet('/api/customers', managerTok)).body)['customers'] as List;
    final hina = customers.firstWhere((c) => c['phone'] == '0300-9876543');
    final startPts = hina['loyalty_points'] as int; // 120 pts

    final loyOrder = jsonDecode((await apiPost('/api/orders', managerTok, {
      'branch_id': 1,
      'order_type': 'takeaway',
      'order_source': 'counter',
      'customer_id': hina['id'],
      'items': [{'menu_item_id': panini['id'], 'quantity': 1}], // PKR 950
    })).body)['order'];

    final paniniPrice = (panini['base_price_paisa'] as num).toInt();
    final netAfterPts = paniniPrice - 5000;
    final expectedPay = netAfterPts + ((netAfterPts * 16 + 50) ~/ 100);
    final loyCheckout = await apiPost('/api/orders/${loyOrder['id']}/checkout', managerTok, {
      'customer_id': hina['id'],
      'redeem_loyalty_points': 50,
      'payments': [{'payment_method': 'jazzcash', 'amount_paisa': expectedPay}],
      'print_receipt': false,
    });
    expect(loyCheckout.statusCode, 200, reason: loyCheckout.body);
    final completedLoy = jsonDecode(loyCheckout.body)['order'];
    expect(completedLoy['loyalty_points_redeemed'], 50);
    expect(completedLoy['loyalty_points_earned'], 10); // floor(1044 / 100) = 10 pts

    final hinaAfter = jsonDecode((await apiGet('/api/customers/${hina['id']}', managerTok)).body)['customer'];
    expect(hinaAfter['loyalty_points'], startPts - 50 + 10);

    // 5. Regression check: food-cost & waste report with explicit date range succeeds (200)
    final fcResp = await apiGet('/api/reports/food-cost?from_date=2026-01-01&to_date=2026-12-31', managerTok);
    expect(fcResp.statusCode, 200, reason: fcResp.body);
    final fcBody = jsonDecode(fcResp.body) as Map<String, dynamic>;
    expect(fcBody.containsKey('cogs_paisa'), isTrue);
    expect(fcBody.containsKey('total_waste_cost_paisa'), isTrue);
    expect(ownerTok, isNotEmpty);
  });

  test('Acceptance Check 8: one definition of net sales across Overview cards, trend chart, hourly report, best sellers, payment mix and drill-downs', () async {
    final managerTok = (await login('manager', 'manager123'))['token'] as String;
    final today = DateTime.now().toUtc().add(const Duration(hours: 5));
    final todayStr =
        '${today.year}-${today.month.toString().padLeft(2, '0')}-${today.day.toString().padLeft(2, '0')}';

    // Ground truth straight from the database: net = sum(subtotal - discount) - refunds before tax.
    final truth = (await ctx.db.queryOne('''
      SELECT COALESCE(SUM(o.subtotal_paisa - o.discount_paisa), 0)::BIGINT
             - COALESCE((SELECT SUM(r.amount_paisa) FROM order_refunds r JOIN orders o2 ON o2.id = r.order_id
                         WHERE o2.status IN ('completed','partially_refunded','refunded')), 0)::BIGINT AS net
      FROM orders o WHERE o.status IN ('completed','partially_refunded','refunded')
    '''))!['net'] as int;

    final wide = '/api/reports/overview?from_date=2000-01-01&to_date=2000-01-02';
    expect((await apiGet(wide, managerTok)).statusCode, 200);

    final salesResp = jsonDecode((await apiGet('/api/reports/sales?from_date=2026-01-01&to_date=2099-12-31', managerTok)).body);
    final net = salesResp['summary']['net_sales_paisa'] as int;
    expect(net, truth, reason: 'Net sales must be menu value - discounts - refunds, excluding tax');
    expect(salesResp['summary']['total_collected_paisa'],
        net + (salesResp['summary']['net_tax_paisa'] as int));

    // Daily series, hourly report and trend all add up to the same net sales.
    final dailySum = (salesResp['daily_series'] as List).fold<int>(0, (a, d) => a + (d['net_sales_paisa'] as int));
    expect(dailySum, net);
    final hourly = jsonDecode((await apiGet('/api/reports/hourly?from_date=2026-01-01&to_date=2099-12-31', managerTok)).body);
    expect(hourly['net_sales_paisa'], net);

    final firstDay = (salesResp['daily_series'] as List).first['business_date'] as String;
    final overview = jsonDecode((await apiGet('/api/reports/overview?from_date=$firstDay&to_date=$todayStr', managerTok)).body);
    expect(overview['summary']['net_sales_paisa'], net);
    expect(overview['trend']['granularity'], 'day');
    expect(overview['trend']['net_sales_paisa'], net);
    expect(overview['definition'], contains('excluding sales tax'));

    // Single day -> hourly trend that matches the same day's card.
    final day = jsonDecode((await apiGet('/api/reports/overview?from_date=$todayStr&to_date=$todayStr', managerTok)).body);
    expect(day['trend']['granularity'], 'hour');
    expect(day['trend']['net_sales_paisa'], day['summary']['net_sales_paisa']);

    // Drill-downs list exactly the bills behind each figure.
    final item = (salesResp['best_sellers'] as List).first;
    final byItem = jsonDecode((await apiGet('/api/reports/orders?from_date=2026-01-01&to_date=2099-12-31&menu_item_id=${item['menu_item_id']}', managerTok)).body)['orders'] as List;
    expect(byItem, isNotEmpty);
    final method = (salesResp['payment_breakdown'] as List).first['payment_method'];
    final byMethod = jsonDecode((await apiGet('/api/reports/orders?from_date=2026-01-01&to_date=2099-12-31&payment_method=$method', managerTok)).body)['orders'] as List;
    expect(byMethod, isNotEmpty);
    expect(byMethod.every((o) => (o['payment_methods'] as String).contains(method)), isTrue);

    // Overview needs-attention alerts carry targets the app can open.
    for (final a in overview['attention'] as List) {
      expect((a['target'] as Map)['screen'], isNotNull);
    }
  });
}
