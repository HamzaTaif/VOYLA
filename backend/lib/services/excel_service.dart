import 'dart:typed_data';
import 'package:excel/excel.dart';
import 'package:viola_shared/viola_shared.dart';
import '../auth/security.dart';
import '../db/database.dart';
import 'inventory_service.dart';
import 'supplier_service.dart';

class ExcelService {
  final Database db;
  final InventoryService inventory;
  final SupplierService suppliers;

  ExcelService(this.db, this.inventory, this.suppliers);

  static String _cellStr(Data? cell) {
    if (cell == null || cell.value == null) return '';
    return cell.value.toString().trim();
  }

  /// Generates downloadable `.xlsx` templates with realistic Pakistani café sample rows.
  Uint8List generateTemplate(String templateType) {
    final excel = Excel.createExcel();
    final sheetName = excel.getDefaultSheet()!;
    final sheet = excel[sheetName];

    void addRow(List<dynamic> values) {
      sheet.appendRow(values.map<CellValue>((v) {
        if (v is int) return IntCellValue(v);
        if (v is double) return DoubleCellValue(v);
        return TextCellValue(v.toString());
      }).toList());
    }

    switch (templateType) {
      case 'supplier_invoice':
        addRow([
          'supplier_code',
          'invoice_number',
          'invoice_date',
          'ingredient_sku',
          'quantity',
          'unit',
          'unit_price_pkr',
          'notes',
        ]);
        addRow(['SUP-DAIRY', 'INV-2026-1001', '2026-12-07', 'ING-MILK', 20, 'L', 240, 'Fresh full cream milk']);
        addRow(['SUP-DAIRY', 'INV-2026-1001', '2026-12-07', 'ING-CREAM', 5, 'L', 620, 'Whipping cream']);
        break;

      case 'recipes':
        addRow([
          'menu_item_sku',
          'variant_name',
          'ingredient_sku',
          'quantity',
          'unit',
          'notes',
        ]);
        addRow(['COF-LATTE', 'Regular', 'ING-BEANS', 18, 'g', 'Double espresso shot']);
        addRow(['COF-LATTE', 'Regular', 'ING-MILK', 200, 'mL', 'Steamed fresh milk']);
        addRow(['COF-LATTE', 'Large', 'ING-BEANS', 24, 'g', 'Triple shot']);
        addRow(['COF-LATTE', 'Large', 'ING-MILK', 280, 'mL', 'Steamed fresh milk']);
        addRow(['COF-CAP', '', 'ING-BEANS', 18, 'g', 'Espresso base']);
        addRow(['COF-CAP', '', 'ING-MILK', 150, 'mL', 'Microfoam milk']);
        break;

      case 'menu':
        addRow([
          'category',
          'sku',
          'name',
          'base_price_pkr',
          'kitchen_station',
          'variants',
          'description',
        ]);
        addRow(['Espresso & Coffee', 'COF-SPANISH', 'Spanish Latte', 680, 'espresso_bar', 'Regular:0|Large:150', 'Espresso with condensed milk']);
        addRow(['Bakery & Desserts', 'BAK-BROWNIE', 'Fudge Brownie', 420, 'bakery', '', 'Warm chocolate brownie']);
        break;

      case 'opening_stock':
        addRow([
          'storage_location_code',
          'ingredient_sku',
          'quantity',
          'unit',
          'unit_cost_pkr',
        ]);
        addRow(['CHILLER', 'ING-MILK', 50, 'L', 240]);
        addRow(['DRY-STORE', 'ING-BEANS', 12, 'kg', 4200]);
        addRow(['DRY-STORE', 'ING-SUGAR', 25, 'kg', 165]);
        break;

      case 'opening_supplier_balances':
        addRow([
          'supplier_code',
          'supplier_name',
          'phone',
          'payment_terms_days',
          'opening_balance_pkr',
        ]);
        addRow(['SUP-DAIRY', 'Khyber Fresh Dairy', '0300-5551101', 15, 45000]);
        addRow(['SUP-ROAST', 'Islamabad Artisan Roasters', '0321-5552202', 30, 82500]);
        break;

      default:
        throw ApiException(400, 'Unknown Excel template type: $templateType');
    }

    final bytes = excel.encode();
    if (bytes == null) throw const ApiException(500, 'Failed to encode Excel template.');
    return Uint8List.fromList(bytes);
  }

