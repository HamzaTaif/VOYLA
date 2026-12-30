import 'package:viola_shared/viola_shared.dart';
import '../db/database.dart';
import 'inventory_service.dart';

class ReportService {
  final Database db;
  final InventoryService inventory;

  ReportService(this.db, this.inventory);

  // ---------------------------------------------------------------------------
  // ONE definition of sales, used by every card, chart, table and export.
  //
  //   Bills            paid bills that were not fully refunded (voided bills never count)
  //   Net sales        menu value - discounts - refunds, EXCLUDING sales tax
  //                    = SUM(subtotal - discount) - SUM(refund before tax)
  //   Sales tax (net)  tax charged - tax refunded (owed to KPRA, not income)
  //   Total collected  net sales + net sales tax (what went through the till)
  //   Average bill     net sales / bills
  //
  // Refunds are deducted on the business date of the ORIGINAL sale, so a day's
  // figure never changes because of what happens on another day's till.
  // ---------------------------------------------------------------------------
  static const String salesDefinition =
      'Net sales = menu value - discounts - refunds, excluding sales tax. '
      'Refunds count on the date of the original sale. '
      'Bills = paid bills that were not fully refunded. Average bill = net sales / bills.';

  static const String _soldStatuses = "o.status IN ('completed', 'partially_refunded', 'refunded')";

  static const String _refundJoin = '''
      LEFT JOIN (
        SELECT order_id,
               COUNT(*)::INTEGER AS cnt,
               SUM(amount_paisa)::BIGINT AS pre_tax,
               SUM(tax_paisa)::BIGINT AS tax,
               SUM(total_paisa)::BIGINT AS total
        FROM order_refunds GROUP BY order_id
      ) rf ON rf.order_id = o.id''';

  static const String _netExpr = '(o.subtotal_paisa - o.discount_paisa - COALESCE(rf.pre_tax, 0))';
  static const String _billsExpr = "COUNT(*) FILTER (WHERE o.status <> 'refunded')::INTEGER";
  static const String _hourExpr =
      "EXTRACT(HOUR FROM (COALESCE(o.completed_at, o.created_at) AT TIME ZONE 'Asia/Karachi'))::INTEGER";

  ({String sql, Map<String, dynamic> params}) _filter({
    String? fromDate,
    String? toDate,
    int? branchId,
    int? cashierId,
    String? orderSource,
    String? paymentMethod,
    int? menuItemId,
    String? businessDate,
    int? hour,
  }) {
    final where = <String>[_soldStatuses];
    final params = <String, dynamic>{};
    if (fromDate != null && fromDate.isNotEmpty) {
      where.add('o.business_date >= CAST(@from AS DATE)');
      params['from'] = fromDate;
    }
    if (toDate != null && toDate.isNotEmpty) {
      where.add('o.business_date <= CAST(@to AS DATE)');
      params['to'] = toDate;
    }
    if (businessDate != null && businessDate.isNotEmpty) {
      where.add('o.business_date = CAST(@bdate AS DATE)');
      params['bdate'] = businessDate;
    }
    if (hour != null) {
      where.add('$_hourExpr = @hr');
      params['hr'] = hour;
    }
    if (branchId != null) {
      where.add('o.branch_id = @bid');
      params['bid'] = branchId;
    }
    if (cashierId != null) {
      where.add('o.cashier_user_id = @cid');
      params['cid'] = cashierId;
    }
    if (orderSource != null && orderSource.isNotEmpty) {
      where.add('o.order_source = @osrc');
      params['osrc'] = orderSource;
    }
    if (paymentMethod != null && paymentMethod.isNotEmpty) {
      where.add('EXISTS (SELECT 1 FROM order_payments op2 WHERE op2.order_id = o.id AND op2.payment_method = @pm)');
      params['pm'] = paymentMethod;
    }
    if (menuItemId != null) {
      where.add('EXISTS (SELECT 1 FROM order_items oi2 WHERE oi2.order_id = o.id AND oi2.menu_item_id = @mid)');
      params['mid'] = menuItemId;
    }
    return (sql: where.join(' AND '), params: params);
  }

  /// Sales summary report with filters: fromDate, toDate, branchId, cashierId, orderSource, paymentMethod.
  Future<Map<String, dynamic>> getSalesReport({
    String? fromDate,
    String? toDate,
    int? branchId,
    int? cashierId,
    String? orderSource,
    String? paymentMethod,
  }) async {
    final f = _filter(
      fromDate: fromDate,
      toDate: toDate,
      branchId: branchId,
      cashierId: cashierId,
      orderSource: orderSource,
      paymentMethod: paymentMethod,
    );
    final whereSql = f.sql;
    final params = f.params;

    final summaryFuture = db.queryOne(
      '''
      SELECT $_billsExpr AS order_count,
             COALESCE(SUM(o.subtotal_paisa), 0)::BIGINT AS gross_subtotal_paisa,
             COALESCE(SUM(o.discount_paisa), 0)::BIGINT AS total_discount_paisa,
             COALESCE(SUM(o.tax_paisa), 0)::BIGINT AS total_tax_paisa,
             COALESCE(SUM(o.total_paisa), 0)::BIGINT AS gross_sales_paisa,
             COALESCE(SUM(rf.cnt), 0)::INTEGER AS refund_count,
             COALESCE(SUM(rf.pre_tax), 0)::BIGINT AS refund_pre_tax_paisa,
             COALESCE(SUM(rf.tax), 0)::BIGINT AS refund_tax_paisa,
             COALESCE(SUM(rf.total), 0)::BIGINT AS total_refunds_paisa,
             COALESCE(SUM($_netExpr), 0)::BIGINT AS net_sales_paisa,
             COUNT(*) FILTER (WHERE o.is_demo AND o.status <> 'refunded')::INTEGER AS demo_order_count
      FROM orders o
      $_refundJoin
      WHERE $whereSql
      ''',
      params: params,
    );

    final paymentFuture = db.queryMaps(
      '''
      SELECT op.payment_method,
             COUNT(*)::INTEGER AS payment_count,
             COALESCE(SUM(op.amount_paisa), 0)::BIGINT AS total_paisa
      FROM order_payments op
      JOIN orders o ON o.id = op.order_id
      WHERE $whereSql
      GROUP BY op.payment_method
      ORDER BY total_paisa DESC
      ''',
      params: params,
    );

    final dailyFuture = db.queryMaps(
      '''
      SELECT o.business_date::TEXT AS business_date,
             $_billsExpr AS order_count,
             COALESCE(SUM(o.subtotal_paisa), 0)::BIGINT AS subtotal_paisa,
             COALESCE(SUM(o.discount_paisa), 0)::BIGINT AS discount_paisa,
             COALESCE(SUM(o.tax_paisa), 0)::BIGINT AS tax_paisa,
             COALESCE(SUM(o.total_paisa), 0)::BIGINT AS total_sales_paisa,
             COALESCE(SUM($_netExpr), 0)::BIGINT AS net_sales_paisa
      FROM orders o
      $_refundJoin
      WHERE $whereSql
      GROUP BY o.business_date
      ORDER BY o.business_date ASC
      ''',
      params: params,
    );

    final bestFuture = db.queryMaps(
      '''
      SELECT oi.menu_item_id, oi.item_name,
             SUM(oi.quantity - oi.refunded_quantity)::INTEGER AS net_quantity,
             SUM(oi.line_total_paisa)::BIGINT AS gross_revenue_paisa,
             COALESCE(SUM(oi.line_total_paisa * (oi.quantity - oi.refunded_quantity) / NULLIF(oi.quantity, 0)), 0)::BIGINT AS net_item_sales_paisa
      FROM order_items oi
      JOIN orders o ON o.id = oi.order_id
      WHERE $whereSql
      GROUP BY oi.menu_item_id, oi.item_name
      HAVING SUM(oi.quantity - oi.refunded_quantity) > 0
      ORDER BY net_item_sales_paisa DESC, net_quantity DESC
      LIMIT 20
      ''',
      params: params,
    );

    final summary = await summaryFuture;
    final paymentBreakdown = await paymentFuture;
    final dailySeries = await dailyFuture;
    final bestSellers = await bestFuture;

    final netSales = asInt(summary?['net_sales_paisa']);
    final bills = asInt(summary?['order_count']);
    final grossSales = asInt(summary?['gross_sales_paisa']);
    final totalRefunds = asInt(summary?['total_refunds_paisa']);

    return {
      'filters': {
        'from_date': fromDate,
        'to_date': toDate,
        'branch_id': branchId,
        'cashier_id': cashierId,
        'order_source': orderSource,
        'payment_method': paymentMethod,
      },
      'definition': salesDefinition,
      'summary': {
        ...?summary,
        'net_tax_paisa': asInt(summary?['total_tax_paisa']) - asInt(summary?['refund_tax_paisa']),
        'total_collected_paisa': grossSales - totalRefunds,
        'average_bill_paisa': bills > 0 ? (netSales / bills).round() : 0,
      },
      'payment_breakdown': paymentBreakdown,
      'payments_total_paisa': paymentBreakdown.fold<int>(0, (a, r) => a + asInt(r['total_paisa'])),
      'daily_series': dailySeries,
      'best_sellers': bestSellers,
    };
  }

