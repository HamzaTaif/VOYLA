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
    expect(resp.statusCode, 200, reason: 'Login failed: ${resp.body}');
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
    await seedDatabase(ctx, templatesDir: '../templates', writeTemplates: false);

    final handler = buildApiHandler(ctx);
    server = await shelf_io.serve(handler, InternetAddress.loopbackIPv4, 0);
    baseUrl = 'http://127.0.0.1:${server.port}';
  });

  tearDownAll(() async {
    await server.close(force: true);
    await kpraSim.stop();
    await db.close();
  });

  test('Auto P&L, Auto SJL/CJL/GL, Punch More + KOT, and 100% Reconciled Item-Wise & Summary Comparison', () async {
    final ownerTok = (await login('owner', 'owner123'))['token'] as String;

    // Verify complete 26-category, 170-item official Voila Cafe menu is seeded with descriptions & pizza sizes
    final menu = jsonDecode((await apiGet('/api/menu', ownerTok)).body) as Map<String, dynamic>;
    final cats = (menu['categories'] as List).cast<Map<String, dynamic>>();
    final existingItems = (menu['items'] as List).cast<Map<String, dynamic>>();
    expect(cats.length, 26);
    expect(existingItems.length, 170);

    final crownPizza = existingItems.firstWhere((i) => i['sku'] == 'SPZ-CROWN');
    expect(crownPizza['base_price_paisa'], 144900);
    expect((crownPizza['variants'] as List).length, 3);
    expect(crownPizza['description'].toString(), contains('Voila Special Sauce'));

    final hiTea = existingItems.firstWhere((i) => i['sku'] == 'PLT-HITEA');
    expect(hiTea['base_price_paisa'], 209900);
    expect(hiTea['description'].toString(), contains('3 Mini Pizzas'));
    expect(hiTea['description'].toString(), contains('2 Drinks of Choice'));

    final tbone = existingItems.firstWhere((i) => i['sku'] == 'STK-TBONE');
    expect(tbone['base_price_paisa'], 350000);

    final kitchenCatId = (cats.firstWhere((c) => c['name'].toString().contains('Sandwiches'))['id'] as num).toInt();
    final coffee = existingItems.firstWhere((i) => i['sku'] == 'COF-CAP');

    final burgerResp = await apiPost('/api/menu/items', ownerTok, {
      'category_id': kitchenCatId,
      'sku': 'BRG-CLASSIC',
      'name': 'Classic Smash Burger',
      'base_price_paisa': 65000, // PKR 650
      'kitchen_station': 'hot_kitchen',
    });
    expect(burgerResp.statusCode, 201, reason: burgerResp.body);
    final burger = jsonDecode(burgerResp.body)['item'] as Map<String, dynamic>;
    final burgerId = (burger['id'] as num).toInt();

    final today = PktTime.formatDate(DateTime.now());
    final yesterdayDt = DateTime.now().toUtc().add(PktTime.pktOffset).subtract(const Duration(days: 1));
    final yesterday = '${yesterdayDt.year.toString().padLeft(4, '0')}-${yesterdayDt.month.toString().padLeft(2, '0')}-${yesterdayDt.day.toString().padLeft(2, '0')}';
    final yestIso = DateTime.utc(yesterdayDt.year, yesterdayDt.month, yesterdayDt.day, 10, 0).toIso8601String();

    // 1. Yesterday sale: 3 Classic Burgers @ 650 = PKR 1,950
    final yOrdResp = await apiPost('/api/orders', ownerTok, {
      'branch_id': 1,
      'order_type': 'takeaway',
      'custom_created_at': yestIso,
      'items': [
        {'menu_item_id': burgerId, 'quantity': 3},
      ],
    });
    expect(yOrdResp.statusCode, 201, reason: yOrdResp.body);
    final yOrd = jsonDecode(yOrdResp.body)['order'] as Map<String, dynamic>;
    final yPay = await apiPost('/api/orders/${yOrd['id']}/checkout', ownerTok, {
      'custom_completed_at': yestIso,
      'payments': [
        {'payment_method': 'cash', 'amount_paisa': yOrd['total_paisa'], 'tendered_paisa': yOrd['total_paisa']},
      ],
    });
    expect(yPay.statusCode, 200, reason: yPay.body);
    // Backdate yesterday order business_date and its auto-posted journal entries for deterministic comparison
    final yOrdId = (yOrd['id'] as num).toInt();
    await db.execute(
      "UPDATE orders SET business_date = CAST(@d AS DATE) WHERE id = @id",
      params: {'d': yesterday, 'id': yOrdId},
    );
    await db.execute(
      "UPDATE journal_entries SET entry_date = CAST(@d AS DATE) WHERE reference_type = 'order' AND reference_id = @id",
      params: {'d': yesterday, 'id': yOrdId},
    );

    // 2. Today order: Punch 4 Burgers + 1 Coffee, Print KOT, Punch More (+2 Burgers),
    //    Violate Coffee post-KOT (so violated item MUST be excluded!), Apply PKR 250 discount, Checkout!
    final tOrdResp = await apiPost('/api/orders', ownerTok, {
      'branch_id': 1,
      'order_type': 'dine_in',
      'server_no': 'S-01',
      'guest_count': 4,
      'discount_paisa': 25000, // PKR 250 discount
      'discount_reason': 'Manager loyalty discount',
      'items': [
        {'menu_item_id': burgerId, 'quantity': 4},
        {'menu_item_id': coffee['id'], 'quantity': 1},
      ],
    });
    expect(tOrdResp.statusCode, 201, reason: tOrdResp.body);
    final tOrd = jsonDecode(tOrdResp.body)['order'] as Map<String, dynamic>;
    final tOrdId = (tOrd['id'] as num).toInt();

    // Print KOT #1
    final kot1 = await apiPost('/api/orders/$tOrdId/kot', ownerTok, {});
    expect(kot1.statusCode, 200, reason: kot1.body);
    expect((jsonDecode(kot1.body)['kot_number'] ?? '').toString(), startsWith('KOT-'));

    // Punch More (+2 Burgers onto same open order) & Print KOT #2
    final moreResp = await apiPost('/api/orders/$tOrdId/items', ownerTok, {
      'items': [
        {'menu_item_id': burgerId, 'quantity': 2},
      ],
      'punch_comment': 'Table asked for 2 more burgers',
    });
    expect(moreResp.statusCode, 200, reason: moreResp.body);
    final kot2 = await apiPost('/api/orders/$tOrdId/kot', ownerTok, {});
    expect(kot2.statusCode, 200, reason: kot2.body);

    // Violate Coffee post-KOT (cancel it cleanly)
    final ordDetail = jsonDecode((await apiGet('/api/orders/$tOrdId', ownerTok)).body)['order'] as Map<String, dynamic>;
    final ordItems = (ordDetail['items'] as List).cast<Map<String, dynamic>>();
    final coffeeLine = ordItems.firstWhere((i) => (i['menu_item_id'] as num).toInt() == (coffee['id'] as num).toInt());
    final violResp = await apiPost('/api/orders/$tOrdId/items/${coffeeLine['id']}/modify', ownerTok, {
      'new_quantity': 0,
      'made_status': 'unmade',
      'comment': 'Guest cancelled coffee before prep',
      'manager_username': 'owner',
      'manager_pin': '1111',
    });
    expect(violResp.statusCode, 200, reason: violResp.body);
    final afterViol = jsonDecode(violResp.body)['order'] as Map<String, dynamic>;

    // Checkout today's order (6 active Burgers @ PKR 650 = PKR 3,900 gross, -PKR 250 discount = PKR 3,650 net!)
    final tPay = await apiPost('/api/orders/$tOrdId/checkout', ownerTok, {
      'payments': [
        {'payment_method': 'cash', 'amount_paisa': afterViol['total_paisa'], 'tendered_paisa': afterViol['total_paisa']},
      ],
    });
    expect(tPay.statusCode, 200, reason: tPay.body);

    // 3. Verify Item-Wise & Summary-Wise Report + Comparison (Today vs Yesterday)!
    final iwResp = await apiGet(
      '/api/reports/item-wise?from_date=$today&to_date=$today&compare_from=$yesterday&compare_to=$yesterday&branch_id=1',
      ownerTok,
    );
    expect(iwResp.statusCode, 200, reason: iwResp.body);
    final iw = jsonDecode(iwResp.body) as Map<String, dynamic>;
    final rec = iw['reconciliation'] as Map<String, dynamic>;
    final summary = iw['summary'] as Map<String, dynamic>;
    final reportItems = (iw['items'] as List).cast<Map<String, dynamic>>();

    // Exact 0 paisa reconciliation between Item-Wise and Summary-Wise!
    expect(rec['is_exact_match'], isTrue);
    expect(rec['gross_diff_paisa'], 0);
    expect(rec['discount_diff_paisa'], 0);
    expect(rec['refund_diff_paisa'], 0);
    expect(rec['net_diff_paisa'], 0);

    // Cancelled/violated Coffee is NOT in active items!
    expect(reportItems.any((i) => (i['menu_item_id'] as num).toInt() == (coffee['id'] as num).toInt()), isFalse);

    // Classic Smash Burger shows exact unit price PKR 650, 6 sold today vs 3 yesterday (+3 / +100% qty!)
    final burgerRow = reportItems.firstWhere((i) => (i['menu_item_id'] as num).toInt() == burgerId);
    expect(burgerRow['unit_price_paisa'], 65000);
    expect(burgerRow['net_quantity'], 6);
    expect(burgerRow['gross_sales_paisa'], 390000); // 6 * 650
    expect(burgerRow['discount_paisa'], 25000); // PKR 250
    expect(burgerRow['net_sales_paisa'], 365000); // PKR 3,650 == summary net_sales_paisa!
    expect(summary['net_sales_paisa'], 365000);
    expect(burgerRow['prev_net_quantity'], 3);
    expect(burgerRow['qty_delta'], 3);
    expect(burgerRow['prev_net_sales_paisa'], 195000);
    expect(burgerRow['net_delta_paisa'], 170000);

    // Item-wise Excel export returns valid .xlsx bytes (PK zip header)
    final iwXlsx = await apiGet('/api/reports/item-wise/export.xlsx?from_date=$today&to_date=$today&compare_from=$yesterday&compare_to=$yesterday&branch_id=1', ownerTok);
    expect(iwXlsx.statusCode, 200);
    expect(iwXlsx.bodyBytes.length, greaterThan(100));
    expect(iwXlsx.bodyBytes[0], 0x50); // 'P'
    expect(iwXlsx.bodyBytes[1], 0x4B); // 'K'

    // 4. Verify Auto P&L (with branch_id, margins, balanced flag, and Excel export)
    final pnlResp = await apiGet('/api/accounting/profit-loss?from_date=$today&to_date=$today&branch_id=1', ownerTok);
    expect(pnlResp.statusCode, 200, reason: pnlResp.body);
    final pnl = jsonDecode(pnlResp.body) as Map<String, dynamic>;
    expect(pnl['auto_posted'], isTrue);
    expect(pnl['books_balanced'], isTrue);
    expect(pnl['gross_sales_paisa'], 390000);
    expect(pnl['sales_discounts_paisa'], 25000);
    expect(pnl['total_revenue_paisa'], 365000);

    final pnlXlsx = await apiGet('/api/accounting/profit-loss/export.xlsx?from_date=$today&to_date=$today&branch_id=1', ownerTok);
    expect(pnlXlsx.statusCode, 200);
    expect(pnlXlsx.bodyBytes[0], 0x50);

    // 5. Verify Auto SJL, Auto CJL (Cash & COGS), and Auto GL + Excel export
    for (final ledgerType in ['sjl', 'cjl_cash', 'cjl_cogs', 'gl']) {
      final lResp = await apiGet(
        '/api/accounting/auto-ledger?type=$ledgerType&from_date=$today&to_date=$today&branch_id=1',
        ownerTok,
      );
      expect(lResp.statusCode, 200, reason: 'Ledger $ledgerType failed: ${lResp.body}');
      final lJson = jsonDecode(lResp.body) as Map<String, dynamic>;
      expect(lJson['auto_posted'], isTrue);
      if (ledgerType == 'sjl') {
        expect(lJson['is_balanced'], isTrue);
        final ssm = lJson['sales_summary'] as Map<String, dynamic>;
        expect(ssm['net_sales_paisa'], 365000);
      }
      if (ledgerType == 'gl') {
        expect(lJson['is_balanced'], isTrue);
      }
    }

    final sjlXlsx = await apiGet('/api/accounting/auto-ledger/export.xlsx?type=sjl&from_date=$today&to_date=$today&branch_id=1', ownerTok);
    expect(sjlXlsx.statusCode, 200);
    expect(sjlXlsx.bodyBytes[0], 0x50);
  });
}