  /// Previews a Supplier Invoice Excel file with optional custom [columnMap]
  /// (so staff can map columns from any supplier's own spreadsheet!).
  /// Flags missing/invalid fields, unknown SKUs, invalid units, AND duplicate invoices!
  Future<Map<String, dynamic>> previewSupplierInvoiceExcel({
    required Uint8List bytes,
    Map<String, String>? columnMap,
    int? defaultSupplierId,
  }) async {
    final excel = Excel.decodeBytes(bytes);
    final sheetName = excel.tables.keys.first;
    final sheet = excel.tables[sheetName]!;
    if (sheet.maxRows < 2) {
      throw const ApiException(400, 'Spreadsheet must include a header row and at least one data row.');
    }

    final rawHeaders = sheet.rows.first.map((c) => _cellStr(c)).toList();
    final headerIndex = <String, int>{};
    for (var i = 0; i < rawHeaders.length; i++) {
      if (rawHeaders[i].isNotEmpty) {
        headerIndex[rawHeaders[i].toLowerCase()] = i;
      }
    }

    // Resolve logical field -> column index using columnMap or canonical/alias headers
    int? colFor(String logical, List<String> fallbacks) {
      final mapped = columnMap?[logical];
      if (mapped != null && mapped.trim().isNotEmpty) {
        final idx = headerIndex[mapped.trim().toLowerCase()];
        if (idx != null) return idx;
      }
      for (final f in [logical, ...fallbacks]) {
        final idx = headerIndex[f.toLowerCase()];
        if (idx != null) return idx;
      }
      return null;
    }

    final idxSup = colFor('supplier_code', ['supplier', 'vendor', 'vendor_code']);
    final idxInvNo = colFor('invoice_number', ['invoice_no', 'bill_no', 'bill #', 'inv_no']);
    final idxInvDate = colFor('invoice_date', ['date', 'bill_date']);
    final idxIng = colFor('ingredient_sku', ['ingredient', 'item_sku', 'item', 'sku', 'product']);
    final idxQty = colFor('quantity', ['qty', 'amount_qty']);
    final idxUnit = colFor('unit', ['uom', 'units']);
    final idxPrice = colFor('unit_price_pkr', ['unit_price', 'rate', 'price', 'rate_pkr']);
    final idxNotes = colFor('notes', ['remarks', 'memo']);

    // Load lookup maps
    final supRows = await db.queryMaps('SELECT id, code, name FROM suppliers');
    final supByCode = {for (final s in supRows) (s['code'] as String).toLowerCase(): s};
    final supByName = {for (final s in supRows) (s['name'] as String).toLowerCase(): s};
    final supById = {for (final s in supRows) asInt(s['id']): s};

    final ingRows = await db.queryMaps('SELECT id, sku, name, base_unit FROM ingredients');
    final ingBySku = {for (final i in ingRows) (i['sku'] as String).toLowerCase(): i};
    final ingByName = {for (final i in ingRows) (i['name'] as String).toLowerCase(): i};

    final existingInvoices = await db.queryMaps('SELECT supplier_id, LOWER(invoice_number) AS inv_l, voucher_number FROM supplier_invoices');
    final existingSet = <String, String>{
      for (final e in existingInvoices) '${e['supplier_id']}::${e['inv_l']}': e['voucher_number'] as String,
    };

    final previewRows = <Map<String, dynamic>>[];
    final errors = <Map<String, dynamic>>[];
    final groupedInvoices = <String, Map<String, dynamic>>{};

    for (var r = 1; r < sheet.rows.length; r++) {
      final row = sheet.rows[r];
      final rowNum = r + 1; // 1-indexed Excel row number
      String val(int? idx) => (idx == null || idx >= row.length) ? '' : _cellStr(row[idx]);

      // Skip completely blank lines
      if (row.every((c) => _cellStr(c).isEmpty)) continue;

      final supStr = val(idxSup);
      final invNo = val(idxInvNo);
      final invDate = val(idxInvDate).isEmpty ? PktTime.formatDate(DateTime.now()) : val(idxInvDate);
      final ingStr = val(idxIng);
      final qtyStr = val(idxQty);
      final unitStr = val(idxUnit);
      final priceStr = val(idxPrice);
      final notesStr = val(idxNotes);

      final rowErrors = <String>[];

      Map<String, dynamic>? sup = supByCode[supStr.toLowerCase()] ?? supByName[supStr.toLowerCase()];
      if (sup == null && defaultSupplierId != null) {
        sup = supById[defaultSupplierId];
      }
      if (sup == null) {
        rowErrors.add('Unknown supplier "$supStr"');
      }

      if (invNo.isEmpty) {
        rowErrors.add('Missing invoice number');
      }

      final ing = ingBySku[ingStr.toLowerCase()] ?? ingByName[ingStr.toLowerCase()];
      if (ing == null) {
        rowErrors.add('Unknown ingredient "$ingStr"');
      }

      final qty = double.tryParse(qtyStr.replaceAll(',', ''));
      if (qty == null || qty <= 0) {
        rowErrors.add('Invalid quantity "$qtyStr"');
      }

      final unitSpec = UnitConverter.tryParse(unitStr);
      if (unitSpec == null) {
        rowErrors.add('Invalid unit "$unitStr". Supported: ${UnitConverter.supportedUnits.join(', ')}');
      } else if (ing != null) {
        final baseSpec = UnitConverter.parse(ing['base_unit'] as String);
        if (unitSpec.category != baseSpec.category) {
          rowErrors.add('Incompatible unit "$unitStr" for ${ing['name']} (base unit: ${ing['base_unit']})');
        }
      }

      int? unitPricePaisa;
      try {
        unitPricePaisa = Money.parse(priceStr).paisa;
        if (unitPricePaisa < 0) rowErrors.add('Unit price cannot be negative');
      } catch (_) {
        rowErrors.add('Invalid unit price "$priceStr"');
      }

      // Duplicate invoice check!
      var isDuplicate = false;
      if (sup != null && invNo.isNotEmpty) {
        final dupKey = '${sup['id']}::${invNo.toLowerCase()}';
        if (existingSet.containsKey(dupKey)) {
          isDuplicate = true;
          rowErrors.add('Duplicate invoice "$invNo" already posted as ${existingSet[dupKey]}');
        }
      }

      if (rowErrors.isNotEmpty) {
        errors.add({'row': rowNum, 'errors': rowErrors});
      }

      final lineTotalPaisa = (qty != null && unitPricePaisa != null) ? (qty * unitPricePaisa).round() : 0;
      previewRows.add({
        'row': rowNum,
        'supplier_id': sup?['id'],
        'supplier_name': sup?['name'] ?? supStr,
        'invoice_number': invNo,
        'invoice_date': invDate,
        'ingredient_id': ing?['id'],
        'ingredient_name': ing?['name'] ?? ingStr,
        'quantity': qty,
        'unit': unitSpec?.canonicalCode ?? unitStr,
        'unit_price_paisa': unitPricePaisa ?? 0,
        'line_total_paisa': lineTotalPaisa,
        'notes': notesStr,
        'is_duplicate': isDuplicate,
        'errors': rowErrors,
      });

      if (rowErrors.isEmpty && sup != null && ing != null && qty != null && unitPricePaisa != null) {
        final s = sup;
        final gkey = '${s['id']}::${invNo.toLowerCase()}';
        groupedInvoices.putIfAbsent(
          gkey,
          () => {
            'supplier_id': asInt(s['id']),
            'supplier_name': s['name'],
            'invoice_number': invNo,
            'invoice_date': invDate,
            'notes': notesStr,
            'lines': <Map<String, dynamic>>[],
            'total_paisa': 0,
          },
        );
        (groupedInvoices[gkey]!['lines'] as List<Map<String, dynamic>>).add({
          'ingredient_id': asInt(ing['id']),
          'quantity': qty,
          'unit': unitSpec!.canonicalCode,
          'unit_price_paisa': unitPricePaisa,
          'line_total_paisa': lineTotalPaisa,
        });
        groupedInvoices[gkey]!['total_paisa'] =
            asInt(groupedInvoices[gkey]!['total_paisa']) + lineTotalPaisa;
      }
    }

    return {
      'detected_headers': rawHeaders,
      'total_rows': previewRows.length,
      'valid_invoices_count': groupedInvoices.length,
      'error_count': errors.length,
      'has_duplicates': previewRows.any((r) => r['is_duplicate'] == true),
      'errors': errors,
      'rows': previewRows,
      'invoices_to_post': groupedInvoices.values.toList(),
    };
  }