  /// Hourly sales strictly grouped by BOTH `business_date` (PKT) AND `hour` (0..23 PKT).
  /// Even across an entire month, sales in the same hour on different dates NEVER collapse!
  Future<Map<String, dynamic>> getHourlySalesByDateAndHour({
    String? fromDate,
    String? toDate,
    int? branchId,
    int? cashierId,
    String? orderSource,
  }) async {
    final f = _filter(
      fromDate: fromDate,
      toDate: toDate,
      branchId: branchId,
      cashierId: cashierId,
      orderSource: orderSource,
    );

    final rows = await db.queryMaps(
      '''
      SELECT o.business_date::TEXT AS business_date,
             $_hourExpr AS hour,
             $_billsExpr AS order_count,
             COALESCE(SUM(o.subtotal_paisa), 0)::BIGINT AS subtotal_paisa,
             COALESCE(SUM(o.discount_paisa), 0)::BIGINT AS discount_paisa,
             COALESCE(SUM(o.tax_paisa), 0)::BIGINT AS tax_paisa,
             COALESCE(SUM(o.total_paisa), 0)::BIGINT AS total_sales_paisa,
             COALESCE(SUM($_netExpr), 0)::BIGINT AS net_sales_paisa
      FROM orders o
      $_refundJoin
      WHERE ${f.sql}
      GROUP BY o.business_date, $_hourExpr
      ORDER BY o.business_date ASC, hour ASC
      ''',
      params: f.params,
    );

    // Also build date-grouped structure for expandable daily rows / grid UI
    final byDate = <String, Map<String, dynamic>>{};
    for (final r in rows) {
      final d = r['business_date'] as String;
      final h = asInt(r['hour']);
      final enriched = {...r, 'hour_label': PktTime.formatHourRange(h)};
      byDate.putIfAbsent(
        d,
        () => {
          'business_date': d,
          'day_order_count': 0,
          'day_total_sales_paisa': 0,
          'day_net_sales_paisa': 0,
          'hours': <Map<String, dynamic>>[],
        },
      );
      byDate[d]!['day_order_count'] = asInt(byDate[d]!['day_order_count']) + asInt(r['order_count']);
      byDate[d]!['day_total_sales_paisa'] =
          asInt(byDate[d]!['day_total_sales_paisa']) + asInt(r['total_sales_paisa']);
      byDate[d]!['day_net_sales_paisa'] =
          asInt(byDate[d]!['day_net_sales_paisa']) + asInt(r['net_sales_paisa']);
      (byDate[d]!['hours'] as List<Map<String, dynamic>>).add(enriched);
    }

    return {
      'from_date': fromDate,
      'to_date': toDate,
      'definition': salesDefinition,
      'rows': rows.map((r) => {...r, 'hour_label': PktTime.formatHourRange(asInt(r['hour']))}).toList(),
      'by_date': byDate.values.toList(),
      'net_sales_paisa': rows.fold<int>(0, (a, r) => a + asInt(r['net_sales_paisa'])),
      'order_count': rows.fold<int>(0, (a, r) => a + asInt(r['order_count'])),
    };
  }

  /// Drill-down transactions for a specific `(businessDate, hour)` PKT bucket.
  Future<List<Map<String, dynamic>>> getHourlyTransactions({
    required String businessDate,
    required int hour,
    int? branchId,
  }) {
    return listSalesOrders(businessDate: businessDate, hour: hour, branchId: branchId, limit: 500);
  }

  /// The bills behind any figure: filter by date range, one date + hour, an item,
  /// or a payment method. Same status set and net-sales maths as every other report.
  Future<List<Map<String, dynamic>>> listSalesOrders({
    String? fromDate,
    String? toDate,
    String? businessDate,
    int? hour,
    int? menuItemId,
    String? paymentMethod,
    int? branchId,
    int limit = 100,
    bool newestFirst = false,
  }) {
    final f = _filter(
      fromDate: fromDate,
      toDate: toDate,
      businessDate: businessDate,
      hour: hour,
      menuItemId: menuItemId,
      paymentMethod: paymentMethod,
      branchId: branchId,
    );
    final orderDir = newestFirst ? 'DESC NULLS LAST, o.id DESC' : 'ASC NULLS LAST, o.id ASC';
    return db.queryMaps(
      '''
      SELECT o.id, o.order_number, o.invoice_number, o.order_type, o.order_source,
             o.status, o.subtotal_paisa, o.discount_paisa, o.tax_paisa, o.total_paisa,
             $_netExpr::BIGINT AS net_sales_paisa,
             COALESCE(rf.total, 0)::BIGINT AS refunded_paisa,
             o.business_date::TEXT AS business_date,
             $_hourExpr AS hour,
             o.completed_at, u.full_name AS cashier_name, dt.table_number, o.is_demo,
             (SELECT string_agg(DISTINCT op.payment_method, ', ' ORDER BY op.payment_method)
                FROM order_payments op WHERE op.order_id = o.id) AS payment_methods
      FROM orders o
      $_refundJoin
      LEFT JOIN users u ON u.id = o.cashier_user_id
      LEFT JOIN dining_tables dt ON dt.id = o.table_id
      WHERE ${f.sql}
      ORDER BY o.completed_at $orderDir
      LIMIT $limit
      ''',
      params: f.params,
    );
  }

