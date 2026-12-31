import 'dart:io';
import 'package:viola_cafe_backend/config/app_config.dart';
import 'package:viola_cafe_backend/db/database.dart';
import 'package:viola_cafe_backend/db/official_menu.dart';
import 'package:viola_cafe_backend/routes/app_context.dart';
import 'package:viola_cafe_backend/services/accounting_service.dart';

/// Seeds realistic Pakistani café data for Viola Cafe Specialty Coffee & Bistro (Peshawar + Islamabad)
/// and generates downloadable Excel templates in `../templates/`.
Future<void> seedDatabase(AppContext ctx, {String? templatesDir, bool writeTemplates = true}) async {
  final db = ctx.db;
  final sec = ctx.security;

  final existing = await db.queryOne('SELECT id FROM businesses LIMIT 1');
  if (existing != null) {
    final bizId = asInt(existing['id']);
    final hasOfficial = await db.queryOne(
      "SELECT id FROM menu_items WHERE business_id = @b AND sku = 'APP-SKEWERS' LIMIT 1",
      params: {'b': bizId},
    );
    if (hasOfficial == null) {
      final res = await db.runTx((tx) => syncOfficialVoilaMenu(db, bizId, session: tx));
      stdout.writeln(
        'Synced official Voila menu (${res['total_items']} items across ${res['categories_synced']} categories) into existing business id=$bizId.',
      );
    } else {
      stdout.writeln('Database already seeded (business id=$bizId).');
    }
    if (writeTemplates) _writeTemplates(ctx, templatesDir);
    return;
  }

  await db.runTx((tx) async {
    // 1. Business
    final biz = await db.queryOne(
      '''
      INSERT INTO businesses (
        name, legal_name, ntn, strn, phone, email, currency_code, timezone,
        default_tax_rate, loyalty_earn_pkr_per_point, loyalty_redeem_pkr_per_point,
        receipt_header, receipt_footer
      ) VALUES (
        'Viola Cafe', 'Viola Cafe Hospitality (Pvt.) Ltd.', 'K123456', 'KPRA-3200192',
        '+92 91 5701122', 'hello@violacafe.pk', 'PKR', 'Asia/Karachi',
        16.00, 100, 1,
        'Specialty Coffee • Bakery • All-Day Bistro',
        'Shukriya! Scan the KPRA QR to verify your invoice.'
      ) RETURNING id
      ''',
      session: tx,
    );
    final bizId = asInt(biz!['id']);

    // 2. Branches (Peshawar Main + Islamabad F-7)
    final mainBranch = await db.queryOne(
      '''
      INSERT INTO branches (
        business_id, code, name, address, city, phone, tax_rate,
        kpra_enabled, kpra_route_mode, kpra_ntn, kpra_pos_id, kpra_api_key,
        kpra_utility_url, kpra_direct_url, kpra_credit_note_url
      ) VALUES (
        @bid, 'PSH-MAIN', 'Viola Cafe HBK Arena', 'HBK Arena, Peshawar', 'Peshawar',
        '091-5701122', 16.00,
        TRUE, @kmode, 'K123456', 'K123456', 'KPRA@123a',
        @kutil, @kdir, @kcn
      ) RETURNING id
      ''',
      params: {
        'bid': bizId,
        'kmode': ctx.config.kpraRouteMode,
        'kutil': ctx.config.kpraUtilityUrl,
        'kdir': ctx.config.kpraDirectUrl,
        'kcn': ctx.config.kpraCreditNoteUrl,
      },
      session: tx,
    );
    final mainBranchId = asInt(mainBranch!['id']);

    final isbBranch = await db.queryOne(
      '''
      INSERT INTO branches (
        business_id, code, name, address, city, phone, tax_rate,
        kpra_enabled, kpra_route_mode, kpra_ntn, kpra_pos_id, kpra_api_key
      ) VALUES (
        @bid, 'ISB-F7', 'Viola Cafe F-7 Markaz', 'Jinnah Super, Sector F-7', 'Islamabad',
        '051-2654411', 16.00,
        FALSE, 'simulator', 'K123456', 'ISB001', 'KPRA@123a'
      ) RETURNING id
      ''',
      params: {'bid': bizId},
      session: tx,
    );
    final isbBranchId = asInt(isbBranch!['id']);

    // 3. Registers & Printers (80mm Receipt, 58mm Backup Receipt, Espresso Bar Kitchen, Hot Kitchen)
    await db.execute(
      '''
      INSERT INTO printers (branch_id, name, role, station, paper_width_mm, connection_type, host, port, is_default)
      VALUES
        (@b1, 'Counter Thermal 80mm', 'receipt', 'all', 80, 'simulated', '192.168.1.50', 9100, TRUE),
        (@b1, 'Portable Counter 58mm', 'receipt', 'all', 58, 'simulated', '192.168.1.51', 9100, FALSE),
        (@b1, 'Espresso Bar KDS Printer', 'kitchen', 'espresso_bar', 80, 'simulated', '192.168.1.52', 9100, TRUE),
        (@b1, 'Hot Kitchen Printer', 'kitchen', 'hot_kitchen', 80, 'simulated', '192.168.1.53', 9100, FALSE)
      ''',
      params: {'b1': mainBranchId},
      session: tx,
    );

    await db.execute(
      '''
      INSERT INTO registers (branch_id, code, name, receipt_printer_id)
      VALUES
        (@b1, 'POS-1', 'Front Counter Till 1', 1),
        (@b1, 'POS-2', 'Takeaway Window Till 2', 2),
        (@b2, 'POS-1', 'F-7 Main Till', NULL)
      ''',
      params: {'b1': mainBranchId, 'b2': isbBranchId},
      session: tx,
    );

    // 4. Staff users: this deployment has exactly two active roles, Owner and Manager.
    final staffList = <(String, String, String, String, String, String, String?, int)>[
      ('owner', 'owner@violacafe.pk', 'Owner', '0300-1111001', 'owner', 'owner123', '1111', 0),
      ('manager', 'manager@violacafe.pk', 'Manager', '0300-1111002', 'manager', 'manager123', '2222', 85000),
    ];

    for (final s in staffList) {
      await db.execute(
        '''
        INSERT INTO users (business_id, branch_id, username, email, full_name, phone, role, password_hash, approval_pin_hash, hourly_rate_paisa)
        VALUES (@bid, @brid, @u, @e, @fn, @ph, @r, @pw, @pin, @hr)
        ''',
        params: {
          'bid': bizId,
          'brid': mainBranchId,
          'u': s.$1,
          'e': s.$2,
          'fn': s.$3,
          'ph': s.$4,
          'r': s.$5,
          'pw': sec.hashSecret(s.$6),
          'pin': s.$7 == null ? null : sec.hashSecret(s.$7!),
          'hr': s.$8,
        },
        session: tx,
      );
    }

    // 5. Chart of Accounts (Double-entry)
    final accounts = [
      (AccountingService.accCashInHand, 'Cash in Hand (Till & Safe)', 'asset', 'cash', true),
      (AccountingService.accSafeVault, 'Safe / Vault Cash', 'asset', 'cash', true),
      (AccountingService.accBankMain, 'Meezan Bank Current A/C', 'asset', 'bank', true),
      (AccountingService.accDigitalWallets, 'JazzCash / EasyPaisa Clearing', 'asset', 'bank', true),
      (AccountingService.accSadaPay, 'SadaPay Account', 'asset', 'bank', true),
      (AccountingService.accCardSettlement, 'POS Card Terminal Settlement', 'asset', 'bank', true),
      (AccountingService.accInventory, 'Café Ingredients Inventory', 'asset', 'inventory', true),
      (AccountingService.accAccountsPayable, 'Suppliers Accounts Payable', 'liability', 'payable', true),
      (AccountingService.accSalesTaxPayable, 'KPRA Sales Tax Payable', 'liability', 'tax_payable', true),
      (AccountingService.accLoyaltyLiability, 'Customer Loyalty Points Reserve', 'liability', 'loyalty', true),
      (AccountingService.accOwnerEquity, 'Owner Capital Equity', 'equity', 'equity', true),
      (AccountingService.accSalesRevenue, 'Café Food & Beverage Sales', 'revenue', 'sales', true),
      (AccountingService.accSalesDiscounts, 'Sales Discounts & Promos', 'revenue', 'sales', true),
      (AccountingService.accSalesReturns, 'Sales Returns & Voids', 'revenue', 'sales', true),
      (AccountingService.accCogs, 'Cost of Goods Sold (Recipes)', 'expense', 'cogs', true),
      (AccountingService.accWasteExpense, 'Kitchen Waste & Spoilage', 'expense', 'operating_expense', true),
      (AccountingService.accInventoryVariance, 'Stock Count Variance', 'expense', 'operating_expense', true),
      (AccountingService.accRentExpense, 'Café Rent Expense', 'expense', 'operating_expense', false),
      (AccountingService.accUtilitiesExpense, 'Electricity, Gas & Internet', 'expense', 'operating_expense', false),
      (AccountingService.accStaffSalaries, 'Staff Wages & Salaries', 'expense', 'operating_expense', false),
      (AccountingService.accGeneralExpense, 'Packaging & General Supplies', 'expense', 'operating_expense', false),
    ];
    for (final a in accounts) {
      await db.execute(
        '''
        INSERT INTO accounts (business_id, code, name, account_type, sub_type, is_system)
        VALUES (@bid, @code, @name, @atype, @stype, @sys)
        ''',
        params: {'bid': bizId, 'code': a.$1, 'name': a.$2, 'atype': a.$3, 'stype': a.$4, 'sys': a.$5},
        session: tx,
      );
    }

    // 6. Storage Locations & Ingredients (g, mL, pcs)
    final chiller = await db.queryOne(
      "INSERT INTO storage_locations (branch_id, code, name, is_default) VALUES (@bid, 'CHILLER', 'Main Chiller & Bar Store', TRUE) RETURNING id",
      params: {'bid': mainBranchId},
      session: tx,
    );
    final dryStore = await db.queryOne(
      "INSERT INTO storage_locations (branch_id, code, name, is_default) VALUES (@bid, 'DRY-STORE', 'Back Dry Store', FALSE) RETURNING id",
      params: {'bid': mainBranchId},
      session: tx,
    );
    await db.execute(
      "INSERT INTO storage_locations (branch_id, code, name, is_default) VALUES (@bid, 'MAIN-STORE', 'F-7 Main Store', TRUE)",
      params: {'bid': isbBranchId},
      session: tx,
    );
    final chillerId = asInt(chiller!['id']);
    final dryStoreId = asInt(dryStore!['id']);

    // avg_cost_per_base_paisa: e.g. Milk PKR 240/L = 24000 paisa / 1000 mL = 24.0 paisa/mL
    // Coffee beans PKR 4,500/kg = 450000 paisa / 1000 g = 450.0 paisa/g
    final ingSeed = [
      ('ING-MILK', 'Fresh Full Cream Milk', 'mL', 'L', 5000.0, 24.0, chillerId, 20000.0), // 20 L
      ('ING-BEANS', 'Arabica Espresso Beans', 'g', 'kg', 1500.0, 450.0, chillerId, 8000.0), // 8 kg
      ('ING-TEA', 'Premium Karak Tea Leaves', 'g', 'kg', 500.0, 180.0, dryStoreId, 3000.0), // 3 kg
      ('ING-SUGAR', 'White Refined Sugar', 'g', 'kg', 2000.0, 16.5, dryStoreId, 15000.0), // 15 kg
      ('ING-SYRUP-VAN', 'Vanilla Syrup', 'mL', 'L', 500.0, 220.0, chillerId, 2000.0), // 2 L
      ('ING-CHOC', 'Belgian Chocolate Sauce', 'mL', 'L', 500.0, 280.0, chillerId, 2500.0), // 2.5 L
      ('ING-CHICKEN', 'Grilled Chicken Breast', 'g', 'kg', 2000.0, 140.0, chillerId, 6000.0), // 6 kg
      ('ING-BREAD', 'Artisan Sourdough Slice', 'pcs', 'pcs', 20.0, 4500.0, chillerId, 80.0), // 80 pcs
      ('ING-CROISSANT', 'Butter Croissant Shell', 'pcs', 'pcs', 10.0, 14000.0, chillerId, 30.0), // 30 pcs
      ('ING-CREAM', 'Whipping Cream', 'mL', 'L', 1000.0, 62.0, chillerId, 800.0), // 800 mL (triggers low-stock alert!)
      ('ING-WATER', 'Mineral Water 500mL Bottle', 'pcs', 'pcs', 24.0, 4500.0, chillerId, 48.0),
    ];

    final ingIds = <String, int>{};
    for (final ing in ingSeed) {
      final r = await db.queryOne(
        '''
        INSERT INTO ingredients (business_id, sku, name, base_unit, display_unit, reorder_level_base, avg_cost_per_base_paisa)
        VALUES (@bid, @sku, @name, @bu, @du, @rl, @cost) RETURNING id
        ''',
        params: {
          'bid': bizId,
          'sku': ing.$1,
          'name': ing.$2,
          'bu': ing.$3,
          'du': ing.$4,
          'rl': ing.$5,
          'cost': ing.$6,
        },
        session: tx,
      );
      final iid = asInt(r!['id']);
      ingIds[ing.$1] = iid;
      await db.execute(
        '''
        INSERT INTO stock_balances (branch_id, storage_location_id, ingredient_id, quantity_base)
        VALUES (@bid, @slid, @iid, @qty)
        ''',
        params: {'bid': mainBranchId, 'slid': ing.$7, 'iid': iid, 'qty': ing.$8},
        session: tx,
      );
    }

    // 7. Complete Official Voila Cafe Menu (26 categories, 170 items with printed descriptions,
    //    pizza sizes, modifiers, and Hi-Tea Platter) + Standard Recipes
    final menuSync = await syncOfficialVoilaMenu(db, bizId, session: tx);
    final itemIds = menuSync['item_ids'] as Map<String, int>;
    final variantIds = menuSync['variant_ids'] as Map<String, Map<String, int>>;

    // Standard Recipes (e.g. White Latte Regular = 200 mL milk + 18 g coffee beans)
    Future<void> seedRecipe(int menuItemId, int? variantId, List<(String, double, String)> ings) async {
      final rec = await db.queryOne(
        'INSERT INTO recipes (menu_item_id, variant_id, notes) VALUES (@mid, @vid, \'Standard recipe\') RETURNING id',
        params: {'mid': menuItemId, 'vid': variantId},
        session: tx,
      );
      final rid = asInt(rec!['id']);
      for (final i in ings) {
        await db.execute(
          '''
          INSERT INTO recipe_ingredients (recipe_id, ingredient_id, quantity_entered, unit_entered, quantity_base)
          VALUES (@rid, @iid, @q, @u, @q)
          ''',
          params: {'rid': rid, 'iid': ingIds[i.$1]!, 'q': i.$2, 'u': i.$3},
          session: tx,
        );
      }
    }

    final latteId = itemIds['COF-LATTE']!;
    final latteRegVarId = variantIds['COF-LATTE']?['Regular'];
    await seedRecipe(latteId, latteRegVarId, [('ING-MILK', 200, 'mL'), ('ING-BEANS', 18, 'g')]);
    await seedRecipe(itemIds['COF-CAP']!, null, [('ING-MILK', 150, 'mL'), ('ING-BEANS', 18, 'g')]);
    await seedRecipe(itemIds['COF-MOCHA']!, null, [('ING-MILK', 200, 'mL'), ('ING-BEANS', 18, 'g'), ('ING-CHOC', 30, 'mL')]);
    await seedRecipe(itemIds['CHAI-KARAK']!, null, [('ING-MILK', 180, 'mL'), ('ING-TEA', 10, 'g'), ('ING-SUGAR', 15, 'g')]);
    await seedRecipe(itemIds['DRK-WATER']!, null, [('ING-WATER', 1, 'pcs')]);
    await seedRecipe(itemIds['KIT-PANINI']!, null, [('ING-CHICKEN', 150, 'g'), ('ING-BREAD', 2, 'pcs')]);
    await seedRecipe(itemIds['BAK-CROIS']!, null, [('ING-CROISSANT', 1, 'pcs')]);

    // Promotions
    await db.execute(
      '''
      INSERT INTO promotions (business_id, code, name, discount_type, discount_value, min_order_paisa)
      VALUES
        (@b, 'VIOLA10', '10% Welcome Discount', 'percent', 1000, 50000),
        (@b, 'CHAI50', 'PKR 50 Off Chai Hour', 'fixed_paisa', 5000, 25000)
      ''',
      params: {'b': bizId},
      session: tx,
    );

    // 8. Dining Tables (10 tables across Main Hall & Courtyard)
    for (var i = 1; i <= 10; i++) {
      final area = i <= 6 ? 'Main Hall' : 'Courtyard';
      final cap = (i == 5 || i == 10) ? 6 : (i % 2 == 0 ? 4 : 2);
      await db.execute(
        'INSERT INTO dining_tables (branch_id, table_number, floor_area, capacity) VALUES (@bid, @tn, @fa, @cap)',
        params: {'bid': mainBranchId, 'tn': 'T$i', 'fa': area, 'cap': cap},
        session: tx,
      );
    }

    // 9. Suppliers
    await db.execute(
      '''
      INSERT INTO suppliers (business_id, code, name, contact_person, phone, email, address, ntn, payment_terms_days, opening_balance_paisa)
      VALUES
        (@b, 'SUP-DAIRY', 'Khyber Fresh Dairy Farms', 'Tariq Mahmood', '0300-5551101', 'orders@khyberdairy.pk', 'Ring Road, Peshawar', 'N-441122', 15, 2500000),
        (@b, 'SUP-ROAST', 'Islamabad Artisan Roasters', 'Zainab Ali', '0321-5552202', 'beans@isbroasters.pk', 'I-9 Industrial Area, Islamabad', 'N-778899', 30, 4000000),
        (@b, 'SUP-BAKERY', 'Peshawar Fine Foods & Pantry', 'Rashid Khan', '0333-5553303', 'supply@finefoods.pk', 'Hayatabad Phase 3, Peshawar', 'N-334455', 15, 0)
      ''',
      params: {'b': bizId},
      session: tx,
    );

    // 10. Sample Loyalty Customers
    await db.execute(
      '''
      INSERT INTO customers (business_id, full_name, phone, email, loyalty_points, total_visits, total_spent_paisa)
      VALUES
        (@b, 'Hina Shah', '0300-9876543', 'hina.shah@example.pk', 120, 6, 1450000),
        (@b, 'Omar Farooq', '0321-8765432', 'omar.f@example.pk', 45, 3, 620000),
        (@b, 'Saad Khattak', '0333-7654321', 'saad.k@example.pk', 200, 11, 2890000)
      ''',
      params: {'b': bizId},
      session: tx,
    );
  });

  stdout.writeln('Seeded Viola Cafe database successfully!');
  if (writeTemplates) _writeTemplates(ctx, templatesDir);
}

void _writeTemplates(AppContext ctx, String? templatesDir) {
  final dir = Directory(templatesDir ?? '../templates');
  if (!dir.existsSync()) dir.createSync(recursive: true);
  for (final t in ['menu', 'recipes', 'supplier_invoice', 'opening_stock', 'opening_supplier_balances']) {
    final bytes = ctx.excel.generateTemplate(t);
    File('${dir.path}/viola_cafe_${t}_template.xlsx').writeAsBytesSync(bytes);
  }
  stdout.writeln('Generated Excel templates in ${dir.path}');
}

Future<void> main(List<String> args) async {
  final config = AppConfig.fromEnv();
  final db = await Database.connect(config);
  try {
    final migrationsDir = Directory('migrations').existsSync()
        ? 'migrations'
        : (Directory('backend/migrations').existsSync() ? 'backend/migrations' : 'migrations');
    await db.runMigrations(migrationsDir);
    final ctx = AppContext.create(config, db);
    final templatesDir = Directory('../templates').existsSync()
        ? '../templates'
        : (Directory('templates').existsSync() ? 'templates' : null);
    await seedDatabase(
      ctx,
      templatesDir: templatesDir,
      writeTemplates: templatesDir != null,
    );
  } finally {
    await db.close();
  }
}