  /// Confirms and posts a previewed supplier invoice Excel upload.
  /// Refuses to post duplicates or files with validation errors unless valid invoices are explicitly selected.
  Future<Map<String, dynamic>> commitSupplierInvoiceExcel({
    required Uint8List bytes,
    required int branchId,
    int? storageLocationId,
    int? defaultSupplierId,
    Map<String, String>? columnMap,
    bool receiveStockNow = false,
    required AuthUser actor,
  }) async {
    final preview = await previewSupplierInvoiceExcel(
      bytes: bytes,
      columnMap: columnMap,
      defaultSupplierId: defaultSupplierId,
    );
    if (asInt(preview['error_count']) > 0) {
      final isDupOnly = preview['has_duplicates'] == true;
      throw ApiException(
        isDupOnly ? 409 : 400,
        isDupOnly
            ? 'Import blocked: duplicate supplier invoice detected. No duplicate was created.'
            : 'Import blocked: fix ${preview['error_count']} row error(s) before confirming.',
        details: {'errors': preview['errors']},
      );
    }

    final posted = <Map<String, dynamic>>[];
    for (final inv in (preview['invoices_to_post'] as List<dynamic>).cast<Map<String, dynamic>>()) {
      final voucher = await suppliers.postSupplierInvoice(
        branchId: branchId,
        supplierId: asInt(inv['supplier_id']),
        storageLocationId: storageLocationId,
        invoiceNumber: inv['invoice_number'] as String,
        invoiceDate: inv['invoice_date'] as String,
        receiveStockNow: receiveStockNow,
        notes: inv['notes'] as String? ?? 'Imported from Excel',
        lines: (inv['lines'] as List<dynamic>).cast<Map<String, dynamic>>(),
        actor: actor,
      );
      posted.add(voucher);
    }
    return {
      'posted_count': posted.length,
      'vouchers': posted,
    };
  }