  /// Net sales over time for the Overview chart: one point per hour for a single
  /// business date, otherwise one point per business date. Empty buckets are zero.
  Future<Map<String, dynamic>> getSalesTrend({
    required String fromDate,
    required String toDate,
    int? branchId,
  }) async {
    final f = _filter(fromDate: fromDate, toDate: toDate, branchId: branchId);
    final from = DateTime.parse(fromDate);
    final to = DateTime.parse(toDate);
    final singleDay = fromDate == toDate;
    final points = <Map<String, dynamic>>[];

    if (singleDay) {
      final rows = await db.queryMaps(
        '''
        SELECT $_hourExpr AS hour,
               $_billsExpr AS order_count,
               COALESCE(SUM($_netExpr), 0)::BIGINT AS net_sales_paisa
        FROM orders o
        $_refundJoin
        WHERE ${f.sql}
        GROUP BY $_hourExpr
        ''',
        params: f.params,
      );
      final byHour = {for (final r in rows) asInt(r['hour']): r};
      final hours = byHour.keys.toList()..sort();
      // Café hours (8:00-23:00) always shown; widen only if a sale landed outside them.
      final firstHour = hours.isEmpty ? 8 : (hours.first < 8 ? hours.first : 8);
      final lastHour = hours.isEmpty ? 22 : (hours.last > 22 ? hours.last : 22);
      for (var h = firstHour; h <= lastHour; h++) {
        final r = byHour[h];
        points.add({
          'key': '$fromDate#$h',
          'business_date': fromDate,
          'hour': h,
          'label': PktTime.formatHourRange(h),
          'order_count': asInt(r?['order_count']),
          'net_sales_paisa': asInt(r?['net_sales_paisa']),
        });
      }
    } else {
      final rows = await db.queryMaps(
        '''
        SELECT o.business_date::TEXT AS business_date,
               $_billsExpr AS order_count,
               COALESCE(SUM($_netExpr), 0)::BIGINT AS net_sales_paisa
        FROM orders o
        $_refundJoin
        WHERE ${f.sql}
        GROUP BY o.business_date
        ''',
        params: f.params,
      );
      final byDay = {for (final r in rows) r['business_date'] as String: r};
      for (var d = from; !d.isAfter(to); d = d.add(const Duration(days: 1))) {
        final key = PktTime.formatDate(d);
        final r = byDay[key];
        points.add({
          'key': key,
          'business_date': key,
          'hour': null,
          'label': key,
          'order_count': asInt(r?['order_count']),
          'net_sales_paisa': asInt(r?['net_sales_paisa']),
        });
      }
    }

    return {
      'granularity': singleDay ? 'hour' : 'day',
      'from_date': fromDate,
      'to_date': toDate,
      'points': points,
      'net_sales_paisa': points.fold<int>(0, (a, p) => a + asInt(p['net_sales_paisa'])),
    };
  }

  /// Everything the Overview screen needs in one call. Alerts are only included
  /// for the sections the signed-in user may open.
  Future<Map<String, dynamic>> getOverview({
    required String fromDate,
    required String toDate,
    int? branchId,
    bool includeStock = false,
    bool includeSuppliers = false,
    bool includeKpra = false,
  }) async {
    final today = PktTime.formatDate(DateTime.now());
    final salesFuture = getSalesReport(fromDate: fromDate, toDate: toDate, branchId: branchId);
    final trendFuture = getSalesTrend(fromDate: fromDate, toDate: toDate, branchId: branchId);
    final recentFuture = listSalesOrders(
      fromDate: fromDate,
      toDate: toDate,
      branchId: branchId,
      limit: 8,
      newestFirst: true,
    );
    final kpraFuture = includeKpra
        ? db.queryMaps('''
            SELECT ki.id, ki.invoice_no, ki.order_id, ki.status, ki.response_message, ki.attempt_count,
                   ki.total_amount_paisa, o.order_number
            FROM kpra_invoices ki JOIN orders o ON o.id = ki.order_id
            WHERE ki.status IN ('failed', 'pending')
            ORDER BY (ki.status = 'failed') DESC, ki.id DESC
          ''')
        : Future.value(<Map<String, dynamic>>[]);
    final suppliersFuture = includeSuppliers
        ? db.queryMaps('''
            SELECT si.id, si.supplier_id, s.name AS supplier_name, si.invoice_number, si.voucher_number,
                   si.due_date::TEXT AS due_date,
                   (si.total_paisa - si.paid_paisa)::BIGINT AS balance_paisa,
                   (CAST(@today AS DATE) - si.due_date)::INTEGER AS days_overdue
            FROM supplier_invoices si JOIN suppliers s ON s.id = si.supplier_id
            WHERE si.status IN ('posted', 'partially_paid') AND si.due_date < CAST(@today AS DATE)
            ORDER BY si.due_date ASC, si.id ASC
          ''', params: {'today': today})
        : Future.value(<Map<String, dynamic>>[]);
    final stockFuture = includeStock
        ? inventory.getStockOverview(branchId: branchId)
        : Future.value(<String, dynamic>{});

    final sales = await salesFuture;
    final trend = await trendFuture;
    final recent = await recentFuture;
    final kpraRows = await kpraFuture;
    final supplierRows = await suppliersFuture;
    final stockData = await stockFuture;

    final summary = sales['summary'] as Map<String, dynamic>;
    final bestSellers = (sales['best_sellers'] as List).cast<Map<String, dynamic>>().take(5).toList();
    final attention = <Map<String, dynamic>>[];

    if (includeKpra && kpraRows.isNotEmpty) {
      final failed = kpraRows.where((r) => r['status'] == 'failed').length;
      attention.add({
        'kind': 'kpra',
        'severity': failed > 0 ? 'critical' : 'warning',
        'title': failed > 0
            ? '$failed KPRA invoice${failed == 1 ? '' : 's'} failed'
            : '${kpraRows.length} KPRA invoice${kpraRows.length == 1 ? '' : 's'} waiting',
        'total': kpraRows.length,
        'target': {'screen': 'kpra', 'status': failed > 0 ? 'failed' : 'pending'},
        'items': [
          for (final r in kpraRows.take(3))
            {
              'label': 'Invoice ${r['invoice_no']}',
              'detail': '${r['status'] == 'failed' ? 'Failed' : 'Waiting'} • ${r['order_number']}',
              'amount_paisa': r['total_amount_paisa'],
              'target': {'screen': 'kpra', 'status': r['status'], 'kpra_invoice_id': r['id']},
            }
        ],
      });
    }

    if (includeSuppliers && supplierRows.isNotEmpty) {
      final owed = supplierRows.fold<int>(0, (a, r) => a + asInt(r['balance_paisa']));
      attention.add({
        'kind': 'overdue_invoices',
        'severity': 'critical',
        'title': '${supplierRows.length} supplier invoice${supplierRows.length == 1 ? '' : 's'} overdue',
        'total': supplierRows.length,
        'amount_paisa': owed,
        'target': {'screen': 'suppliers', 'filter': 'overdue'},
        'items': [
          for (final r in supplierRows.take(3))
            {
              'label': '${r['supplier_name']} • ${r['invoice_number']}',
              'detail': '${r['days_overdue']} day${asInt(r['days_overdue']) == 1 ? '' : 's'} overdue',
              'amount_paisa': r['balance_paisa'],
              'target': {
                'screen': 'suppliers',
                'supplier_id': r['supplier_id'],
                'invoice_id': r['id'],
                'voucher_number': r['voucher_number'],
              },
            }
        ],
      });
    }

    if (includeStock) {
      final low = (stockData['low_stock_alerts'] as List? ?? []).cast<Map<String, dynamic>>();
      if (low.isNotEmpty) {
        attention.add({
          'kind': 'low_stock',
          'severity': 'warning',
          'title': '${low.length} item${low.length == 1 ? '' : 's'} low in stock',
          'total': low.length,
          'target': {'screen': 'stock', 'filter': 'low'},
          'items': [
            for (final r in low.take(3))
              {
                'label': r['name'],
                'detail': '${r['friendly_quantity']} left • reorder at ${r['friendly_reorder']}',
                'target': {'screen': 'stock', 'filter': 'low', 'ingredient_id': r['ingredient_id']},
              }
          ],
        });
      }
    }

    return {
      'synced_at': DateTime.now().toUtc().toIso8601String(),
      'range': {'from_date': fromDate, 'to_date': toDate, 'today': today},
      'definition': salesDefinition,
      'summary': summary,
      'trend': trend,
      'attention': attention,
      'recent_sales': recent,
      'best_sellers': bestSellers,
      'payment_breakdown': sales['payment_breakdown'],
      'demo_order_count': asInt(summary['demo_order_count']),
    };
  }

