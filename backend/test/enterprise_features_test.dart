import 'dart:convert';
import 'dart:io';
import 'package:http/http.dart' as http;
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:test/test.dart';
import 'package:viola_cafe_backend/config/app_config.dart';
import 'package:viola_cafe_backend/db/database.dart';
import 'package:viola_cafe_backend/routes/api_router.dart';
import 'package:viola_cafe_backend/routes/app_context.dart';
import 'package:viola_shared/viola_shared.dart';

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

  Future<http.Response> apiPut(String path, String token, Map<String, dynamic> body) =>
      http.put(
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

  test('1. Anti-Theft Security: Timing-Safe Login, Failed & Repeated Login Alerts, High-Value PIN, Auto-Screenshot & SHA-256 Chain', () async {
    final ownerTok = (await login('owner', 'owner123'))['token'] as String;

    // Wrong password & nonexistent user both return 401 cleanly
    final badUser = await http.post(
      Uri.parse('$baseUrl/api/auth/login'),
      headers: {'content-type': 'application/json'},
      body: jsonEncode({'username': 'ghost_user', 'password': 'wrong'}),
    );
    expect(badUser.statusCode, 401);

    for (var i = 0; i < 3; i++) {
      final badPass = await http.post(
        Uri.parse('$baseUrl/api/auth/login'),
        headers: {'content-type': 'application/json'},
        body: jsonEncode({'username': 'manager', 'password': 'wrong_password_$i'}),
      );
      expect(badPass.statusCode, 401);
    }

    // Configure high-value PIN & guard rules
    final setSec = await apiPut('/api/settings/business', ownerTok, {
      'high_value_bill_threshold_paisa': 1200000,
      'sensitive_access_pin': '9988',
      'max_logins_per_hour_alert': 2,
      'auto_screenshot_on_suspicious': true,
    });
    expect(setSec.statusCode, 200, reason: setSec.body);

    // Repeated logins trigger suspicious alert
    await login('manager', 'manager123');
    await login('manager', 'manager123');
    final thirdLogin = await login('manager', 'manager123');
    final mgrTok = thirdLogin['token'] as String;

    // Invalid high-value PIN fails & logs incident
    final badPin = await apiPost('/api/security/verify-high-value-pin', mgrTok, {
      'pin': '0000',
      'entity_type': 'order',
      'entity_id': 'VIP-1',
      'amount_paisa': 1500000,
    });
    expect(badPin.statusCode, 403);

    // Valid high-value PIN succeeds
    final goodPin = await apiPost('/api/security/verify-high-value-pin', mgrTok, {
      'pin': '9988',
      'entity_type': 'order',
      'entity_id': 'VIP-1',
      'amount_paisa': 1500000,
    });
    expect(goodPin.statusCode, 200, reason: goodPin.body);

    // Submit automatic suspicious screenshot (1x1 valid PNG base64)
    const tinyPngBase64 =
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8/5+hHgAHggJ/PchI7wAAAABJRU5ErkJggg==';
    final incResp = await apiPost('/api/security/incidents', mgrTok, {
      'incident_type': 'high_value_pin_failed',
      'severity': 'high',
      'title': 'Unauthorized inspection attempt on VIP table',
      'description': 'Cashier entered wrong PIN on PKR 15,000 table',
      'amount_paisa': 1500000,
      'screenshot_base64': tinyPngBase64,
    });
    expect(incResp.statusCode, 201, reason: incResp.body);

    // Owner views Login & Action Report + Incidents + verifies SHA-256 chain
    final loginRep = jsonDecode((await apiGet('/api/security/login-report', ownerTok)).body) as Map<String, dynamic>;
    final usersSummary = (loginRep['summary_by_user'] as List).cast<Map<String, dynamic>>();
    final mgrSummary = usersSummary.firstWhere((u) => u['username'] == 'manager');
    expect((mgrSummary['login_count'] as num).toInt(), greaterThanOrEqualTo(3));
    expect((mgrSummary['failed_login_count'] as num).toInt(), greaterThanOrEqualTo(3));

    final incList = jsonDecode((await apiGet('/api/security/incidents?include_screenshots=true', ownerTok)).body) as Map<String, dynamic>;
    final incidents = (incList['incidents'] as List).cast<Map<String, dynamic>>();
    expect(incidents.any((i) => i['screenshot_base64'] == tinyPngBase64), isTrue);

    final integrity = incList['integrity'] as Map<String, dynamic>;
    expect(integrity['is_intact'], isTrue);
    expect((integrity['checked_incidents'] as num).toInt(), greaterThan(0));

    // Non-owner cannot view Owner Security Center
    final mgrBlocked = await apiGet('/api/security/incidents', mgrTok);
    expect(mgrBlocked.statusCode, 403);
  });

  test('2. 1-Lac+ (125,000 PKR) Table Bill, Server/Pax/Punch Comment, SadaPay+CC+Cash Split, Receipt & KPRA Breakdown', () async {
    final ownerTok = (await login('owner', 'owner123'))['token'] as String;

    // Open shift first
    await apiPost('/api/shifts/open', ownerTok, {
      'branch_id': 1,
      'register_id': 1,
      'opening_cash_paisa': 1000000,
    });

    final menu = jsonDecode((await apiGet('/api/menu', ownerTok)).body) as Map<String, dynamic>;
    final items = (menu['items'] as List).cast<Map<String, dynamic>>();
    final latte = items.firstWhere((i) => i['sku'] == 'COF-LATTE');
    final regVariant = (latte['variants'] as List).firstWhere((v) => v['name'] == 'Regular');
    final tables = (jsonDecode((await apiGet('/api/tables', ownerTok)).body)['tables'] as List).cast<Map<String, dynamic>>();
    final t1 = tables.first;

    // Preview recipe ingredients before punching
    final prevResp = await apiPost('/api/orders/preview-recipe', ownerTok, {
      'items': [
        {'menu_item_id': latte['id'], 'variant_id': regVariant['id'], 'quantity': 200},
      ],
    });
    expect(prevResp.statusCode, 200, reason: prevResp.body);
    final preview = jsonDecode(prevResp.body) as Map<String, dynamic>;
    expect((preview['ingredients'] as List).isNotEmpty, isTrue);

    // Create 1-Lac+ table order (200 x Regular Latte @ 650 PKR = 130,000 PKR + tax!)
    final ordResp = await apiPost('/api/orders', ownerTok, {
      'branch_id': 1,
      'order_type': 'dine_in',
      'table_id': t1['id'],
      'server_no': 'SRV-07',
      'guest_count': 12,
      'punch_comment': 'VIP Corporate Event — serve hot together',
      'items': [
        {
          'menu_item_id': latte['id'],
          'variant_id': regVariant['id'],
          'quantity': 200,
          'notes': 'Extra foam',
        },
      ],
    });
    expect(ordResp.statusCode, 201, reason: ordResp.body);
    final order = (jsonDecode(ordResp.body)['order'] as Map<String, dynamic>);
    final totalPaisa = (order['total_paisa'] as num).toInt();
    expect(totalPaisa, greaterThanOrEqualTo(10000000), reason: 'Expected >= 1 Lac (100,000 PKR)');
    expect(order['is_high_value'], isTrue);
    expect(order['server_no'], 'SRV-07');
    expect(order['guest_count'], 12);
    expect(order['punch_comment'], contains('VIP Corporate Event'));

    // Split payment across Cash + Credit Card (CC) + SadaPay!
    final cashPart = 5000000; // PKR 50,000
    final cardPart = 4000000; // PKR 40,000
    final sadaPart = totalPaisa - cashPart - cardPart;
    final payResp = await apiPost('/api/orders/${order['id']}/checkout', ownerTok, {
      'payments': [
        {'payment_method': 'cash', 'amount_paisa': cashPart, 'tendered_paisa': cashPart},
        {'payment_method': 'card', 'amount_paisa': cardPart, 'reference_no': 'CC-9911'},
        {'payment_method': 'sadapay', 'amount_paisa': sadaPart, 'reference_no': 'SP-7788'},
      ],
    });
    expect(payResp.statusCode, 200, reason: payResp.body);
    final payJson = jsonDecode(payResp.body) as Map<String, dynamic>;
    final receiptText = ((payJson['print_job'] as Map<String, dynamic>?)?['payload_text'] ?? '').toString();
    expect(receiptText, contains('SRV-07'));
    expect(receiptText, contains('12 pax'));
    expect(receiptText, contains('SadaPay'));

    // KPRA summary shows Cash, CC, and SadaPay breakdown!
    final kpraSum = jsonDecode((await apiGet('/api/kpra/summary', ownerTok)).body) as Map<String, dynamic>;
    final channels = (kpraSum['by_payment_channel'] as List).cast<Map<String, dynamic>>();
    expect(channels.any((c) => c['channel'] == 'cash'), isTrue);
    expect(channels.any((c) => c['channel'] == 'card'), isTrue);
    expect(channels.any((c) => c['channel'] == 'sadapay' && (c['total_amount_paisa'] as num).toInt() == sadaPart), isTrue);

    // Trial balance remains 100% balanced after 1-Lac+ multi-channel checkout
    final tb = jsonDecode((await apiGet('/api/accounting/trial-balance', ownerTok)).body) as Map<String, dynamic>;
    expect(tb['is_balanced'], isTrue);
  });

  test('3. Pre-KOT Zero Decrement ("Tea Idea"), Post-KOT Violation (Manager PIN + Made Wastage + Comment) & Same-Order Replacement', () async {
    final ownerTok = (await login('owner', 'owner123'))['token'] as String;

    // Create restricted cashier-style manager (without managerApprove permission)
    final createStaff = await apiPost('/api/staff', ownerTok, {
      'full_name': 'Cashier Ali',
      'username': 'cashier_ali',
      'email': 'cashier_ali@violacafe.pk',
      'password': 'password123',
      'approval_pin': '4321',
      'role': 'manager',
      'branch_id': 1,
    });
    expect(createStaff.statusCode, 201, reason: createStaff.body);
    final cashierId = (jsonDecode(createStaff.body)['staff'] as Map)['id'] as int;

    // Remove managerApprove permission for cashier_ali via /api/access/users/<id>
    final permResp = await apiPut('/api/access/users/$cashierId', ownerTok, {
      'permissions': ['pos.operate'],
    });
    expect(permResp.statusCode, 200, reason: permResp.body);
    final cashierTok = (await login('cashier_ali', 'password123'))['token'] as String;

    final menu = jsonDecode((await apiGet('/api/menu', ownerTok)).body) as Map<String, dynamic>;
    final items = (menu['items'] as List).cast<Map<String, dynamic>>();
    final latte = items.firstWhere((i) => i['sku'] == 'COF-LATTE');
    final regVariant = (latte['variants'] as List).firstWhere((v) => v['name'] == 'Regular');
    final replacementDish = items.firstWhere((i) => i['id'] != latte['id']);

    // Punch order with 2 items (1x replacementDish as "tea", 1x Latte as "pizza")
    final ordResp = await apiPost('/api/orders', cashierTok, {
      'branch_id': 1,
      'order_type': 'takeaway',
      'punch_comment': 'Test KOT & violation rules',
      'items': [
        {'menu_item_id': replacementDish['id'], 'quantity': 1},
        {'menu_item_id': latte['id'], 'variant_id': regVariant['id'], 'quantity': 1},
      ],
    });
    expect(ordResp.statusCode, 201, reason: ordResp.body);
    final ord = jsonDecode(ordResp.body)['order'] as Map<String, dynamic>;
    final ordItems = (ord['items'] as List).cast<Map<String, dynamic>>();
    final teaItem = ordItems.firstWhere((i) => i['menu_item_id'] == replacementDish['id']);
    final pizzaItem = ordItems.firstWhere((i) => i['menu_item_id'] == latte['id']);

    // 1. BEFORE KOT print: Cashier reduces "Tea" to 0 directly without Manager PIN!
    final preKotZero = await apiPost('/api/orders/${ord['id']}/items/${teaItem['id']}/modify', cashierTok, {
      'new_quantity': 0,
      'comment': 'Guest cancelled tea before kitchen print',
    });
    expect(preKotZero.statusCode, 200, reason: preKotZero.body);

    // 2. Print KOT!
    final kotResp = await apiPost('/api/orders/${ord['id']}/kot', cashierTok, {});
    expect(kotResp.statusCode, 200, reason: kotResp.body);
    final kotJson = jsonDecode(kotResp.body) as Map<String, dynamic>;
    expect(kotJson['kot_number'], isNotEmpty);

    // 3. AFTER KOT print: Cashier WITHOUT Manager PIN is blocked!
    final blockedPostKot = await apiPost('/api/orders/${ord['id']}/items/${pizzaItem['id']}/modify', cashierTok, {
      'new_quantity': 0,
      'made_status': 'made',
      'comment': 'Wants steak instead',
    });
    expect(blockedPostKot.statusCode, 403);

    // 4. AFTER KOT print: With Manager PIN but empty comment is blocked!
    final noComment = await apiPost('/api/orders/${ord['id']}/items/${pizzaItem['id']}/modify', cashierTok, {
      'new_quantity': 0,
      'made_status': 'made',
      'comment': '',
      'manager_username': 'owner',
      'manager_pin': '1111',
    });
    expect(noComment.statusCode, 400);

    // 5. AFTER KOT print: Manager PIN + made + comment + SAME-ORDER replacement item!
    final milkBefore = double.parse((await db.queryOne(
      "SELECT COALESCE(SUM(sb.quantity_base),0) AS q FROM stock_balances sb JOIN ingredients i ON i.id = sb.ingredient_id WHERE i.sku = 'ING-MILK'",
    ))!['q'].toString());

    final violateResp = await apiPost('/api/orders/${ord['id']}/items/${pizzaItem['id']}/modify', cashierTok, {
      'new_quantity': 0,
      'made_status': 'made',
      'comment': 'Guest changed mind after made — wants replacement dish',
      'manager_username': 'owner',
      'manager_pin': '1111',
      'replacement_item': {
        'menu_item_id': replacementDish['id'],
        'quantity': 1,
        'notes': 'Replacement dish on same order',
      },
    });
    expect(violateResp.statusCode, 200, reason: violateResp.body);
    final vJson = jsonDecode(violateResp.body) as Map<String, dynamic>;
    expect(vJson['violation'], isNotNull);
    expect((vJson['wasted_ingredients'] as List).isNotEmpty, isTrue);
    final updatedItems = ((vJson['order'] as Map)['items'] as List).cast<Map<String, dynamic>>();
    expect(
      updatedItems.any((i) => i['menu_item_id'] == replacementDish['id'] && i['item_status'] == 'active'),
      isTrue,
      reason: 'Expected replacement item added as active item in the SAME order',
    );

    // Exact recipe milk (200 mL) was deducted into order_violation wastage!
    final milkAfter = double.parse((await db.queryOne(
      "SELECT COALESCE(SUM(sb.quantity_base),0) AS q FROM stock_balances sb JOIN ingredients i ON i.id = sb.ingredient_id WHERE i.sku = 'ING-MILK'",
    ))!['q'].toString());
    expect(milkBefore - milkAfter, closeTo(200, 0.1));

    // Monthly wastage comparison shows the order violation!
    final wasteRep = jsonDecode((await apiGet('/api/inventory/wastage-comparison', ownerTok)).body) as Map<String, dynamic>;
    expect((wasteRep['violations'] as List).isNotEmpty, isTrue);
  });

  test('4. Multi-Supplier per Product, Supplier vs Ready-to-Cook Wastage, Raw Material Daily Reconciliation & Item-Wise Forecast', () async {
    final ownerTok = (await login('owner', 'owner123'))['token'] as String;

    final inv = jsonDecode((await apiGet('/api/inventory/overview', ownerTok)).body) as Map<String, dynamic>;
    final milk = (inv['summary_by_ingredient'] as List).firstWhere((i) => i['sku'] == 'ING-MILK');
    final milkId = milk['ingredient_id'] as int;
    final locId = ((inv['balances'] as List).first as Map)['storage_location_id'] as int;

    final supList = (jsonDecode((await apiGet('/api/suppliers', ownerTok)).body)['suppliers'] as List).cast<Map<String, dynamic>>();
    expect(supList.length, greaterThanOrEqualTo(2));

    // Link 2 suppliers to the SAME ingredient (Milk) at different prices!
    final link1 = await apiPost('/api/ingredient-suppliers', ownerTok, {
      'ingredient_id': milkId,
      'supplier_id': supList[0]['id'],
      'unit_price_paisa': 22000,
      'purchase_unit': 'L',
      'lead_time_days': 1,
      'is_preferred': true,
    });
    expect(link1.statusCode, 201, reason: link1.body);

    final link2 = await apiPost('/api/ingredient-suppliers', ownerTok, {
      'ingredient_id': milkId,
      'supplier_id': supList[1]['id'],
      'unit_price_paisa': 21000,
      'purchase_unit': 'L',
      'lead_time_days': 2,
      'is_preferred': false,
    });
    expect(link2.statusCode, 201, reason: link2.body);

    // Record Supplier Wastage & Ready-to-Cook Prep Yield Wastage
    final w1 = await apiPost('/api/inventory/movement', ownerTok, {
      'branch_id': 1,
      'ingredient_id': milkId,
      'storage_location_id': locId,
      'movement_type': 'waste',
      'waste_source': 'supplier_spoilage',
      'supplier_id': supList[0]['id'],
      'quantity': 1,
      'unit': 'L',
      'notes': 'Curdled batch from dairy delivery',
    });
    expect(w1.statusCode, 201, reason: w1.body);

    final w2 = await apiPost('/api/inventory/movement', ownerTok, {
      'branch_id': 1,
      'ingredient_id': milkId,
      'storage_location_id': locId,
      'movement_type': 'waste',
      'waste_source': 'ready_to_cook_prep',
      'quantity': 0.5,
      'unit': 'L',
      'raw_quantity': 5,
      'ready_quantity': 4.5,
      'notes': 'Steaming prep loss',
    });
    expect(w2.statusCode, 201, reason: w2.body);

    final wasteCmp = jsonDecode((await apiGet('/api/inventory/wastage-comparison', ownerTok)).body) as Map<String, dynamic>;
    expect((wasteCmp['supplier_wastage'] as List).isNotEmpty, isTrue);
    expect((wasteCmp['ready_to_cook_comparison'] as List).isNotEmpty, isTrue);

    // Issue Daily Raw Material Requisition -> close with ending count -> check reconciliation
    final reqIssue = await apiPost('/api/inventory/raw-requisitions', ownerTok, {
      'branch_id': 1,
      'ingredient_id': milkId,
      'storage_location_id': locId,
      'quantity': 5,
      'unit': 'L',
      'department': 'espresso_bar',
      'notes': 'Morning milk pull',
    });
    expect(reqIssue.statusCode, 201, reason: reqIssue.body);
    final reqId = (jsonDecode(reqIssue.body)['requisition'] as Map)['id'] as int;

    final reqClose = await apiPost('/api/inventory/raw-requisitions/$reqId/close', ownerTok, {
      'closing_remaining': 2,
      'unit': 'L',
      'notes': 'End of day leftover milk',
    });
    expect(reqClose.statusCode, 200, reason: reqClose.body);

    final recon = jsonDecode((await apiGet('/api/inventory/raw-requisitions', ownerTok)).body) as Map<String, dynamic>;
    expect((recon['reconciliation'] as List).isNotEmpty, isTrue);

    // Item-wise inventory + multi-supplier + forecast
    final forecast = jsonDecode((await apiGet('/api/inventory/item-wise-forecast', ownerTok)).body) as Map<String, dynamic>;
    final milkRow = (forecast['items'] as List).firstWhere((i) => i['ingredient_id'] == milkId) as Map<String, dynamic>;
    expect((milkRow['suppliers'] as List).length, greaterThanOrEqualTo(2));
  });

  test('5. Safe Account, Live Petty Cash ("Patty Chat"), Cash/CC/SadaPay Plus-Minus Ledger & Shift Variance Alert', () async {
    final ownerTok = (await login('owner', 'owner123'))['token'] as String;
    final mgrTok = (await login('manager', 'manager123'))['token'] as String;

    // Till drop into Safe Account
    final dep = await apiPost('/api/safe/transactions', mgrTok, {
      'branch_id': 1,
      'tx_type': 'deposit_from_till',
      'amount_paisa': 500000, // PKR 5,000
      'reason': 'Mid-day safe drop',
    });
    expect(dep.statusCode, 201, reason: dep.body);

    // Unauthorized withdrawal from Safe by manager without Owner PIN -> 403 + CRITICAL security incident!
    final unauthWithdraw = await apiPost('/api/safe/transactions', mgrTok, {
      'branch_id': 1,
      'tx_type': 'owner_withdrawal',
      'amount_paisa': 200000,
      'reason': 'Trying without owner approval',
    });
    expect(unauthWithdraw.statusCode, 403);

    // Owner withdraws cleanly from Safe
    final okWithdraw = await apiPost('/api/safe/transactions', ownerTok, {
      'branch_id': 1,
      'tx_type': 'owner_withdrawal',
      'amount_paisa': 100000,
      'reason': 'Bank deposit',
    });
    expect(okWithdraw.statusCode, 201, reason: okWithdraw.body);

    final safeSum = jsonDecode((await apiGet('/api/safe', ownerTok)).body) as Map<String, dynamic>;
    expect((safeSum['safe_balance_paisa'] as num).toInt(), 400000);

    // Live Petty Cash ("Patty Chat"): log BEFORE leaving -> settle afterwards!
    final pcOpen = await apiPost('/api/petty-cash', mgrTok, {
      'branch_id': 1,
      'taken_by_name': 'Bilal Runner',
      'purpose': 'Buying fresh mint & lemons',
      'cash_taken_paisa': 150000, // PKR 1,500 taken
    });
    expect(pcOpen.statusCode, 201, reason: pcOpen.body);
    final advId = (jsonDecode(pcOpen.body)['advance'] as Map)['id'] as int;

    final pcLive = jsonDecode((await apiGet('/api/petty-cash?status=pending_settlement', ownerTok)).body) as Map<String, dynamic>;
    expect((pcLive['pending_cash_out_paisa'] as num).toInt(), 150000);

    final pcSettle = await apiPost('/api/petty-cash/$advId/settle', mgrTok, {
      'actual_spent_paisa': 120000, // PKR 1,200 bill, PKR 300 returned
      'receipt_note': 'Market receipt #44',
    });
    expect(pcSettle.statusCode, 200, reason: pcSettle.body);
    expect((jsonDecode(pcSettle.body)['advance'] as Map)['change_returned_paisa'], 30000);

    // Cash / CC / SadaPay Plus (+) and Minus (-) Ledger
    final pm = jsonDecode((await apiGet('/api/accounting/channel-plus-minus', ownerTok)).body) as Map<String, dynamic>;
    final chList = (pm['channels'] as List).cast<Map<String, dynamic>>();
    expect(chList.any((c) => c['channel'] == 'cash'), isTrue);
    expect(chList.any((c) => c['channel'] == 'sadapay'), isTrue);

    // Close open shift with intentional shortage -> logs cash variance incident!
    final shifts = (jsonDecode((await apiGet('/api/shifts', ownerTok)).body)['shifts'] as List).cast<Map<String, dynamic>>();
    final openShift = shifts.firstWhere((s) => s['status'] == 'open');
    final closeResp = await apiPost('/api/shifts/${openShift['id']}/close', ownerTok, {
      'counted_cash_paisa': 0,
      'notes': 'End account test shortage',
    });
    expect(closeResp.statusCode, 200, reason: closeResp.body);
  });

  test('6. Universal Day/Month Comparison, P&L ("PNS") Compare, Daily Avg Summary, Table/Server/Pax, Forecast & People Food History', () async {
    final ownerTok = (await login('owner', 'owner123'))['token'] as String;
    final today = PktTime.formatDate(DateTime.now());
    final yesterday = PktTime.formatDate(DateTime.now().subtract(const Duration(days: 1)));

    // Create 2 customers & sell them distinct dishes so we test People Food History sorting by Phone & Dish!
    final c1Resp = await apiPost('/api/customers', ownerTok, {'full_name': 'Zara Khan', 'phone': '0300-1111111'});
    final c2Resp = await apiPost('/api/customers', ownerTok, {'full_name': 'Bilal Ahmed', 'phone': '0300-9999999'});
    final c1Id = (jsonDecode(c1Resp.body)['customer'] as Map)['id'] as int;
    final c2Id = (jsonDecode(c2Resp.body)['customer'] as Map)['id'] as int;

    final menuItems = (jsonDecode((await apiGet('/api/menu', ownerTok)).body)['items'] as List).cast<Map<String, dynamic>>();
    final dishA = menuItems[0];
    final dishB = menuItems[1];

    Future<void> buyFor(int custId, Map<String, dynamic> dish) async {
      final ord = (jsonDecode((await apiPost('/api/orders', ownerTok, {
        'branch_id': 1,
        'order_type': 'takeaway',
        'customer_id': custId,
        'items': [{'menu_item_id': dish['id'], 'quantity': 2}],
      })).body)['order'] as Map<String, dynamic>);
      await apiPost('/api/orders/${ord['id']}/checkout', ownerTok, {
        'payments': [{'payment_method': 'cash', 'amount_paisa': ord['total_paisa']}],
      });
    }

    await buyFor(c1Id, dishA);
    await buyFor(c2Id, dishB);

    // 1. Universal comparison + P&L comparison
    final cmp = jsonDecode((await apiGet('/api/reports/compare?a_from=$today&a_to=$today&b_from=$yesterday&b_to=$yesterday', ownerTok)).body)
        as Map<String, dynamic>;
    expect(cmp['period_a'], isNotNull);
    expect(cmp['period_b'], isNotNull);
    final deltas = cmp['deltas'] as Map<String, dynamic>;
    expect(deltas['net_sales'], isNotNull);
    expect(deltas['net_profit'], isNotNull);
    expect(deltas['total_waste'], isNotNull);
    expect(deltas['kpra_tax'], isNotNull);

    final pnlCmp = jsonDecode((await apiGet('/api/accounting/profit-loss/compare?a_from=$today&a_to=$today&b_from=$yesterday&b_to=$yesterday', ownerTok)).body)
        as Map<String, dynamic>;
    expect(pnlCmp['comparison'], isNotNull);

    // 2. Daily summary & averages + Table/Server/Pax summary + Forecast
    final daily = jsonDecode((await apiGet('/api/reports/daily-summary?from_date=$yesterday&to_date=$today', ownerTok)).body) as Map<String, dynamic>;
    expect((daily['averages'] as Map)['total_bills'], greaterThan(0));

    final ts = jsonDecode((await apiGet('/api/reports/table-server-summary?from_date=$today&to_date=$today', ownerTok)).body) as Map<String, dynamic>;
    expect((ts['by_server'] as List).any((s) => s['server_label'] == 'SRV-07'), isTrue);

    final fc = jsonDecode((await apiGet('/api/reports/forecast', ownerTok)).body) as Map<String, dynamic>;
    expect((fc['next_7_days'] as List).length, 7);

    // 3. People Food History sorted by phone & filtered by what they eat!
    final byPhone = jsonDecode((await apiGet('/api/customers/history?sort_by=phone&sort_dir=asc', ownerTok)).body) as Map<String, dynamic>;
    final people = (byPhone['people'] as List).cast<Map<String, dynamic>>();
    final phones = people.map((p) => p['phone'].toString()).toList();
    expect(phones.indexOf('0300-1111111'), lessThan(phones.indexOf('0300-9999999')));

    final byDish = jsonDecode((await apiGet('/api/customers/history?dish=${Uri.encodeQueryComponent(dishB['name'].toString())}', ownerTok)).body)
        as Map<String, dynamic>;
    final dishPeople = (byDish['people'] as List).cast<Map<String, dynamic>>();
    expect(dishPeople.any((p) => p['phone'] == '0300-9999999'), isTrue);
    expect(dishPeople.any((p) => p['phone'] == '0300-1111111'), isFalse);
  });

  test('7. Fingerprint / Biometric Attendance Enrollment, Punch, Hardware Webhook & Audited Edit', () async {
    final ownerTok = (await login('owner', 'owner123'))['token'] as String;
    final staff = (jsonDecode((await apiGet('/api/staff', ownerTok)).body)['staff'] as List).cast<Map<String, dynamic>>();
    final mgr = staff.firstWhere((s) => s['username'] == 'manager');

    // Enroll fingerprint template + hardware device UID
    final enroll = await apiPost('/api/attendance/fingerprint/enroll', ownerTok, {
      'user_id': mgr['id'],
      'fingerprint_template_id': 'FP-MGR-001',
      'biometric_device_uid': 'ZK-DEVICE-99',
    });
    expect(enroll.statusCode, 200, reason: enroll.body);

    // Biometric fingerprint clock-in (auto)
    final fpIn = await apiPost('/api/attendance/fingerprint/punch', ownerTok, {
      'fingerprint_template_id': 'FP-MGR-001',
      'branch_id': 1,
      'action': 'auto',
      'notes': 'Morning thumb scan',
    });
    expect(fpIn.statusCode, 200, reason: fpIn.body);
    final fpInJson = jsonDecode(fpIn.body) as Map<String, dynamic>;
    expect(fpInJson['action'], 'clock_in');
    final recId = (fpInJson['attendance'] as Map)['id'] as int;

    // Biometric fingerprint clock-out (auto)
    final fpOut = await apiPost('/api/attendance/fingerprint/punch', ownerTok, {
      'fingerprint_template_id': 'FP-MGR-001',
      'branch_id': 1,
      'action': 'auto',
    });
    expect(fpOut.statusCode, 200, reason: fpOut.body);
    expect(jsonDecode(fpOut.body)['action'], 'clock_out');

    // Hardware USB/ZKTeco webhook punch
    final hw = await apiPost('/api/attendance/biometric-device/webhook', ownerTok, {
      'biometric_device_uid': 'ZK-DEVICE-99',
      'branch_id': 1,
    });
    expect(hw.statusCode, anyOf(200, 201), reason: hw.body);

    // Manual edit of attendance record with mandatory audit reason
    final editAtt = await apiPut('/api/attendance/$recId', ownerTok, {
      'notes': 'Adjusted after power outage',
      'edit_reason': 'Fixed morning scan timestamp',
    });
    expect(editAtt.statusCode, 200, reason: editAtt.body);
    expect((jsonDecode(editAtt.body)['attendance'] as Map)['edit_reason'], 'Fixed morning scan timestamp');
  });

  test('8. Smart Zero-Error Excel/CSV Auto-Template Agent (Auto-Detect -> Edit -> Confirm -> Commit -> Export .xlsx) + Post-Import Edit of Invoice & Expense', () async {
    final ownerTok = (await login('owner', 'owner123'))['token'] as String;
    final sup = (jsonDecode((await apiGet('/api/suppliers', ownerTok)).body)['suppliers'] as List).first as Map<String, dynamic>;
    final ing = (jsonDecode((await apiGet('/api/inventory/overview', ownerTok)).body)['summary_by_ingredient'] as List)
        .firstWhere((i) => i['sku'] == 'ING-MILK') as Map<String, dynamic>;

    // Messy CSV with banner row, non-standard headers, Rs. prefixes, and 'ltr' unit alias!
    final messyCsv = [
      'VOILA CAFE RAW SUPPLIER SHEET — DECEMBER 2026',
      'Vendor,Bill No,Item,Qty,UOM,Rate (PKR),Date',
      '${sup['code']},INV-SMART-901,${ing['sku']},10,ltr,Rs. 220,2026-12-26',
    ].join('\n');

    // Step A: Analyze messy file
    final analyzeResp = await apiPost('/api/smart-import/analyze', ownerTok, {
      'file_name': 'messy_dairy_bill.csv',
      'file_base64': base64Encode(utf8.encode(messyCsv)),
    });
    expect(analyzeResp.statusCode, 200, reason: analyzeResp.body);
    final analysis = jsonDecode(analyzeResp.body) as Map<String, dynamic>;
    expect(analysis['detected_type'], 'supplier_invoice');
    expect(analysis['ready_to_commit'], isTrue, reason: 'Expected 0 errors: ${analysis['rows']}');
    final rawRows = (analysis['rows'] as List).cast<Map<String, dynamic>>();
    expect(rawRows.length, 1);
    final editableRows = rawRows.map((r) => Map<String, dynamic>.from(r['data'] as Map)).toList();

    // Step B: Simulate user manually editing quantity from 10 -> 12 before confirming!
    editableRows[0]['quantity'] = 12;
    editableRows[0]['line_total_pkr'] = 12 * (editableRows[0]['unit_price_pkr'] as num);

    // Step C: Export converted clean Viola Excel template (.xlsx)
    final xlsxResp = await apiPost('/api/smart-import/export.xlsx', ownerTok, {
      'import_type': 'supplier_invoice',
      'rows': editableRows,
    });
    expect(xlsxResp.statusCode, 200);
    expect(xlsxResp.bodyBytes.length, greaterThan(500));

    // Step D: Confirm & Commit atomically!
    final commitResp = await apiPost('/api/smart-import/commit', ownerTok, {
      'import_type': 'supplier_invoice',
      'rows': editableRows,
      'confirmed': true,
    });
    expect(commitResp.statusCode, 201, reason: commitResp.body);
    final commitJson = jsonDecode(commitResp.body) as Map<String, dynamic>;
    expect((commitJson['committed_count'] as num).toInt(), 1);
    final invoiceId = ((commitJson['vouchers'] as List).first as Map)['id'] as int;

    // Step E: Edit the imported Supplier Invoice AFTER creation!
    final editInv = await apiPut('/api/supplier-invoices/$invoiceId', ownerTok, {
      'invoice_number': 'INV-SMART-901-REV',
      'tax_paisa': 15000,
      'notes': 'Corrected invoice number & tax after delivery check',
      'reason': 'Post-import typo fix',
    });
    expect(editInv.statusCode, 200, reason: editInv.body);
    expect((jsonDecode(editInv.body)['voucher'] as Map)['invoice_number'], 'INV-SMART-901-REV');

    // Step F: Record an Expense & then manually Edit it AFTER creation!
    final accounts = (jsonDecode((await apiGet('/api/accounting/accounts', ownerTok)).body)['accounts'] as List).cast<Map<String, dynamic>>();
    final expAcc = accounts.firstWhere((a) => a['account_type'] == 'expense' && a['sub_type'] != 'cogs');
    final cashAcc = accounts.firstWhere((a) => a['code'] == '1010');

    final expResp = await apiPost('/api/accounting/expenses', ownerTok, {
      'branch_id': 1,
      'expense_date': '2026-12-26',
      'expense_account_id': expAcc['id'],
      'payment_account_id': cashAcc['id'],
      'amount_paisa': 300000,
      'payee': 'WAPDA',
      'description': 'Electricity bill',
    });
    expect(expResp.statusCode, 201, reason: expResp.body);
    final expId = (jsonDecode(expResp.body)['expense'] as Map)['id'] as int;

    final editExp = await apiPut('/api/accounting/expenses/$expId', ownerTok, {
      'expense_date': '2026-12-26',
      'expense_account_id': expAcc['id'],
      'payment_account_id': cashAcc['id'],
      'amount_paisa': 325000,
      'payee': 'WAPDA Corrected',
      'description': 'Electricity bill with late fee',
      'reason': 'Corrected bill amount',
    });
    expect(editExp.statusCode, 200, reason: editExp.body);
    expect((jsonDecode(editExp.body)['expense'] as Map)['amount_paisa'], 325000);

    // Verify Trial Balance is STILL 100% balanced after all edits!
    final tb = jsonDecode((await apiGet('/api/accounting/trial-balance', ownerTok)).body) as Map<String, dynamic>;
    expect(tb['is_balanced'], isTrue);
  });

  test('9. Takeaway Phone+Name Auto-Save -> Check Inactive 7+ Days -> Give Win-Back Discount -> POS Lookup & Auto-Redemption', () async {
    final ownerTok = (await login('owner', 'owner123'))['token'] as String;
    final menuItems = (jsonDecode((await apiGet('/api/menu', ownerTok)).body)['items'] as List).cast<Map<String, dynamic>>();
    final dish = menuItems.first;

    // 1. Place a Takeaway order entering ONLY customer_name & customer_phone (no pre-existing customer_id!)
    final ordResp = await apiPost('/api/orders', ownerTok, {
      'branch_id': 1,
      'order_type': 'takeaway',
      'customer_name': 'Saad Takeaway',
      'customer_phone': '0311-5556677',
      'items': [
        {'menu_item_id': dish['id'], 'quantity': 2},
      ],
    });
    expect(ordResp.statusCode, 201, reason: ordResp.body);
    final ord = jsonDecode(ordResp.body)['order'] as Map<String, dynamic>;
    expect(ord['customer_id'], isNotNull, reason: 'Takeaway phone+name should auto-create & attach customer!');
    final custId = (ord['customer_id'] as num).toInt();

    // Complete order 10 days ago so Saad is inactive for > 7 days!
    final tenDaysAgoIso = DateTime.now().toUtc().subtract(const Duration(days: 10)).toIso8601String();
    final payResp = await apiPost('/api/orders/${ord['id']}/checkout', ownerTok, {
      'payments': [
        {'payment_method': 'cash', 'amount_paisa': ord['total_paisa']},
      ],
      'custom_completed_at': tenDaysAgoIso,
    });
    expect(payResp.statusCode, 200, reason: payResp.body);
    // Backdate completed_at in DB to simulate 10 days ago cleanly
    await db.execute(
      'UPDATE orders SET completed_at = NOW() - INTERVAL \'10 days\' WHERE id = @oid',
      params: {'oid': ord['id']},
    );

    // 2. Check who hasn't ordered for 7+ days (Takeaway Only)!
    final inactive7 = jsonDecode(
      (await apiGet('/api/customers/history?inactive_days=7&order_type=takeaway&sort_by=inactive_days&sort_dir=desc', ownerTok)).body,
    ) as Map<String, dynamic>;
    expect((inactive7['inactive_7d_count'] as num).toInt(), greaterThanOrEqualTo(1));
    final inactivePeople = (inactive7['people'] as List).cast<Map<String, dynamic>>();
    final saad = inactivePeople.firstWhere((p) => p['phone'] == '0311-5556677');
    expect((saad['days_since_last_order'] as num).toInt(), greaterThanOrEqualTo(9));
    expect((saad['takeaway_orders_count'] as num).toInt(), 1);

    // 3. Give Saad a 15% OFF Win-Back Discount valid for 7 days!
    final giveDisc = await apiPost('/api/customers/$custId/winback-discount', ownerTok, {
      'discount_type': 'percent',
      'discount_value': 15,
      'valid_days': 7,
      'reason': 'We missed you — 10 days inactive!',
      'contact_note': 'Sent WhatsApp win-back message',
    });
    expect(giveDisc.statusCode, 200, reason: giveDisc.body);

    // 4. When Saad comes back to POS and cashier types phone (even without dashes!), POS lookup finds his 15% Win-Back Discount!
    final lookup = jsonDecode((await apiGet('/api/customers/lookup?phone=03115556677', ownerTok)).body) as Map<String, dynamic>;
    final lookedUp = lookup['customer'] as Map<String, dynamic>;
    expect(lookedUp['full_name'], 'Saad Takeaway');
    expect(lookedUp['has_active_winback_discount'], isTrue);
    expect(lookedUp['winback_discount_type'], 'percent');
    expect(lookedUp['winback_discount_value'], 15);

    // 5. Saad orders again with his Win-Back Discount applied -> checkout automatically marks the one-time offer redeemed!
    final ord2Resp = await apiPost('/api/orders', ownerTok, {
      'branch_id': 1,
      'order_type': 'takeaway',
      'customer_id': custId,
      'customer_phone': '0311-5556677',
      'discount_paisa': 10000,
      'discount_reason': 'Win-back discount (15%)',
      'items': [
        {'menu_item_id': dish['id'], 'quantity': 2},
      ],
    });
    expect(ord2Resp.statusCode, 201, reason: ord2Resp.body);
    final ord2 = jsonDecode(ord2Resp.body)['order'] as Map<String, dynamic>;
    final pay2 = await apiPost('/api/orders/${ord2['id']}/checkout', ownerTok, {
      'payments': [
        {'payment_method': 'cash', 'amount_paisa': ord2['total_paisa']},
      ],
    });
    expect(pay2.statusCode, 200, reason: pay2.body);

    // Offer is now cleanly cleared after redemption!
    final lookupAfter = jsonDecode((await apiGet('/api/customers/lookup?phone=0311-5556677', ownerTok)).body) as Map<String, dynamic>;
    expect((lookupAfter['customer'] as Map)['has_active_winback_discount'], isFalse);
  });
}