  /// Previews a bulk Recipe Excel file supporting many ingredients per menu item & many recipes per file.
  /// Identifies exact 1-indexed spreadsheet row errors (e.g. invalid unit, unknown item/ingredient, qty <= 0).
  Future<Map<String, dynamic>> previewRecipesExcel(Uint8List bytes) async {
    final excel = Excel.decodeBytes(bytes);
    final sheetName = excel.tables.keys.first;
    final sheet = excel.tables[sheetName]!;
    if (sheet.maxRows < 2) {
      throw const ApiException(400, 'Recipe Excel file must include headers and at least one row.');
    }

    final rawHeaders = sheet.rows.first.map((c) => _cellStr(c).toLowerCase()).toList();
    int? col(List<String> names) {
      for (final n in names) {
        final idx = rawHeaders.indexOf(n);
        if (idx >= 0) return idx;
      }
      return null;
    }

    final idxItem = col(['menu_item_sku', 'menu_item', 'item_sku', 'item', 'product']);
    final idxVar = col(['variant_name', 'variant', 'size']);
    final idxIng = col(['ingredient_sku', 'ingredient', 'raw_material']);
    final idxQty = col(['quantity', 'qty', 'amount']);
    final idxUnit = col(['unit', 'uom']);
    final idxNotes = col(['notes', 'remarks']);

    final menuRows = await db.queryMaps('SELECT id, sku, name FROM menu_items');
    final menuBySku = {for (final m in menuRows) (m['sku'] as String).toLowerCase(): m};
    final menuByName = {for (final m in menuRows) (m['name'] as String).toLowerCase(): m};

    final varRows = await db.queryMaps('SELECT id, menu_item_id, name FROM menu_variants');
    final varMap = <String, Map<String, dynamic>>{
      for (final v in varRows) '${v['menu_item_id']}::${(v['name'] as String).toLowerCase()}': v,
    };

    final ingRows = await db.queryMaps('SELECT id, sku, name, base_unit FROM ingredients');
    final ingBySku = {for (final i in ingRows) (i['sku'] as String).toLowerCase(): i};
    final ingByName = {for (final i in ingRows) (i['name'] as String).toLowerCase(): i};

    final rows = <Map<String, dynamic>>[];
    final errors = <Map<String, dynamic>>[];
    final grouped = <String, Map<String, dynamic>>{};

    for (var r = 1; r < sheet.rows.length; r++) {
      final row = sheet.rows[r];
      final rowNum = r + 1;
      if (row.every((c) => _cellStr(c).isEmpty)) continue;

      String val(int? idx) => (idx == null || idx >= row.length) ? '' : _cellStr(row[idx]);
      final itemStr = val(idxItem);
      final varStr = val(idxVar);
      final ingStr = val(idxIng);
      final qtyStr = val(idxQty);
      final unitStr = val(idxUnit);
      final notesStr = val(idxNotes);

      final rowErrors = <String>[];
      final menu = menuBySku[itemStr.toLowerCase()] ?? menuByName[itemStr.toLowerCase()];
      if (menu == null) {
        rowErrors.add('Menu item "$itemStr" not found');
      }

      Map<String, dynamic>? variant;
      if (menu != null && varStr.isNotEmpty) {
        variant = varMap['${menu['id']}::${varStr.toLowerCase()}'];
        if (variant == null) {
          rowErrors.add('Variant "$varStr" not found for "${menu['name']}"');
        }
      }

      final ing = ingBySku[ingStr.toLowerCase()] ?? ingByName[ingStr.toLowerCase()];
      if (ing == null) {
        rowErrors.add('Ingredient "$ingStr" not found');
      }

      final qty = double.tryParse(qtyStr.replaceAll(',', ''));
      if (qty == null || qty <= 0) {
        rowErrors.add('Invalid quantity "$qtyStr" (must be > 0)');
      }

      final unitSpec = UnitConverter.tryParse(unitStr);
      if (unitSpec == null) {
        rowErrors.add('Invalid unit "$unitStr". Supported units: ${UnitConverter.supportedUnits.join(', ')}');
      } else if (ing != null) {
        final baseSpec = UnitConverter.parse(ing['base_unit'] as String);
        if (unitSpec.category != baseSpec.category) {
          rowErrors.add(
            'Unit "$unitStr" (${unitSpec.category.name}) incompatible with ingredient "${ing['name']}" (${ing['base_unit']})',
          );
        }
      }

      if (rowErrors.isNotEmpty) {
        errors.add({'row': rowNum, 'errors': rowErrors});
      }

      rows.add({
        'row': rowNum,
        'menu_item_id': menu?['id'],
        'menu_item_name': menu?['name'] ?? itemStr,
        'variant_id': variant?['id'],
        'variant_name': variant?['name'] ?? varStr,
        'ingredient_id': ing?['id'],
        'ingredient_name': ing?['name'] ?? ingStr,
        'quantity': qty,
        'unit': unitSpec?.canonicalCode ?? unitStr,
        'notes': notesStr,
        'errors': rowErrors,
      });

      if (rowErrors.isEmpty && menu != null && ing != null && qty != null && unitSpec != null) {
        final rkey = '${menu['id']}::${variant?['id'] ?? 0}';
        grouped.putIfAbsent(
          rkey,
          () => {
            'menu_item_id': asInt(menu['id']),
            'menu_item_name': menu['name'],
            'variant_id': variant == null ? null : asInt(variant['id']),
            'variant_name': variant?['name'] ?? '',
            'notes': notesStr,
            'ingredients': <Map<String, dynamic>>[],
          },
        );
        (grouped[rkey]!['ingredients'] as List<Map<String, dynamic>>).add({
          'ingredient_id': asInt(ing['id']),
          'ingredient_name': ing['name'],
          'quantity': qty,
          'unit': unitSpec.canonicalCode,
        });
      }
    }

    return {
      'total_rows': rows.length,
      'recipes_count': grouped.length,
      'error_count': errors.length,
      'errors': errors,
      'rows': rows,
      'recipes_preview': grouped.values.toList(),
    };
  }