  /// Food cost, waste, and purchasing summary report.
  Future<Map<String, dynamic>> getFoodCostAndWasteReport({
    String? fromDate,
    String? toDate,
    int? branchId,
  }) async {
    final wherePlain = <String>[];
    final whereSm = <String>["sm.movement_type IN ('waste', 'refund_waste')"];
    final params = <String, dynamic>{};
    if (fromDate != null && fromDate.isNotEmpty) {
      wherePlain.add("(created_at AT TIME ZONE 'Asia/Karachi')::DATE >= CAST(@from AS DATE)");
      whereSm.add("(sm.created_at AT TIME ZONE 'Asia/Karachi')::DATE >= CAST(@from AS DATE)");
      params['from'] = fromDate;
    }
    if (toDate != null && toDate.isNotEmpty) {
      wherePlain.add("(created_at AT TIME ZONE 'Asia/Karachi')::DATE <= CAST(@to AS DATE)");
      whereSm.add("(sm.created_at AT TIME ZONE 'Asia/Karachi')::DATE <= CAST(@to AS DATE)");
      params['to'] = toDate;
    }
    if (branchId != null) {
      wherePlain.add('branch_id = @bid');
      whereSm.add('sm.branch_id = @bid');
      params['bid'] = branchId;
    }
    final cogsWhere = [...wherePlain, "movement_type = 'sale_deduction'"].join(' AND ');

    final cogsFuture = db.queryOne(
      'SELECT COALESCE(SUM(total_cost_paisa), 0)::BIGINT AS cogs_paisa FROM stock_movements WHERE $cogsWhere',
      params: params,
    );
    final wasteFuture = db.queryMaps(
      '''
      SELECT i.name AS ingredient_name, i.base_unit,
             SUM(ABS(sm.quantity_base))::DOUBLE PRECISION AS wasted_base,
             COALESCE(SUM(sm.total_cost_paisa), 0)::BIGINT AS waste_cost_paisa,
             COUNT(*)::INTEGER AS incidents
      FROM stock_movements sm
      JOIN ingredients i ON i.id = sm.ingredient_id
      WHERE ${whereSm.join(' AND ')}
      GROUP BY i.id
      ORDER BY waste_cost_paisa DESC
      ''',
      params: params,
    );
    final salesFuture = getSalesReport(fromDate: fromDate, toDate: toDate, branchId: branchId);

    final cogsRow = await cogsFuture;
    final wasteRows = await wasteFuture;
    final sales = await salesFuture;
    final netSales = asInt((sales['summary'] as Map<String, dynamic>)['net_sales_paisa']);
    final cogs = asInt(cogsRow?['cogs_paisa']);
    final totalWaste = wasteRows.fold<int>(0, (s, r) => s + asInt(r['waste_cost_paisa']));
    final foodCostPct = netSales > 0 ? (cogs * 100.0 / netSales) : 0.0;

    return {
      'net_sales_paisa': netSales,
      'cogs_paisa': cogs,
      'food_cost_percent': double.parse(foodCostPct.toStringAsFixed(2)),
      'total_waste_cost_paisa': totalWaste,
      'waste_by_ingredient': wasteRows,
    };
  }

  /// Live owner dashboard snapshot (mobile-optimized & desktop-ready).
  Future<Map<String, dynamic>> getOwnerDashboard({int? branchId}) async {
    final today = PktTime.formatDate(DateTime.now());
    final todaySales = await getSalesReport(fromDate: today, toDate: today, branchId: branchId);
    final stock = await inventory.getStockOverview(branchId: branchId);

    final openOrders = await db.queryMaps(
      '''
      SELECT o.id, o.order_number, o.order_type, o.order_source, o.status,
             o.total_paisa, o.created_at, dt.table_number
      FROM orders o
      LEFT JOIN dining_tables dt ON dt.id = o.table_id
      WHERE o.status IN ('open', 'held', 'pending_review')
      ${branchId != null ? 'AND o.branch_id = @bid' : ''}
      ORDER BY o.created_at DESC
      ''',
      params: branchId != null ? {'bid': branchId} : null,
    );

    final supplierBalances = await db.queryMaps('''
      SELECT s.id, s.code, s.name, s.phone,
             s.opening_balance_paisa + COALESCE(SUM(si.total_paisa - si.paid_paisa), 0) AS owed_paisa
      FROM suppliers s
      LEFT JOIN supplier_invoices si ON si.supplier_id = s.id AND si.status IN ('posted', 'partially_paid')
      GROUP BY s.id
      ORDER BY owed_paisa DESC
    ''');
    final totalOwed = supplierBalances.fold<int>(0, (s, r) => s + asInt(r['owed_paisa']));

    final kpraStats = await db.queryMaps(
      '''
      SELECT status, COUNT(*) AS count
      FROM kpra_invoices
      ${branchId != null ? 'WHERE branch_id = @bid' : ''}
      GROUP BY status
      ''',
      params: branchId != null ? {'bid': branchId} : null,
    );
    final kpraMap = {for (final r in kpraStats) r['status'] as String: asInt(r['count'])};

    final conflictsRow = await db.queryOne(
      "SELECT COUNT(*) AS cnt FROM offline_sync_conflicts WHERE status = 'open'",
    );

    return {
      'synced_at': DateTime.now().toUtc().toIso8601String(),
      'business_date': today,
      'today_summary': todaySales['summary'],
      'payment_breakdown': todaySales['payment_breakdown'],
      'open_orders_count': openOrders.length,
      'open_orders': openOrders,
      'pending_qr_orders_count': openOrders.where((o) => o['status'] == 'pending_review').length,
      'low_stock_count': (stock['low_stock_alerts'] as List).length,
      'low_stock_alerts': stock['low_stock_alerts'],
      'total_inventory_value_paisa': stock['total_inventory_value_paisa'],
      'total_supplier_payable_paisa': totalOwed,
      'supplier_balances': supplierBalances,
      'kpra_status': {
        'pending': kpraMap['pending'] ?? 0,
        'submitted': kpraMap['submitted'] ?? 0,
        'failed': kpraMap['failed'] ?? 0,
      },
      'open_sync_conflicts_count': asInt(conflictsRow?['cnt']),
    };
  }

  // ===================== UNIVERSAL DAY / MONTH COMPARISON ENGINE =====================