  Future<Map<String, dynamic>> commitRecipesExcel({
    required Uint8List bytes,
    required AuthUser actor,
  }) async {
    final preview = await previewRecipesExcel(bytes);
    if (asInt(preview['error_count']) > 0) {
      throw ApiException(
        400,
        'Recipe import failed validation on ${preview['error_count']} row(s).',
        details: {'errors': preview['errors']},
      );
    }

    final saved = <Map<String, dynamic>>[];
    await db.runTx((tx) async {
      for (final rec in (preview['recipes_preview'] as List<dynamic>).cast<Map<String, dynamic>>()) {
        final s = await inventory.saveRecipe(
          menuItemId: asInt(rec['menu_item_id']),
          variantId: rec['variant_id'] == null ? null : asInt(rec['variant_id']),
          ingredients: (rec['ingredients'] as List<dynamic>).cast<Map<String, dynamic>>(),
          notes: rec['notes'] as String? ?? 'Imported from Excel',
          session: tx,
        );
        saved.add(s);
      }
    });
    return {
      'saved_recipes_count': saved.length,
      'recipes': saved,
    };
  }

  /// Exports Date × Hour hourly sales report to `.xlsx` preserving separate rows for every (business_date, hour)!
  Uint8List exportHourlySalesExcel(Map<String, dynamic> hourlyReport) {
    final excel = Excel.createExcel();
    final sheet = excel[excel.getDefaultSheet()!];

    void addRow(List<dynamic> values) {
      sheet.appendRow(values.map<CellValue>((v) {
        if (v is int) return IntCellValue(v);
        if (v is double) return DoubleCellValue(v);
        return TextCellValue(v.toString());
      }).toList());
    }

    addRow([
      'Business Date (PKT)',
      'Hour',
      'Hour Window',
      'Bills',
      'Net Sales (PKR, excl. tax)',
      'Discount (PKR)',
      'Tax (PKR)',
      'Total incl. tax before refunds (PKR)',
    ]);

    final rows = (hourlyReport['rows'] as List<dynamic>).cast<Map<String, dynamic>>();
    for (final r in rows) {
      addRow([
        r['business_date'].toString(),
        asInt(r['hour']),
        PktTime.formatHourRange(asInt(r['hour'])),
        asInt(r['order_count']),
        Money(asInt(r['net_sales_paisa'])).pkr,
        Money(asInt(r['discount_paisa'])).pkr,
        Money(asInt(r['tax_paisa'])).pkr,
        Money(asInt(r['total_sales_paisa'])).pkr,
      ]);
    }

    final bytes = excel.encode();
    return Uint8List.fromList(bytes!);
  }

  /// Exports Auto P&L (Profit & Loss) statement to `.xlsx`.
  Uint8List exportProfitAndLossExcel(Map<String, dynamic> pnl) {
    final excel = Excel.createExcel();
    final sheet = excel[excel.getDefaultSheet()!];

    void addRow(List<dynamic> values) {
      sheet.appendRow(values.map<CellValue>((v) {
        if (v is int) return IntCellValue(v);
        if (v is double) return DoubleCellValue(v);
        return TextCellValue(v.toString());
      }).toList());
    }

    addRow(['Viola Cafe — Auto Profit & Loss (P&L) Statement']);
    addRow(['Period', '${pnl['from_date'] ?? 'All time'} to ${pnl['to_date'] ?? 'Today'}']);
    addRow(['Auto-Posted Journal Entries', asInt(pnl['auto_posted_entries_count'])]);
    addRow(['Books Balanced', pnl['books_balanced'] == true ? 'YES' : 'NO']);
    addRow([]);
    addRow(['Section', 'Account Code', 'Account Name', 'Amount (PKR)']);

    for (final r in (pnl['revenue_rows'] as List? ?? []).cast<Map<String, dynamic>>()) {
      addRow(['Revenue', r['code'], r['name'], Money(asInt(r['amount_paisa'])).pkr]);
    }
    addRow(['TOTAL', '', 'Total Net Revenue', Money(asInt(pnl['total_revenue_paisa'])).pkr]);
    addRow([]);

    for (final r in (pnl['cogs_rows'] as List? ?? []).cast<Map<String, dynamic>>()) {
      addRow(['COGS', r['code'], r['name'], Money(asInt(r['amount_paisa'])).pkr]);
    }
    addRow(['TOTAL', '', 'Total Cost of Goods Sold (COGS)', Money(asInt(pnl['total_cogs_paisa'])).pkr]);
    addRow(['SUMMARY', '', 'Gross Profit', Money(asInt(pnl['gross_profit_paisa'])).pkr]);
    addRow(['SUMMARY', '', 'Gross Margin %', '${pnl['gross_margin_percent'] ?? 0}%']);
    addRow(['SUMMARY', '', 'Food Cost %', '${pnl['food_cost_percent'] ?? 0}%']);
    addRow([]);

    for (final r in (pnl['expense_rows'] as List? ?? []).cast<Map<String, dynamic>>()) {
      addRow(['Operating Expense', r['code'], r['name'], Money(asInt(r['amount_paisa'])).pkr]);
    }
    addRow(['TOTAL', '', 'Total Operating Expenses', Money(asInt(pnl['total_operating_expenses_paisa'])).pkr]);
    addRow([]);
    addRow(['NET RESULT', '', 'Net Profit (Munafa)', Money(asInt(pnl['net_profit_paisa'])).pkr]);
    addRow(['NET RESULT', '', 'Net Margin %', '${pnl['net_margin_percent'] ?? 0}%']);

    return Uint8List.fromList(excel.encode()!);
  }