  /// Compares ANY Period A vs Period B (Day vs Day, Month vs Month, Last Month vs Current Month, or Custom)
  /// across EVERYTHING: Sales, Bills, AOV, Guests, Payments (Cash/CC/SadaPay), COGS, Waste (Supplier/Prep/Violations),
  /// Operating Expenses, Net Profit (Munafa), KPRA Tax, and Best Sellers!
  Future<Map<String, dynamic>> comparePeriods({
    required String periodAFrom,
    required String periodATo,
    required String periodBFrom,
    required String periodBTo,
    int? branchId,
  }) async {
    Future<Map<String, dynamic>> collectPeriod(String from, String to) async {
      final sales = await getSalesReport(fromDate: from, toDate: to, branchId: branchId);
      final waste = await inventory.getWastageComparisonReport(fromDate: from, toDate: to, branchId: branchId);
      final foodCost = await getFoodCostAndWasteReport(fromDate: from, toDate: to, branchId: branchId);

      final params = <String, dynamic>{'from': from, 'to': to, if (branchId != null) 'bid': branchId};
      final branchClause = branchId != null ? 'AND o.branch_id = @bid' : '';
      final guestsRow = await db.queryOne(
        '''
        SELECT COALESCE(SUM(o.guest_count), 0)::INTEGER AS total_guests
        FROM orders o
        WHERE $_soldStatuses AND o.status <> 'refunded'
          AND o.business_date >= CAST(@from AS DATE)
          AND o.business_date <= CAST(@to AS DATE)
          $branchClause
        ''',
        params: params,
      );
      final expRow = await db.queryOne(
        '''
        SELECT COALESCE(SUM(amount_paisa), 0)::BIGINT AS total_expenses_paisa
        FROM expenses
        WHERE expense_date >= CAST(@from AS DATE) AND expense_date <= CAST(@to AS DATE)
          ${branchId != null ? 'AND branch_id = @bid' : ''}
        ''',
        params: params,
      );
      final kpraRow = await db.queryOne(
        '''
        SELECT COUNT(*)::INTEGER AS invoice_count,
               COALESCE(SUM(ki.tax_amount_paisa), 0)::BIGINT AS tax_paisa,
               COALESCE(SUM(ki.total_amount_paisa), 0)::BIGINT AS total_paisa
        FROM kpra_invoices ki
        JOIN orders o ON o.id = ki.order_id
        WHERE o.business_date >= CAST(@from AS DATE) AND o.business_date <= CAST(@to AS DATE)
          ${branchId != null ? 'AND ki.branch_id = @bid' : ''}
        ''',
        params: params,
      );

      final summary = sales['summary'] as Map<String, dynamic>;
      final netSales = asInt(summary['net_sales_paisa']);
      final cogs = asInt(foodCost['cogs_paisa']);
      final totalWaste = asInt(waste['grand_total_waste_paisa']);
      final expenses = asInt(expRow?['total_expenses_paisa']);
      final grossProfit = netSales - cogs;
      final netProfit = grossProfit - expenses - totalWaste;
      final guests = asInt(guestsRow?['total_guests']);

      final payList = (sales['payment_breakdown'] as List).cast<Map<String, dynamic>>();
      final payMap = {for (final p in payList) (p['payment_method'] as String).toLowerCase(): asInt(p['total_paisa'])};

      return {
        'from_date': from,
        'to_date': to,
        'net_sales_paisa': netSales,
        'gross_sales_paisa': asInt(summary['gross_sales_paisa']),
        'total_collected_paisa': asInt(summary['total_collected_paisa']),
        'bills': asInt(summary['order_count']),
        'average_bill_paisa': asInt(summary['average_bill_paisa']),
        'total_guests': guests,
        'avg_per_guest_paisa': guests > 0 ? (netSales / guests).round() : 0,
        'discounts_paisa': asInt(summary['total_discount_paisa']),
        'refunds_paisa': asInt(summary['total_refunds_paisa']),
        'tax_paisa': asInt(summary['net_tax_paisa']),
        'cogs_paisa': cogs,
        'food_cost_percent': asDouble(foodCost['food_cost_percent']),
        'expenses_paisa': expenses,
        'total_waste_paisa': totalWaste,
        'supplier_waste_paisa': asInt(waste['supplier_waste_paisa']),
        'ready_to_cook_waste_paisa': asInt(waste['ready_to_cook_waste_paisa']),
        'violation_waste_paisa': asInt(waste['violation_waste_paisa']),
        'gross_profit_paisa': grossProfit,
        'net_profit_paisa': netProfit,
        'cash_paisa': payMap['cash'] ?? 0,
        'card_paisa': payMap['card'] ?? 0,
        'sadapay_paisa': payMap['sadapay'] ?? 0,
        'jazzcash_paisa': payMap['jazzcash'] ?? 0,
        'easypaisa_paisa': payMap['easypaisa'] ?? 0,
        'kpra_invoices': asInt(kpraRow?['invoice_count']),
        'kpra_tax_paisa': asInt(kpraRow?['tax_paisa']),
        'best_sellers': sales['best_sellers'],
      };
    }

    final a = await collectPeriod(periodAFrom, periodATo);
    final b = await collectPeriod(periodBFrom, periodBTo);

    Map<String, dynamic> metricDiff(String key) {
      final av = asInt(a[key]);
      final bv = asInt(b[key]);
      final delta = av - bv;
      final pct = bv != 0
          ? double.parse(((delta * 100.0) / bv.abs()).toStringAsFixed(2))
          : (av != 0 ? 100.0 : 0.0);
      return {'period_a': av, 'period_b': bv, 'delta': delta, 'delta_percent': pct};
    }

    // Item-wise comparison between Period A and Period B
    final aItems = {for (final i in (a['best_sellers'] as List).cast<Map<String, dynamic>>()) i['item_name'] as String: i};
    final bItems = {for (final i in (b['best_sellers'] as List).cast<Map<String, dynamic>>()) i['item_name'] as String: i};
    final itemNames = {...aItems.keys, ...bItems.keys};
    final itemComparison = itemNames.map((name) {
      final aq = asInt(aItems[name]?['net_quantity']);
      final bq = asInt(bItems[name]?['net_quantity']);
      final ar = asInt(aItems[name]?['net_item_sales_paisa']);
      final br = asInt(bItems[name]?['net_item_sales_paisa']);
      final dr = ar - br;
      final pct = br != 0 ? double.parse(((dr * 100.0) / br.abs()).toStringAsFixed(1)) : (ar > 0 ? 100.0 : 0.0);
      return {
        'item_name': name,
        'qty_a': aq,
        'qty_b': bq,
        'qty_delta': aq - bq,
        'sales_a_paisa': ar,
        'sales_b_paisa': br,
        'sales_delta_paisa': dr,
        'delta_percent': pct,
      };
    }).toList()
      ..sort((x, y) => asInt(y['sales_a_paisa']).compareTo(asInt(x['sales_a_paisa'])));

    return {
      'period_a': a,
      'period_b': b,
      'deltas': {
        'net_sales': metricDiff('net_sales_paisa'),
        'bills': metricDiff('bills'),
        'average_bill': metricDiff('average_bill_paisa'),
        'total_guests': metricDiff('total_guests'),
        'avg_per_guest': metricDiff('avg_per_guest_paisa'),
        'discounts': metricDiff('discounts_paisa'),
        'refunds': metricDiff('refunds_paisa'),
        'cogs': metricDiff('cogs_paisa'),
        'expenses': metricDiff('expenses_paisa'),
        'total_waste': metricDiff('total_waste_paisa'),
        'supplier_waste': metricDiff('supplier_waste_paisa'),
        'ready_to_cook_waste': metricDiff('ready_to_cook_waste_paisa'),
        'violation_waste': metricDiff('violation_waste_paisa'),
        'gross_profit': metricDiff('gross_profit_paisa'),
        'net_profit': metricDiff('net_profit_paisa'),
        'cash': metricDiff('cash_paisa'),
        'card': metricDiff('card_paisa'),
        'sadapay': metricDiff('sadapay_paisa'),
        'kpra_tax': metricDiff('kpra_tax_paisa'),
      },
      'item_comparison': itemComparison.take(25).toList(),
    };
  }