  /// Exports Auto SJL / Auto CJL / Auto GL Ledger to `.xlsx`.
  Uint8List exportAutoLedgerExcel(Map<String, dynamic> ledger) {
    final excel = Excel.createExcel();
    final sheet = excel[excel.getDefaultSheet()!];

    void addRow(List<dynamic> values) {
      sheet.appendRow(values.map<CellValue>((v) {
        if (v is int) return IntCellValue(v);
        if (v is double) return DoubleCellValue(v);
        return TextCellValue(v.toString());
      }).toList());
    }

    addRow([ledger['title']?.toString() ?? 'Auto Ledger']);
    addRow(['Period', '${ledger['from_date'] ?? 'All time'} to ${ledger['to_date'] ?? 'Today'}']);
    addRow(['Opening Balance (PKR)', Money(asInt(ledger['opening_balance_paisa'])).pkr]);
    addRow(['Total Debit (PKR)', Money(asInt(ledger['total_debit_paisa'])).pkr]);
    addRow(['Total Credit (PKR)', Money(asInt(ledger['total_credit_paisa'])).pkr]);
    addRow(['Closing Balance (PKR)', Money(asInt(ledger['closing_balance_paisa'])).pkr]);
    addRow([]);
    addRow(['Date', 'Voucher #', 'Type', 'Account Code', 'Account Name', 'Description', 'Debit (PKR)', 'Credit (PKR)', 'Running Balance (PKR)']);

    for (final e in (ledger['entries'] as List? ?? []).cast<Map<String, dynamic>>()) {
      addRow([
        e['entry_date'] ?? '',
        e['voucher_number'] ?? '',
        e['voucher_type'] ?? '',
        e['account_code'] ?? '',
        e['account_name'] ?? '',
        (e['line_description'] ?? e['entry_description'] ?? '').toString(),
        Money(asInt(e['debit_paisa'])).pkr,
        Money(asInt(e['credit_paisa'])).pkr,
        Money(asInt(e['running_balance_paisa'])).pkr,
      ]);
    }

    return Uint8List.fromList(excel.encode()!);
  }