  // ===================== DAILY TRANSACTION SUMMARY & AVERAGE SUMMARY =====================

  Future<Map<String, dynamic>> getDailyTransactionAndAverageSummary({
    required String fromDate,
    required String toDate,
    int? branchId,
  }) async {
    final f = _filter(fromDate: fromDate, toDate: toDate, branchId: branchId);
    final rows = await db.queryMaps(
      '''
      SELECT o.business_date::TEXT AS business_date,
             $_billsExpr AS bills,
             COALESCE(SUM(o.guest_count) FILTER (WHERE o.status <> 'refunded'), 0)::INTEGER AS guests,
             COALESCE(SUM(o.subtotal_paisa), 0)::BIGINT AS gross_subtotal_paisa,
             COALESCE(SUM(o.discount_paisa), 0)::BIGINT AS discount_paisa,
             COALESCE(SUM(o.tax_paisa), 0)::BIGINT AS tax_paisa,
             COALESCE(SUM(rf.total), 0)::BIGINT AS refunds_paisa,
             COALESCE(SUM($_netExpr), 0)::BIGINT AS net_sales_paisa,
             COALESCE(SUM(CASE WHEN op_agg.cash_paisa IS NOT NULL THEN op_agg.cash_paisa ELSE 0 END), 0)::BIGINT AS cash_paisa,
             COALESCE(SUM(CASE WHEN op_agg.card_paisa IS NOT NULL THEN op_agg.card_paisa ELSE 0 END), 0)::BIGINT AS card_paisa,
             COALESCE(SUM(CASE WHEN op_agg.sadapay_paisa IS NOT NULL THEN op_agg.sadapay_paisa ELSE 0 END), 0)::BIGINT AS sadapay_paisa,
             COALESCE(SUM(CASE WHEN op_agg.other_digital_paisa IS NOT NULL THEN op_agg.other_digital_paisa ELSE 0 END), 0)::BIGINT AS other_digital_paisa
      FROM orders o
      $_refundJoin
      LEFT JOIN (
        SELECT order_id,
               SUM(CASE WHEN payment_method = 'cash' THEN amount_paisa ELSE 0 END)::BIGINT AS cash_paisa,
               SUM(CASE WHEN payment_method = 'card' THEN amount_paisa ELSE 0 END)::BIGINT AS card_paisa,
               SUM(CASE WHEN payment_method = 'sadapay' THEN amount_paisa ELSE 0 END)::BIGINT AS sadapay_paisa,
               SUM(CASE WHEN payment_method NOT IN ('cash', 'card', 'sadapay') THEN amount_paisa ELSE 0 END)::BIGINT AS other_digital_paisa
        FROM order_payments
        GROUP BY order_id
      ) op_agg ON op_agg.order_id = o.id
      WHERE ${f.sql}
      GROUP BY o.business_date
      ORDER BY o.business_date DESC
      ''',
      params: f.params,
    );

    final activeDays = rows.length;
    final totalNet = rows.fold<int>(0, (s, r) => s + asInt(r['net_sales_paisa']));
    final totalBills = rows.fold<int>(0, (s, r) => s + asInt(r['bills']));
    final totalGuests = rows.fold<int>(0, (s, r) => s + asInt(r['guests']));
    final avgDailySales = activeDays > 0 ? (totalNet / activeDays).round() : 0;
    final avgDailyBills = activeDays > 0 ? double.parse((totalBills / activeDays).toStringAsFixed(1)) : 0.0;
    final avgBillValue = totalBills > 0 ? (totalNet / totalBills).round() : 0;
    final avgPerGuest = totalGuests > 0 ? (totalNet / totalGuests).round() : 0;

    final enriched = rows.map((r) {
      final net = asInt(r['net_sales_paisa']);
      final bills = asInt(r['bills']);
      final guests = asInt(r['guests']);
      final dayAov = bills > 0 ? (net / bills).round() : 0;
      final dayPerGuest = guests > 0 ? (net / guests).round() : 0;
      final vsAvgPct = avgDailySales > 0
          ? double.parse((((net - avgDailySales) * 100.0) / avgDailySales).toStringAsFixed(1))
          : 0.0;
      return {
        ...r,
        'average_bill_paisa': dayAov,
        'average_per_guest_paisa': dayPerGuest,
        'vs_daily_avg_percent': vsAvgPct,
      };
    }).toList();

    return {
      'from_date': fromDate,
      'to_date': toDate,
      'active_days': activeDays,
      'averages': {
        'avg_daily_sales_paisa': avgDailySales,
        'avg_daily_bills': avgDailyBills,
        'avg_bill_value_paisa': avgBillValue,
        'avg_per_guest_paisa': avgPerGuest,
        'total_net_sales_paisa': totalNet,
        'total_bills': totalBills,
        'total_guests': totalGuests,
      },
      'days': enriched,
    };
  }

  // ===================== TABLE / SERVER / GUEST PUNCH SUMMARY =====================

  Future<Map<String, dynamic>> getTableServerGuestSummary({
    required String fromDate,
    required String toDate,
    int? branchId,
  }) async {
    final f = _filter(fromDate: fromDate, toDate: toDate, branchId: branchId);

    final byServer = await db.queryMaps(
      '''
      SELECT COALESCE(NULLIF(o.server_no, ''), u.full_name, 'Counter') AS server_label,
             $_billsExpr AS orders_count,
             COALESCE(SUM(o.guest_count) FILTER (WHERE o.status <> 'refunded'), 0)::INTEGER AS guests_served,
             COALESCE(SUM($_netExpr), 0)::BIGINT AS net_sales_paisa
      FROM orders o
      $_refundJoin
      LEFT JOIN users u ON u.id = o.waiter_user_id
      WHERE ${f.sql}
      GROUP BY 1
      ORDER BY net_sales_paisa DESC
      ''',
      params: f.params,
    );

    final byTable = await db.queryMaps(
      '''
      SELECT COALESCE(dt.table_number, 'Takeaway / Counter') AS table_label,
             COALESCE(dt.floor_area, 'Counter') AS floor_area,
             $_billsExpr AS orders_count,
             COALESCE(SUM(o.guest_count) FILTER (WHERE o.status <> 'refunded'), 0)::INTEGER AS guests_served,
             COALESCE(SUM($_netExpr), 0)::BIGINT AS net_sales_paisa
      FROM orders o
      $_refundJoin
      LEFT JOIN dining_tables dt ON dt.id = o.table_id
      WHERE ${f.sql}
      GROUP BY 1, 2
      ORDER BY net_sales_paisa DESC
      ''',
      params: f.params,
    );

    List<Map<String, dynamic>> addAverages(List<Map<String, dynamic>> list) {
      return list.map((r) {
        final net = asInt(r['net_sales_paisa']);
        final cnt = asInt(r['orders_count']);
        final guests = asInt(r['guests_served']);
        return {
          ...r,
          'avg_bill_paisa': cnt > 0 ? (net / cnt).round() : 0,
          'avg_per_guest_paisa': guests > 0 ? (net / guests).round() : 0,
        };
      }).toList();
    }

    return {
      'from_date': fromDate,
      'to_date': toDate,
      'by_server': addAverages(byServer),
      'by_table': addAverages(byTable),
    };
  }

  // ===================== SALES & ITEM DEMAND FORECASTING =====================

  Future<Map<String, dynamic>> getSalesForecast({int? branchId, int lookbackDays = 30}) async {
    final today = DateTime.now().toUtc().add(PktTime.pktOffset);
    final todayStr = PktTime.formatDate(DateTime.now());
    final start = today.subtract(Duration(days: lookbackDays));
    final startStr = '${start.year.toString().padLeft(4, '0')}-${start.month.toString().padLeft(2, '0')}-${start.day.toString().padLeft(2, '0')}';

    final daily = await getDailyTransactionAndAverageSummary(
      fromDate: startStr,
      toDate: todayStr,
      branchId: branchId,
    );
    final days = (daily['days'] as List).cast<Map<String, dynamic>>();

    // Compute weekday-specific average sales (Mon=1..Sun=7)
    final weekdaySums = <int, int>{};
    final weekdayCounts = <int, int>{};
    final weekdayBills = <int, int>{};
    for (final d in days) {
      final dt = DateTime.parse(d['business_date'] as String);
      final wd = dt.weekday;
      weekdaySums[wd] = (weekdaySums[wd] ?? 0) + asInt(d['net_sales_paisa']);
      weekdayBills[wd] = (weekdayBills[wd] ?? 0) + asInt(d['bills']);
      weekdayCounts[wd] = (weekdayCounts[wd] ?? 0) + 1;
    }

    final overallAvg = asInt((daily['averages'] as Map<String, dynamic>)['avg_daily_sales_paisa']);
    final overallBills = asDouble((daily['averages'] as Map<String, dynamic>)['avg_daily_bills']);

    // Compute momentum trend (recent 7 days vs prior 7 days)
    final recent7 = days.take(7).fold<int>(0, (s, r) => s + asInt(r['net_sales_paisa']));
    final prior7 = days.skip(7).take(7).fold<int>(0, (s, r) => s + asInt(r['net_sales_paisa']));
    final growthFactor = (prior7 > 0 && recent7 > 0)
        ? (recent7 / prior7).clamp(0.80, 1.25)
        : 1.0;

    final next7Days = <Map<String, dynamic>>[];
    var forecast7dTotal = 0;
    const weekdayNames = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
    for (var i = 1; i <= 7; i++) {
      final target = today.add(Duration(days: i));
      final wd = target.weekday;
      final base = weekdayCounts[wd] != null && weekdayCounts[wd]! > 0
          ? (weekdaySums[wd]! / weekdayCounts[wd]!).round()
          : overallAvg;
      final proj = (base * growthFactor).round();
      final projBills = weekdayCounts[wd] != null && weekdayCounts[wd]! > 0
          ? (weekdayBills[wd]! / weekdayCounts[wd]!).round()
          : overallBills.round();
      forecast7dTotal += proj;
      next7Days.add({
        'date': '${target.year.toString().padLeft(4, '0')}-${target.month.toString().padLeft(2, '0')}-${target.day.toString().padLeft(2, '0')}',
        'weekday': weekdayNames[wd - 1],
        'projected_sales_paisa': proj,
        'projected_bills': projBills,
      });
    }

    final forecast30dTotal = ((overallAvg * growthFactor) * 30).round();

    // Item-level demand forecast
    final salesReport = await getSalesReport(fromDate: startStr, toDate: todayStr, branchId: branchId);
    final activeDays = (days.isEmpty ? 1 : days.length);
    final itemForecast = (salesReport['best_sellers'] as List).cast<Map<String, dynamic>>().map((it) {
      final qty = asInt(it['net_quantity']);
      final dailyQty = qty / activeDays;
      return {
        'menu_item_id': it['menu_item_id'],
        'item_name': it['item_name'],
        'daily_avg_qty': double.parse(dailyQty.toStringAsFixed(1)),
        'forecast_7d_qty': (dailyQty * 7 * growthFactor).ceil(),
        'forecast_30d_qty': (dailyQty * 30 * growthFactor).ceil(),
      };
    }).toList();

    return {
      'lookback_days': lookbackDays,
      'growth_trend_percent': double.parse(((growthFactor - 1.0) * 100.0).toStringAsFixed(1)),
      'avg_daily_sales_paisa': overallAvg,
      'forecast_7d_sales_paisa': forecast7dTotal,
      'forecast_30d_sales_paisa': forecast30dTotal,
      'next_7_days': next7Days,
      'item_demand_forecast': itemForecast,
    };
  }

  // ===================== FULL CUSTOMER / PEOPLE HISTORY & INACTIVE WIN-BACK CHECKER =====================