  /// Exports Reconciled Item-Wise & Summary-Wise Sales (with optional Period Comparison) to `.xlsx`.
  Uint8List exportItemWiseSalesExcel(Map<String, dynamic> report) {
    final excel = Excel.createExcel();
    final sheet = excel[excel.getDefaultSheet()!];

    void addRow(List<dynamic> values) {
      sheet.appendRow(values.map<CellValue>((v) {
        if (v is int) return IntCellValue(v);
        if (v is double) return DoubleCellValue(v);
        return TextCellValue(v.toString());
      }).toList());
    }

    final sm = (report['summary'] as Map<String, dynamic>? ?? const {});
    final rec = (report['reconciliation'] as Map<String, dynamic>? ?? const {});
    final cmp = report['comparison'] as Map<String, dynamic>?;
    final hasCmp = cmp != null;

    addRow(['Viola Cafe — Item-Wise & Summary-Wise Sales Report']);
    addRow(['Period', '${report['from_date']} to ${report['to_date']}']);
    if (hasCmp) {
      addRow(['Compared Against', '${cmp['compare_from']} to ${cmp['compare_to']}']);
    }
    addRow(['Reconciled (Item-Wise == Summary)', rec['is_exact_match'] == true ? 'EXACT MATCH (PKR 0 diff)' : 'CHECK']);
    addRow([]);

    addRow(['SUMMARY TOTALS', 'Amount / Count']);
    addRow(['Bills', asInt(sm['order_count'])]);
    addRow(['Total Items Sold (Net Qty)', asInt(sm['total_items_sold'])]);
    addRow(['Menu Value (Gross)', Money(asInt(sm['gross_subtotal_paisa'])).pkr]);
    addRow(['Discounts', Money(asInt(sm['total_discount_paisa'])).pkr]);
    addRow(['Refunds (Pre-Tax)', Money(asInt(sm['refund_pre_tax_paisa'])).pkr]);
    addRow(['Net Sales (Excl. Tax)', Money(asInt(sm['net_sales_paisa'])).pkr]);
    addRow(['Sales Tax (Net)', Money(asInt(sm['net_tax_paisa'])).pkr]);
    addRow(['Total Collected', Money(asInt(sm['total_collected_paisa'])).pkr]);
    addRow([]);

    addRow([
      'Category',
      'Item',
      'Unit Price (PKR)',
      'Qty Sold',
      'Refunded Qty',
      'Net Qty',
      'Gross Value (PKR)',
      'Discount (PKR)',
      'Refund (PKR)',
      'Net Sales (PKR)',
      'Est. COGS (PKR)',
      'Gross Profit (PKR)',
      'Share %',
      if (hasCmp) ...[
        'Prev Qty',
        'Qty Change',
        'Prev Net Sales (PKR)',
        'Sales Change (PKR)',
        'Change %',
      ],
    ]);

    for (final it in (report['items'] as List? ?? []).cast<Map<String, dynamic>>()) {
      addRow([
        it['category_name'] ?? '',
        it['display_name'] ?? it['item_name'] ?? '',
        Money(asInt(it['unit_price_paisa'])).pkr,
        asInt(it['gross_quantity']),
        asInt(it['refunded_quantity']),
        asInt(it['net_quantity']),
        Money(asInt(it['gross_sales_paisa'])).pkr,
        Money(asInt(it['discount_paisa'])).pkr,
        Money(asInt(it['refund_paisa'])).pkr,
        Money(asInt(it['net_sales_paisa'])).pkr,
        Money(asInt(it['estimated_cogs_paisa'])).pkr,
        Money(asInt(it['gross_profit_paisa'])).pkr,
        asDouble(it['share_percent']),
        if (hasCmp) ...[
          asInt(it['prev_net_quantity']),
          asInt(it['qty_delta']),
          Money(asInt(it['prev_net_sales_paisa'])).pkr,
          Money(asInt(it['net_delta_paisa'])).pkr,
          asDouble(it['net_delta_percent']),
        ],
      ]);
    }

    return Uint8List.fromList(excel.encode()!);
  }
}