  Future<Map<String, dynamic>> getCustomerPeopleHistory({
    String? search,
    String? dishFilter,
    int? inactiveDays,
    String? orderType, // all | takeaway | dine_in | delivery
    String sortBy = 'total_spent', // phone | dish | total_spent | total_visits | last_visit | inactive_days | name
    bool ascending = false,
    int limit = 200,
  }) async {
    final customers = await db.queryMaps(
      '''
      SELECT c.id, c.full_name, c.phone, c.email, c.loyalty_points, c.notes,
             c.winback_discount_type, c.winback_discount_value, c.winback_discount_reason,
             c.winback_discount_expires_at, c.winback_discount_assigned_at,
             c.last_contacted_at, c.last_contact_note,
             COUNT(DISTINCT o.id) FILTER (WHERE o.status IN ('completed', 'partially_refunded'))::INTEGER AS order_count,
             COUNT(DISTINCT o.id) FILTER (WHERE o.status IN ('completed', 'partially_refunded') AND o.order_type = 'takeaway')::INTEGER AS takeaway_orders_count,
             COALESCE(SUM(o.total_paisa) FILTER (WHERE o.status IN ('completed', 'partially_refunded')), c.total_spent_paisa)::BIGINT AS total_spent_paisa,
             MAX(o.completed_at) AS last_visit_at,
             (
               SELECT o2.order_type
               FROM orders o2
               WHERE (o2.customer_id = c.id OR (o2.customer_id IS NULL AND o2.customer_phone <> '' AND o2.customer_phone = c.phone))
                 AND o2.status IN ('completed', 'partially_refunded')
               ORDER BY o2.completed_at DESC NULLS LAST
               LIMIT 1
             ) AS last_order_type
      FROM customers c
      LEFT JOIN orders o ON o.customer_id = c.id OR (o.customer_id IS NULL AND o.customer_phone <> '' AND o.customer_phone = c.phone)
      GROUP BY c.id
      ORDER BY c.id ASC
      ''',
    );

    final dishRows = await db.queryMaps(
      '''
      SELECT COALESCE(c.phone, o.customer_phone) AS phone,
             COALESCE(c.id, 0) AS customer_id,
             COALESCE(c.full_name, NULLIF(o.customer_name, ''), o.customer_phone) AS customer_name,
             oi.item_name,
             SUM(oi.quantity - oi.refunded_quantity)::INTEGER AS qty_eaten,
             COALESCE(SUM(oi.line_total_paisa), 0)::BIGINT AS dish_spend_paisa,
             MAX(o.completed_at) AS last_ordered_at,
             MAX(o.order_type) AS sample_order_type
      FROM order_items oi
      JOIN orders o ON o.id = oi.order_id
      LEFT JOIN customers c ON c.id = o.customer_id OR (o.customer_id IS NULL AND o.customer_phone <> '' AND o.customer_phone = c.phone)
      WHERE o.status IN ('completed', 'partially_refunded')
        AND COALESCE(oi.item_status, 'active') = 'active'
        AND (c.id IS NOT NULL OR o.customer_phone <> '')
      GROUP BY 1, 2, 3, oi.item_name
      HAVING SUM(oi.quantity - oi.refunded_quantity) > 0
      ORDER BY qty_eaten DESC, dish_spend_paisa DESC
      ''',
    );

    final dishesByPhone = <String, List<Map<String, dynamic>>>{};
    final walkinPhones = <String, Map<String, dynamic>>{};

    for (final d in dishRows) {
      final phone = (d['phone'] as String? ?? '').trim();
      if (phone.isEmpty) continue;
      dishesByPhone.putIfAbsent(phone, () => []).add({
        'item_name': d['item_name'],
        'qty_eaten': asInt(d['qty_eaten']),
        'spend_paisa': asInt(d['dish_spend_paisa']),
        'last_ordered_at': d['last_ordered_at'],
      });
      if (asInt(d['customer_id']) == 0) {
        final cur = walkinPhones[phone];
        if (cur == null) {
          walkinPhones[phone] = {
            'id': null,
            'full_name': d['customer_name'] ?? phone,
            'phone': phone,
            'email': '',
            'loyalty_points': 0,
            'order_count': 1,
            'takeaway_orders_count': d['sample_order_type'] == 'takeaway' ? 1 : 0,
            'last_order_type': d['sample_order_type'] ?? 'takeaway',
            'total_spent_paisa': asInt(d['dish_spend_paisa']),
            'last_visit_at': d['last_ordered_at'],
            'winback_discount_type': '',
            'winback_discount_value': 0,
            'winback_discount_reason': '',
            'winback_discount_expires_at': null,
            'last_contacted_at': null,
            'last_contact_note': '',
          };
        } else {
          cur['total_spent_paisa'] = asInt(cur['total_spent_paisa']) + asInt(d['dish_spend_paisa']);
        }
      }
    }

    final nowUtc = DateTime.now().toUtc();
    Map<String, dynamic> enrichPerson(Map<String, dynamic> raw, List<Map<String, dynamic>> dishes) {
      final lastVisitRaw = raw['last_visit_at'];
      DateTime? lastVisit;
      if (lastVisitRaw is DateTime) {
        lastVisit = lastVisitRaw.toUtc();
      } else if (lastVisitRaw != null) {
        lastVisit = DateTime.tryParse(lastVisitRaw.toString())?.toUtc();
      }
      final daysSince = lastVisit == null ? null : nowUtc.difference(lastVisit).inDays;

      final wbType = (raw['winback_discount_type'] as String? ?? '').trim();
      final wbVal = asInt(raw['winback_discount_value']);
      DateTime? wbExp;
      final wbExpRaw = raw['winback_discount_expires_at'];
      if (wbExpRaw is DateTime) {
        wbExp = wbExpRaw.toUtc();
      } else if (wbExpRaw != null) {
        wbExp = DateTime.tryParse(wbExpRaw.toString())?.toUtc();
      }
      final hasActiveWinback = wbType.isNotEmpty && wbVal > 0 && (wbExp == null || wbExp.isAfter(nowUtc));
      final favDish = dishes.isNotEmpty ? dishes.first['item_name'] as String : '—';

      return {
        ...raw,
        'days_since_last_order': daysSince,
        'is_inactive_7d': daysSince != null && daysSince >= 7,
        'has_active_winback_discount': hasActiveWinback,
        'favorite_dish': favDish,
        'dishes_eaten': dishes,
        'dishes_summary': dishes.take(4).map((e) => '${e['item_name']} (${e['qty_eaten']}x)').join(', '),
      };
    }

    final seenPhones = <String>{};
    final people = <Map<String, dynamic>>[];

    for (final c in customers) {
      final phone = (c['phone'] as String? ?? '').trim();
      seenPhones.add(phone);
      people.add(enrichPerson(c, dishesByPhone[phone] ?? []));
    }
    for (final entry in walkinPhones.entries) {
      if (seenPhones.contains(entry.key)) continue;
      people.add(enrichPerson(entry.value, dishesByPhone[entry.key] ?? []));
    }

    // Inactivity summary badges across all tracked customers
    final inactive7dCount = people.where((p) => p['days_since_last_order'] != null && asInt(p['days_since_last_order']) >= 7).length;
    final inactive14dCount = people.where((p) => p['days_since_last_order'] != null && asInt(p['days_since_last_order']) >= 14).length;
    final inactive30dCount = people.where((p) => p['days_since_last_order'] != null && asInt(p['days_since_last_order']) >= 30).length;
    final activeOffersCount = people.where((p) => p['has_active_winback_discount'] == true).length;

    // Apply search (name / phone / dish), dishFilter, inactiveDays, and orderType
    final q = (search ?? '').trim().toLowerCase();
    final df = (dishFilter ?? '').trim().toLowerCase();
    final ot = (orderType ?? '').trim().toLowerCase();
    final filtered = people.where((p) {
      final dishes = (p['dishes_eaten'] as List).cast<Map<String, dynamic>>();
      if (q.isNotEmpty) {
        final matchName = (p['full_name'] as String? ?? '').toLowerCase().contains(q);
        final matchPhone = (p['phone'] as String? ?? '').toLowerCase().contains(q);
        final matchDish = dishes.any((d) => (d['item_name'] as String).toLowerCase().contains(q));
        if (!matchName && !matchPhone && !matchDish) return false;
      }
      if (df.isNotEmpty) {
        final matchDish = dishes.any((d) => (d['item_name'] as String).toLowerCase().contains(df));
        if (!matchDish) return false;
      }
      if (inactiveDays != null && inactiveDays > 0) {
        final d = p['days_since_last_order'];
        if (d == null || asInt(d) < inactiveDays) return false;
      }
      if (ot.isNotEmpty && ot != 'all') {
        if (ot == 'takeaway') {
          if (asInt(p['takeaway_orders_count']) <= 0 && (p['last_order_type']?.toString() ?? '') != 'takeaway') {
            return false;
          }
        } else if ((p['last_order_type']?.toString() ?? '') != ot) {
          return false;
        }
      }
      return true;
    }).toList();

    int cmp(Map<String, dynamic> a, Map<String, dynamic> b) {
      int r;
      switch (sortBy) {
        case 'phone':
          r = (a['phone'] as String? ?? '').compareTo(b['phone'] as String? ?? '');
          break;
        case 'dish':
          r = (a['favorite_dish'] as String? ?? '').toLowerCase().compareTo((b['favorite_dish'] as String? ?? '').toLowerCase());
          break;
        case 'name':
          r = (a['full_name'] as String? ?? '').toLowerCase().compareTo((b['full_name'] as String? ?? '').toLowerCase());
          break;
        case 'total_visits':
          r = asInt(a['order_count']).compareTo(asInt(b['order_count']));
          break;
        case 'last_visit':
          r = (a['last_visit_at']?.toString() ?? '').compareTo(b['last_visit_at']?.toString() ?? '');
          break;
        case 'inactive_days':
          final da = a['days_since_last_order'] == null ? -1 : asInt(a['days_since_last_order']);
          final dbVal = b['days_since_last_order'] == null ? -1 : asInt(b['days_since_last_order']);
          r = da.compareTo(dbVal);
          break;
        case 'total_spent':
        default:
          r = asInt(a['total_spent_paisa']).compareTo(asInt(b['total_spent_paisa']));
          break;
      }
      return ascending ? r : -r;
    }

    filtered.sort(cmp);

    // Distinct dish catalog for quick filter dropdown
    final allDishes = dishRows.map((d) => d['item_name'] as String).toSet().toList()..sort();

    return {
      'total_people': filtered.length,
      'inactive_7d_count': inactive7dCount,
      'inactive_14d_count': inactive14dCount,
      'inactive_30d_count': inactive30dCount,
      'active_offers_count': activeOffersCount,
      'available_dishes': allDishes,
      'people': filtered.take(limit).toList(),
    };
  }
}
