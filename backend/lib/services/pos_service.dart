import 'dart:convert';
import 'package:postgres/postgres.dart';
import 'package:viola_shared/viola_shared.dart';
import '../auth/security.dart';
import '../db/database.dart';
import 'accounting_service.dart';
import 'inventory_service.dart';
import 'kpra_service.dart';
import 'printer_service.dart';
import 'realtime_hub.dart';

class PosService {
  final Database db;
  final SecurityService security;
  final AccountingService accounting;
  final InventoryService inventory;
  final KpraService kpra;
  final PrinterService printer;
  final RealtimeHub hub;

  PosService({
    required this.db,
    required this.security,
    required this.accounting,
    required this.inventory,
    required this.kpra,
    required this.printer,
    required this.hub,
  });

  Future<String> _nextOrderNumber(Session s) async {
    final row = await db.queryOne("SELECT nextval('order_number_seq') AS seq", session: s);
    final seq = asInt(row?['seq'], 1);
    final datePart = PktTime.formatDate(DateTime.now()).replaceAll('-', '').substring(2);
    return 'ORD-$datePart-${seq.toString().padLeft(4, '0')}';
  }

  Future<String> _nextInvoiceNumber(int branchId, Session s) async {
    final branch = await db.queryOne('SELECT code FROM branches WHERE id = @id',
        params: {'id': branchId}, session: s);
    final bcode = (branch?['code'] as String? ?? 'MAIN').toUpperCase();
    final row = await db.queryOne("SELECT nextval('invoice_number_seq') AS seq", session: s);
    final seq = asInt(row?['seq'], 1);
    final datePart = PktTime.formatDate(DateTime.now()).replaceAll('-', '').substring(2);
    return '$bcode-$datePart-${seq.toString().padLeft(5, '0')}';
  }

  Future<String> _nextKotNumber(Session s) async {
    final row = await db.queryOne("SELECT nextval('kot_number_seq') AS seq", session: s);
    final seq = asInt(row?['seq'], 1);
    final datePart = PktTime.formatDate(DateTime.now()).replaceAll('-', '').substring(2);
    return 'KOT-$datePart-${seq.toString().padLeft(4, '0')}';
  }

  /// Creates an order (from Counter POS, Waiter phone, or Phone call).
  Future<Map<String, dynamic>> createOrder({
    required int branchId,
    int? registerId,
    required String orderType, // dine_in | takeaway | pickup | delivery
    required String orderSource, // counter | waiter_app | phone
    int? tableId,
    int guestCount = 1,
    int? waiterUserId,
    String serverNo = '',
    int? customerId,
    String customerName = '',
    String customerPhone = '',
    String deliveryAddress = '',
    String notes = '',
    String punchComment = '',
    required List<Map<String, dynamic>> items,
    String? promoCode,
    int discountPaisa = 0,
    String discountReason = '',
    String? idempotencyKey,
    bool isOfflineOrigin = false,
    String? customCreatedAtIso,
    AuthUser? actor,
    bool startAsPendingReview = false,
  }) async {
    if (items.isEmpty) {
      throw const ApiException(400, 'Order must contain at least one item.');
    }
    if (discountPaisa < 0) {
      throw const ApiException(400, 'Discount cannot be negative.');
    }
    if (orderSource == 'online_menu' || startAsPendingReview) {
      throw const ApiException(
        410,
        'Customer self-ordering is turned off. Enter the order at the counter instead.',
      );
    }

    // Idempotency check
    if (idempotencyKey != null && idempotencyKey.isNotEmpty) {
      final existing = await db.queryOne(
        'SELECT id FROM orders WHERE idempotency_key = @k',
        params: {'k': idempotencyKey},
      );
      if (existing != null) {
        return getOrderById(asInt(existing['id']));
      }
    }

    final orderId = await db.runTx((tx) async {
      final branch = await db.queryOne('SELECT * FROM branches WHERE id = @id',
          params: {'id': branchId}, session: tx);
      if (branch == null) throw ApiException(404, 'Branch $branchId not found');
      final taxRate = asDouble(branch['tax_rate'], 16.0);

      // Find open shift if registerId provided
      int? shiftId;
      if (registerId != null) {
        final shift = await db.queryOne(
          "SELECT id FROM cashier_shifts WHERE register_id = @rid AND status = 'open' ORDER BY id DESC LIMIT 1",
          params: {'rid': registerId},
          session: tx,
        );
        if (shift != null) shiftId = asInt(shift['id']);
      }

      final orderNumber = await _nextOrderNumber(tx);
      final initialStatus = startAsPendingReview ? 'pending_review' : 'open';
      final createdAt = customCreatedAtIso != null ? DateTime.parse(customCreatedAtIso).toUtc() : DateTime.now().toUtc();
      final businessDate = PktTime.formatDate(createdAt);

      // Compute subtotal & build items
      var subtotalPaisa = 0;
      final preparedItems = <Map<String, dynamic>>[];

      for (final raw in items) {
        final menuItemId = asInt(raw['menu_item_id']);
        final variantId = raw['variant_id'] == null ? null : asInt(raw['variant_id']);
        final qty = asInt(raw['quantity'], 1);
        if (qty <= 0) throw const ApiException(400, 'Item quantity must be positive.');

        final menuItem = await db.queryOne('SELECT * FROM menu_items WHERE id = @id',
            params: {'id': menuItemId}, session: tx);
        if (menuItem == null) throw ApiException(404, 'Menu item $menuItemId not found');
        if (menuItem['is_sold_out'] == true && !isOfflineOrigin) {
          throw ApiException(400, 'Item "${menuItem['name']}" is currently sold out.');
        }

        var unitPrice = asInt(menuItem['base_price_paisa']);
        var variantName = '';
        if (variantId != null) {
          final variant = await db.queryOne('SELECT * FROM menu_variants WHERE id = @id',
              params: {'id': variantId}, session: tx);
          if (variant != null) {
            if (variant['is_sold_out'] == true && !isOfflineOrigin) {
              throw ApiException(400, '"${menuItem['name']} (${variant['name']})" is currently sold out.');
            }
            unitPrice += asInt(variant['price_delta_paisa']);
            variantName = variant['name'] as String;
          }
        }

        // Modifiers
        var modPrice = 0;
        final modDetails = <Map<String, dynamic>>[];
        final modIds = (raw['modifier_ids'] as List<dynamic>? ?? []).map((e) => asInt(e)).toList();
        for (final mid in modIds) {
          final mod = await db.queryOne('SELECT * FROM menu_modifiers WHERE id = @id',
              params: {'id': mid}, session: tx);
          if (mod != null) {
            final mp = asInt(mod['price_paisa']);
            modPrice += mp;
            modDetails.add({'id': mid, 'name': mod['name'], 'price_paisa': mp});
          }
        }

        // Check offline price conflict if client sent expected_unit_price_paisa
        if (isOfflineOrigin && raw['expected_unit_price_paisa'] != null) {
          final expected = asInt(raw['expected_unit_price_paisa']);
          if (expected != unitPrice) {
            await db.execute(
              '''
              INSERT INTO offline_sync_conflicts (
                branch_id, register_id, client_idempotency_key, conflict_type, summary, payload_json
              ) VALUES (@bid, @rid, @ikey, 'price_mismatch', @sum, CAST(@pjson AS JSONB))
              ''',
              params: {
                'bid': branchId,
                'rid': registerId,
                'ikey': idempotencyKey ?? orderNumber,
                'sum': 'Offline price ${Money(expected)} differed from current menu price ${Money(unitPrice)} for ${menuItem['name']}',
                'pjson': jsonEncode(raw),
              },
              session: tx,
            );
            unitPrice = expected;
          }
        }

        final lineTotal = (unitPrice + modPrice) * qty;
        subtotalPaisa += lineTotal;
        preparedItems.add({
          'menu_item_id': menuItemId,
          'variant_id': variantId,
          'item_name': menuItem['name'],
          'variant_name': variantName,
          'quantity': qty,
          'unit_price_paisa': unitPrice,
          'modifiers_price_paisa': modPrice,
          'line_total_paisa': lineTotal,
          'modifiers_json': jsonEncode(modDetails),
          'notes': (raw['notes'] as String? ?? '').trim(),
          'guest_label': (raw['guest_label'] as String? ?? 'Guest 1').trim(),
          'kitchen_station': menuItem['kitchen_station'] as String? ?? 'espresso_bar',
        });
      }

      // Apply promo code if given
      var effectiveDiscount = discountPaisa;
      if (promoCode != null && promoCode.trim().isNotEmpty) {
        final promo = await db.queryOne(
          'SELECT * FROM promotions WHERE UPPER(code) = UPPER(@c) AND is_active = TRUE',
          params: {'c': promoCode.trim()},
          session: tx,
        );
        if (promo != null && subtotalPaisa >= asInt(promo['min_order_paisa'])) {
          if (promo['discount_type'] == 'percent') {
            final pct = asInt(promo['discount_value']) / 100.0;
            effectiveDiscount += Money(subtotalPaisa).percent(pct).paisa;
          } else {
            effectiveDiscount += asInt(promo['discount_value']);
          }
        }
      }
      if (effectiveDiscount > subtotalPaisa) effectiveDiscount = subtotalPaisa;

      final taxablePaisa = subtotalPaisa - effectiveDiscount;
      final taxPaisa = Money(taxablePaisa).percent(taxRate).paisa;
      final totalPaisa = taxablePaisa + taxPaisa;

      final effectiveWaiterId = waiterUserId ?? actor?.id;
      final effectiveServerNo = serverNo.trim().isNotEmpty
          ? serverNo.trim()
          : (actor?.serverCode.isNotEmpty == true ? actor!.serverCode : (actor?.username ?? ''));
      final effectivePunchComment = punchComment.trim().isNotEmpty ? punchComment.trim() : notes.trim();

      // Auto-link or auto-create customer when phone number is entered on Takeaway/Counter/Any order
      // so every person's phone, name, and eating history is tracked for 7-day inactivity & win-back discounts!
      var resolvedCustomerId = customerId;
      var resolvedCustomerName = customerName.trim();
      final trimmedPhone = customerPhone.trim();
      if (resolvedCustomerId == null && trimmedPhone.isNotEmpty) {
        final existingCust = await db.queryOne(
          '''
          SELECT id, full_name FROM customers
          WHERE phone = @ph
             OR (NULLIF(regexp_replace(phone, '[^0-9]', '', 'g'), '') IS NOT NULL
                 AND regexp_replace(phone, '[^0-9]', '', 'g') = regexp_replace(@ph, '[^0-9]', '', 'g'))
          LIMIT 1
          ''',
          params: {'ph': trimmedPhone},
          session: tx,
        );
        if (existingCust != null) {
          resolvedCustomerId = asInt(existingCust['id']);
          if (resolvedCustomerName.isEmpty) {
            resolvedCustomerName = (existingCust['full_name'] as String? ?? '').trim();
          }
        } else {
          final createdCust = await db.queryOne(
            '''
            INSERT INTO customers (business_id, full_name, phone)
            VALUES (@bid, @fn, @ph)
            ON CONFLICT (phone) DO UPDATE SET updated_at = NOW()
            RETURNING id, full_name
            ''',
            params: {
              'bid': asInt(branch['business_id'], 1),
              'fn': resolvedCustomerName.isNotEmpty ? resolvedCustomerName : trimmedPhone,
              'ph': trimmedPhone,
            },
            session: tx,
          );
          if (createdCust != null) {
            resolvedCustomerId = asInt(createdCust['id']);
            if (resolvedCustomerName.isEmpty) {
              resolvedCustomerName = (createdCust['full_name'] as String? ?? '').trim();
            }
          }
        }
      }

      final ord = await db.queryOne(
        '''
        INSERT INTO orders (
          branch_id, register_id, shift_id, order_number, order_type, order_source,
          status, table_id, guest_count, customer_id, customer_name, customer_phone,
          delivery_address, waiter_user_id, server_no, punch_comment, subtotal_paisa, discount_paisa,
          discount_reason, promo_code, tax_rate, tax_paisa, total_paisa, notes,
          idempotency_key, is_offline_origin, business_date, created_at
        ) VALUES (
          @bid, @rid, @sid, @ono, @otype, @osrc,
          @st, @tid, @gcnt, @cid, @cname, @cphone,
          @daddr, @wuid, @srvno, @pcomm, @sub, @disc,
          @dreason, @pcode, @trate, @tax, @tot, @notes,
          @ikey, @off, CAST(@bdate AS DATE), CAST(@cat AS TIMESTAMPTZ)
        ) RETURNING id
        ''',
        params: {
          'bid': branchId,
          'rid': registerId,
          'sid': shiftId,
          'ono': orderNumber,
          'otype': orderType,
          'osrc': orderSource,
          'st': initialStatus,
          'tid': tableId,
          'gcnt': guestCount.clamp(1, 500),
          'cid': resolvedCustomerId,
          'cname': resolvedCustomerName,
          'cphone': trimmedPhone,
          'daddr': deliveryAddress,
          'wuid': effectiveWaiterId,
          'srvno': effectiveServerNo,
          'pcomm': effectivePunchComment,
          'sub': subtotalPaisa,
          'disc': effectiveDiscount,
          'dreason': discountReason,
          'pcode': promoCode ?? '',
          'trate': taxRate,
          'tax': taxPaisa,
          'tot': totalPaisa,
          'notes': notes,
          'ikey': idempotencyKey,
          'off': isOfflineOrigin,
          'bdate': businessDate,
          'cat': createdAt.toIso8601String(),
        },
        session: tx,
      );
      final newOrderId = asInt(ord!['id']);

      for (final pi in preparedItems) {
        await db.execute(
          '''
          INSERT INTO order_items (
            order_id, menu_item_id, variant_id, item_name, variant_name, quantity,
            unit_price_paisa, modifiers_price_paisa, line_total_paisa, modifiers_json,
            notes, guest_label, kitchen_station, kitchen_status, sent_to_kitchen_at
          ) VALUES (
            @oid, @menu_item_id, @variant_id, @item_name, @variant_name, @quantity,
            @unit_price_paisa, @modifiers_price_paisa, @line_total_paisa, CAST(@modifiers_json AS JSONB),
            @notes, @guest_label, @kitchen_station, 'new', CAST(@sent_at AS TIMESTAMPTZ)
          )
          ''',
          params: {'oid': newOrderId, 'sent_at': createdAt.toIso8601String(), ...pi},
          session: tx,
        );
      }

      if (tableId != null && !startAsPendingReview) {
        await db.execute(
          "UPDATE dining_tables SET status = 'occupied', current_order_id = @oid WHERE id = @tid",
          params: {'oid': newOrderId, 'tid': tableId},
          session: tx,
        );
      }

      if (actor != null) {
        await security.logAudit(
          db: db,
          branchId: branchId,
          actorUserId: actor.id,
          action: 'order.punch',
          entityType: 'order',
          entityId: newOrderId.toString(),
          reason: effectivePunchComment.isEmpty ? 'Order punched' : effectivePunchComment,
          after: {
            'order_number': orderNumber,
            'table_id': tableId,
            'server_no': effectiveServerNo,
            'guest_count': guestCount,
            'total_paisa': totalPaisa,
          },
          session: tx,
        );
      }

      return newOrderId;
    });

    final fullOrder = await getOrderById(orderId);
    hub.broadcast(startAsPendingReview ? 'qr_order.new' : 'order.created', fullOrder);
    return fullOrder;
  }

  Future<Map<String, dynamic>> addItemsToOrder({
    required int orderId,
    required List<Map<String, dynamic>> items,
    String punchComment = '',
    required AuthUser actor,
  }) async {
    if (items.isEmpty) {
      throw const ApiException(400, 'Provide at least one item to add.');
    }
    await db.runTx((tx) async {
      final order = await db.queryOne('SELECT * FROM orders WHERE id = @id FOR UPDATE',
          params: {'id': orderId}, session: tx);
      if (order == null) throw const ApiException(404, 'Order not found');
      if (order['status'] == 'completed' || order['status'] == 'voided') {
        throw const ApiException(400, 'Cannot modify a finalized order.');
      }

      for (final raw in items) {
        final menuItemId = asInt(raw['menu_item_id']);
        final variantId = raw['variant_id'] == null ? null : asInt(raw['variant_id']);
        final qty = asInt(raw['quantity'], 1);
        if (qty <= 0) throw const ApiException(400, 'Item quantity must be positive.');
        final menuItem = await db.queryOne('SELECT * FROM menu_items WHERE id = @id',
            params: {'id': menuItemId}, session: tx);
        if (menuItem == null) throw ApiException(404, 'Menu item $menuItemId not found');
        if (menuItem['is_sold_out'] == true) {
          throw ApiException(400, 'Item "${menuItem['name']}" is sold out.');
        }

        var unitPrice = asInt(menuItem['base_price_paisa']);
        var variantName = '';
        if (variantId != null) {
          final v = await db.queryOne('SELECT * FROM menu_variants WHERE id = @id',
              params: {'id': variantId}, session: tx);
          if (v != null) {
            if (v['is_sold_out'] == true) {
              throw ApiException(400, '"${menuItem['name']} (${v['name']})" is sold out.');
            }
            unitPrice += asInt(v['price_delta_paisa']);
            variantName = v['name'] as String;
          }
        }

        var modPrice = 0;
        final modDetails = <Map<String, dynamic>>[];
        for (final mid in (raw['modifier_ids'] as List<dynamic>? ?? []).map((e) => asInt(e))) {
          final mod = await db.queryOne('SELECT * FROM menu_modifiers WHERE id = @id',
              params: {'id': mid}, session: tx);
          if (mod != null) {
            final mp = asInt(mod['price_paisa']);
            modPrice += mp;
            modDetails.add({'id': mid, 'name': mod['name'], 'price_paisa': mp});
          }
        }
        final lineTotal = (unitPrice + modPrice) * qty;

        await db.execute(
          '''
          INSERT INTO order_items (
            order_id, menu_item_id, variant_id, item_name, variant_name, quantity,
            unit_price_paisa, modifiers_price_paisa, line_total_paisa, modifiers_json,
            notes, guest_label, kitchen_station, kitchen_status
          ) VALUES (
            @oid, @mid, @vid, @iname, @vname, @qty,
            @uprice, @mprice, @ltot, CAST(@mjson AS JSONB),
            @notes, @glabel, @station, 'new'
          )
          ''',
          params: {
            'oid': orderId,
            'mid': menuItemId,
            'vid': variantId,
            'iname': menuItem['name'],
            'vname': variantName,
            'qty': qty,
            'uprice': unitPrice,
            'mprice': modPrice,
            'ltot': lineTotal,
            'mjson': jsonEncode(modDetails),
            'notes': (raw['notes'] as String? ?? '').trim(),
            'glabel': (raw['guest_label'] as String? ?? 'Guest 1').trim(),
            'station': menuItem['kitchen_station'] as String? ?? 'espresso_bar',
          },
          session: tx,
        );
      }

      if (punchComment.trim().isNotEmpty) {
        await db.execute(
          "UPDATE orders SET punch_comment = CASE WHEN punch_comment = '' THEN @pc ELSE punch_comment || ' | ' || @pc END WHERE id = @id",
          params: {'pc': punchComment.trim(), 'id': orderId},
          session: tx,
        );
      }

      await _recalculateOrderTotals(orderId, tx);

      await security.logAudit(
        db: db,
        branchId: asInt(order['branch_id']),
        actorUserId: actor.id,
        action: 'order.punch_more',
        entityType: 'order',
        entityId: orderId.toString(),
        reason: punchComment.trim().isEmpty ? 'Punched ${items.length} additional item line(s)' : punchComment.trim(),
        after: {'order_number': order['order_number'], 'added_lines': items.length},
        session: tx,
      );
    });

    final updated = await getOrderById(orderId);
    hub.broadcast('order.updated', updated);
    return updated;
  }

  /// Recalculates active subtotal, tax, and total for an order from active `order_items`.
  Future<void> _recalculateOrderTotals(int orderId, Session tx) async {
    final order = await db.queryOne('SELECT discount_paisa, tax_rate FROM orders WHERE id = @id',
        params: {'id': orderId}, session: tx);
    if (order == null) return;
    final subRow = await db.queryOne(
      "SELECT COALESCE(SUM(line_total_paisa), 0)::BIGINT AS sub FROM order_items WHERE order_id = @id AND COALESCE(item_status, 'active') = 'active'",
      params: {'id': orderId},
      session: tx,
    );
    final newSubtotal = asInt(subRow?['sub']);
    final disc = asInt(order['discount_paisa']).clamp(0, newSubtotal);
    final taxable = (newSubtotal - disc).clamp(0, newSubtotal);
    final tax = Money(taxable).percent(asDouble(order['tax_rate'], 16.0)).paisa;
    final total = taxable + tax;

    await db.execute(
      '''
      UPDATE orders
      SET subtotal_paisa = @sub, discount_paisa = @disc, tax_paisa = @tax, total_paisa = @tot, updated_at = NOW()
      WHERE id = @id
      ''',
      params: {'sub': newSubtotal, 'disc': disc, 'tax': tax, 'tot': total, 'id': orderId},
      session: tx,
    );
  }

  /// Prints Kitchen Order Tickets (KOT) for all unprinted active items (grouped by station)
  /// and marks them `kot_printed = TRUE` so post-KOT changes require Manager PIN + Made/Unmade + Comment!
  Future<Map<String, dynamic>> printOrderKot({
    required int orderId,
    bool reprintAll = false,
    required AuthUser actor,
  }) async {
    security.requirePermission(actor, Permissions.posOperate);
    final full = await getOrderById(orderId);
    final allItems = (full['items'] as List<dynamic>).cast<Map<String, dynamic>>();
    final targetItems = allItems.where((it) {
      if ((it['item_status'] as String? ?? 'active') != 'active') return false;
      return reprintAll || it['kot_printed'] != true;
    }).toList();

    if (targetItems.isEmpty) {
      throw const ApiException(400, 'All active items on this order already have a printed KOT.');
    }

    final byStation = <String, List<Map<String, dynamic>>>{};
    for (final it in targetItems) {
      final st = (it['kitchen_station'] as String?) ?? 'hot_kitchen';
      byStation.putIfAbsent(st, () => []).add(it);
    }

    final kotNumber = await db.runTx((tx) async {
      final kno = await _nextKotNumber(tx);
      for (final it in targetItems) {
        await db.execute(
          '''
          UPDATE order_items
          SET kot_printed = TRUE,
              kot_printed_at = COALESCE(kot_printed_at, NOW()),
              kot_number = CASE WHEN kot_number = '' THEN @kno ELSE kot_number END
          WHERE id = @id
          ''',
          params: {'kno': kno, 'id': asInt(it['id'])},
          session: tx,
        );
      }
      await security.logAudit(
        db: db,
        branchId: asInt(full['branch_id']),
        actorUserId: actor.id,
        action: 'order.kot_print',
        entityType: 'order',
        entityId: orderId.toString(),
        reason: 'Printed KOT $kno (${targetItems.length} items)',
        after: {'kot_number': kno, 'item_count': targetItems.length},
        session: tx,
      );
      return kno;
    });

    final jobs = <Map<String, dynamic>>[];
    for (final entry in byStation.entries) {
      final text = printer.formatKitchenTicket(
        order: full,
        stationItems: entry.value,
        station: entry.key,
        kotNumber: kotNumber,
      );
      final job = await printer.dispatchPrintJob(
        branchId: asInt(full['branch_id']),
        orderId: orderId,
        jobType: 'kitchen_ticket',
        payloadText: text,
      );
      jobs.add(job);
    }

    final updated = await getOrderById(orderId);
    hub.broadcast('order.kot_printed', updated);
    return {
      'kot_number': kotNumber,
      'order': updated,
      'print_jobs': jobs,
    };
  }

  /// Enforces the exact Viola Violation & Replacement workflow:
  /// 1. Non-KOT printed item: Cashier/Manager allowed directly (decrement down to 0 removes cleanly).
  /// 2. After KOT printed: ONLY Manager/Owner PIN approved, MUST specify `made` or `unmade` + mandatory `comment`.
  ///    - If `made`: deducts recipe ingredients (e.g. Pizza cheese/dough) into Wastage + Waste Journal + Violation log!
  ///    - Optional `replacementItem`: adds replacement (e.g. Steak) into the SAME order seamlessly!
  Future<Map<String, dynamic>> modifyOrViolateOrderItem({
    required int orderId,
    required int orderItemId,
    required int newQuantity, // 0 = cancel/violate full item, >0 = reduce quantity
    String madeStatus = 'unmade', // made | unmade (required when kot_printed == true)
    String comment = '',
    Map<String, dynamic>? replacementItem, // optional {menu_item_id, variant_id, quantity, notes}
    String? managerUsername,
    String? managerPin,
    required AuthUser actor,
  }) async {
    security.requirePermission(actor, Permissions.posOperate);
    if (newQuantity < 0) throw const ApiException(400, 'Quantity cannot be negative.');

    final out = await db.runTx((tx) async {
      final order = await db.queryOne('SELECT * FROM orders WHERE id = @id FOR UPDATE',
          params: {'id': orderId}, session: tx);
      if (order == null) throw const ApiException(404, 'Order not found');
      if (order['status'] == 'completed' || order['status'] == 'voided') {
        throw const ApiException(400, 'Cannot modify items on a finalized order; use Refund instead.');
      }

      final item = await db.queryOne(
        'SELECT * FROM order_items WHERE id = @iid AND order_id = @oid FOR UPDATE',
        params: {'iid': orderItemId, 'oid': orderId},
        session: tx,
      );
      if (item == null) throw const ApiException(404, 'Order item not found');
      if ((item['item_status'] as String? ?? 'active') != 'active') {
        throw const ApiException(400, 'Order item is already cancelled or violated.');
      }

      final oldQty = asInt(item['quantity']);
      final kotPrinted = item['kot_printed'] == true;
      final branchId = asInt(order['branch_id']);

      // Rule 1: Non-KOT printed -> Cashier allowed directly (can reduce to 0 cleanly!)
      if (!kotPrinted) {
        if (newQuantity == 0) {
          await db.execute(
            "UPDATE order_items SET quantity = 0, line_total_paisa = 0, item_status = 'cancelled', violation_reason = @c WHERE id = @id",
            params: {'c': comment.trim(), 'id': orderItemId},
            session: tx,
          );
        } else {
          final perUnit = asInt(item['unit_price_paisa']) + asInt(item['modifiers_price_paisa']);
          await db.execute(
            'UPDATE order_items SET quantity = @q, line_total_paisa = @lt WHERE id = @id',
            params: {'q': newQuantity, 'lt': perUnit * newQuantity, 'id': orderItemId},
            session: tx,
          );
        }
        await _recalculateOrderTotals(orderId, tx);
        await security.logAudit(
          db: db,
          branchId: branchId,
          actorUserId: actor.id,
          action: 'order_item.pre_kot_modify',
          entityType: 'order_item',
          entityId: orderItemId.toString(),
          reason: comment.trim().isEmpty ? 'Pre-KOT item adjustment' : comment.trim(),
          before: {'item': item['item_name'], 'quantity': oldQty, 'kot_printed': false},
          after: {'item': item['item_name'], 'quantity': newQuantity},
          session: tx,
        );
        return {'violation': null, 'kot_was_printed': false};
      }

      // Rule 2: After KOT printed -> ONLY Manager/Owner approval, mandatory made/unmade, mandatory comment!
      if (comment.trim().isEmpty) {
        throw const ApiException(400, 'Comment / reason is mandatory for post-KOT violation or cancellation.');
      }
      final normalizedMade = madeStatus.trim().toLowerCase();
      if (normalizedMade != 'made' && normalizedMade != 'unmade') {
        throw const ApiException(400, 'Select whether the item was "made" or "unmade" in the kitchen.');
      }

      int approvedBy;
      try {
        approvedBy = await security.requireManagerApproval(
          db: db,
          actor: actor,
          managerUsername: managerUsername,
          managerPin: managerPin,
          session: tx,
        );
      } catch (e) {
        // Log suspicious unauthorized post-KOT cancellation attempt outside rollback risk
        await security.recordSecurityIncident(
          db: db,
          branchId: branchId,
          actorUserId: actor.id,
          actorUsername: actor.username,
          incidentType: 'post_kot_violation',
          severity: 'high',
          title: 'Unauthorized Post-KOT Violation Attempt',
          description: '${actor.fullName} tried to violate printed KOT item "${item['item_name']}" on ${order['order_number']} without valid Manager PIN.',
          entityType: 'order',
          entityId: orderId.toString(),
          amountPaisa: asInt(item['line_total_paisa']),
        );
        rethrow;
      }

      final removedQty = (oldQty - newQuantity).clamp(1, oldQty);
      final perUnit = asInt(item['unit_price_paisa']) + asInt(item['modifiers_price_paisa']);
      final violatedValue = perUnit * removedQty;

      // If MADE: deduct exact recipe ingredients (e.g. Pizza cheese/dough) into Wastage!
      var wastedIngredients = <Map<String, dynamic>>[];
      var wasteCost = 0;
      if (normalizedMade == 'made') {
        final w = await inventory.deductViolationWasteForItem(
          branchId: branchId,
          orderId: orderId,
          orderNumber: order['order_number'] as String,
          menuItemId: asInt(item['menu_item_id']),
          variantId: item['variant_id'] == null ? null : asInt(item['variant_id']),
          quantity: removedQty,
          itemName: item['item_name'] as String,
          comment: comment.trim(),
          actorUserId: approvedBy,
          session: tx,
        );
        wastedIngredients = w.wastedIngredients;
        wasteCost = w.totalCostPaisa;
      }

      // Optional replacement item (e.g., Steak in the SAME order!)
      int? replacementOrderItemId;
      String replacementItemName = '';
      if (replacementItem != null) {
        final repMenuId = asInt(replacementItem['menu_item_id']);
        final repVarId = replacementItem['variant_id'] == null ? null : asInt(replacementItem['variant_id']);
        final repQty = asInt(replacementItem['quantity'], 1);
        if (repQty <= 0) throw const ApiException(400, 'Replacement item quantity must be positive.');
        final repMenu = await db.queryOne('SELECT * FROM menu_items WHERE id = @id',
            params: {'id': repMenuId}, session: tx);
        if (repMenu == null) throw ApiException(404, 'Replacement menu item $repMenuId not found');

        var repPrice = asInt(repMenu['base_price_paisa']);
        var repVarName = '';
        if (repVarId != null) {
          final v = await db.queryOne('SELECT * FROM menu_variants WHERE id = @id',
              params: {'id': repVarId}, session: tx);
          if (v != null) {
            repPrice += asInt(v['price_delta_paisa']);
            repVarName = v['name'] as String;
          }
        }
        replacementItemName = repVarName.isEmpty ? repMenu['name'] as String : '${repMenu['name']} ($repVarName)';
        final repRow = await db.queryOne(
          '''
          INSERT INTO order_items (
            order_id, menu_item_id, variant_id, item_name, variant_name, quantity,
            unit_price_paisa, modifiers_price_paisa, line_total_paisa, modifiers_json,
            notes, guest_label, kitchen_station, kitchen_status
          ) VALUES (
            @oid, @mid, @vid, @iname, @vname, @qty,
            @uprice, 0, @ltot, '[]'::JSONB,
            @notes, @glabel, @station, 'new'
          ) RETURNING id
          ''',
          params: {
            'oid': orderId,
            'mid': repMenuId,
            'vid': repVarId,
            'iname': repMenu['name'],
            'vname': repVarName,
            'qty': repQty,
            'uprice': repPrice,
            'ltot': repPrice * repQty,
            'notes': (replacementItem['notes'] as String? ?? 'Replaced ${item['item_name']}: ${comment.trim()}').trim(),
            'glabel': item['guest_label'] as String? ?? 'Guest 1',
            'station': repMenu['kitchen_station'] as String? ?? 'hot_kitchen',
          },
          session: tx,
        );
        replacementOrderItemId = asInt(repRow!['id']);
      }

      if (newQuantity == 0) {
        await db.execute(
          '''
          UPDATE order_items
          SET item_status = @st,
              violation_type = @vt,
              violation_reason = @vr,
              violated_by_user_id = @vby,
              violation_approved_by = @vapp,
              replaced_by_item_id = @rep
          WHERE id = @id
          ''',
          params: {
            'st': replacementOrderItemId != null ? 'violated_replaced' : 'cancelled',
            'vt': normalizedMade,
            'vr': comment.trim(),
            'vby': actor.id,
            'vapp': approvedBy,
            'rep': replacementOrderItemId,
            'id': orderItemId,
          },
          session: tx,
        );
      } else {
        await db.execute(
          '''
          UPDATE order_items
          SET quantity = @q,
              line_total_paisa = @lt,
              violation_type = @vt,
              violation_reason = @vr,
              violated_by_user_id = @vby,
              violation_approved_by = @vapp
          WHERE id = @id
          ''',
          params: {
            'q': newQuantity,
            'lt': perUnit * newQuantity,
            'vt': normalizedMade,
            'vr': comment.trim(),
            'vby': actor.id,
            'vapp': approvedBy,
            'id': orderItemId,
          },
          session: tx,
        );
      }

      final violRow = await db.queryOne(
        '''
        INSERT INTO order_item_violations (
          branch_id, order_id, order_item_id, menu_item_id, variant_id, item_name,
          quantity_violated, item_value_paisa, kot_was_printed, made_status, comment,
          replacement_order_item_id, replacement_item_name, wasted_ingredients_json,
          waste_cost_paisa, actor_user_id, approved_by_user_id
        ) VALUES (
          @bid, @oid, @oiid, @mid, @vid, @iname,
          @qv, @ival, TRUE, @ms, @comm,
          @repid, @repname, CAST(@wjson AS JSONB),
          @wcost, @uid, @app
        ) RETURNING *
        ''',
        params: {
          'bid': branchId,
          'oid': orderId,
          'oiid': orderItemId,
          'mid': asInt(item['menu_item_id']),
          'vid': item['variant_id'] == null ? null : asInt(item['variant_id']),
          'iname': item['item_name'],
          'qv': removedQty,
          'ival': violatedValue,
          'ms': normalizedMade,
          'comm': comment.trim(),
          'repid': replacementOrderItemId,
          'repname': replacementItemName,
          'wjson': jsonEncode(wastedIngredients),
          'wcost': wasteCost,
          'uid': actor.id,
          'app': approvedBy,
        },
        session: tx,
      );

      await _recalculateOrderTotals(orderId, tx);

      await security.logAudit(
        db: db,
        branchId: branchId,
        actorUserId: actor.id,
        approvedByUserId: approvedBy,
        action: 'order_item.violation_$normalizedMade',
        entityType: 'order_item',
        entityId: orderItemId.toString(),
        reason: comment.trim(),
        before: {'item': item['item_name'], 'quantity': oldQty, 'kot_printed': true},
        after: {
          'new_quantity': newQuantity,
          'made_status': normalizedMade,
          'replaced_with': replacementItemName,
          'waste_cost_paisa': wasteCost,
        },
        session: tx,
      );

      return {'violation': violRow, 'kot_was_printed': true, 'wasted_ingredients': wastedIngredients};
    });

    final updated = await getOrderById(orderId);
    hub.broadcast('order.updated', updated);
    return {
      'order': updated,
      ...out,
    };
  }

  /// Calculates split-bill breakdown either evenly by guest count OR grouped by `guest_label` / item IDs.
  Future<Map<String, dynamic>> previewSplitBill({
    required int orderId,
    required String mode, // by_guest_even | by_guest_label | by_items
    int guestCount = 2,
    List<List<int>>? itemGroups,
  }) async {
    final order = await getOrderById(orderId);
    final total = Money(asInt(order['total_paisa']));
    final taxRate = asDouble(order['tax_rate'], 16.0);

    if (mode == 'by_guest_even') {
      final shares = total.splitEvenly(guestCount.clamp(2, 20));
      return {
        'order_id': orderId,
        'mode': mode,
        'total_paisa': total.paisa,
        'splits': List.generate(
          shares.length,
          (i) => {'label': 'Guest ${i + 1}', 'amount_paisa': shares[i].paisa},
        ),
      };
    }

    final items = (order['items'] as List<dynamic>).cast<Map<String, dynamic>>();
    if (mode == 'by_guest_label') {
      final grouped = <String, int>{};
      for (final it in items) {
        final label = (it['guest_label'] as String? ?? 'Guest 1');
        grouped[label] = (grouped[label] ?? 0) + asInt(it['line_total_paisa']);
      }
      final splits = <Map<String, dynamic>>[];
      var running = 0;
      final entries = grouped.entries.toList();
      for (var i = 0; i < entries.length; i++) {
        final sub = entries[i].value;
        var share = sub + Money(sub).percent(taxRate).paisa;
        if (i == entries.length - 1) {
          share = total.paisa - running; // Exact reconciliation!
        } else {
          running += share;
        }
        splits.add({'label': entries[i].key, 'subtotal_paisa': sub, 'amount_paisa': share});
      }
      return {'order_id': orderId, 'mode': mode, 'total_paisa': total.paisa, 'splits': splits};
    }

    // by_items
    final groups = itemGroups ?? [items.map((e) => asInt(e['id'])).toList()];
    final itemById = {for (final it in items) asInt(it['id']): it};
    final splits = <Map<String, dynamic>>[];
    var running = 0;
    for (var i = 0; i < groups.length; i++) {
      var sub = 0;
      for (final id in groups[i]) {
        sub += asInt(itemById[id]?['line_total_paisa']);
      }
      var share = sub + Money(sub).percent(taxRate).paisa;
      if (i == groups.length - 1) {
        share = total.paisa - running;
      } else {
        running += share;
      }
      splits.add({
        'label': 'Split ${i + 1}',
        'item_ids': groups[i],
        'subtotal_paisa': sub,
        'amount_paisa': share,
      });
    }
    return {'order_id': orderId, 'mode': mode, 'total_paisa': total.paisa, 'splits': splits};
  }

  /// Completes payment on an order (supports cash+change, card, JazzCash, EasyPaisa, loyalty points, split payments).
  /// Runs recipe stock deduction, double-entry accounting, loyalty points earn/redeem,
  /// KPRA RIMS invoice submission, and receipt printing!
  Future<Map<String, dynamic>> checkoutOrder({
    required int orderId,
    required List<Map<String, dynamic>> payments,
    int? registerId,
    int discountPaisa = 0,
    String discountReason = '',
    int redeemLoyaltyPoints = 0,
    int? customerId,
    bool printReceipt = true,
    int? receiptPrinterId,
    bool submitKpraImmediately = true,
    String? customCompletedAtIso,
    required AuthUser actor,
  }) async {
    security.requirePermission(actor, Permissions.posOperate);
    if (discountPaisa < 0) {
      throw const ApiException(400, 'Discount cannot be negative.');
    }
    if (discountPaisa > 0 && !actor.has(Permissions.posApplyDiscount)) {
      throw const ApiException(403, 'Cashier requires manager permission to apply manual discounts.');
    }

    final result = await db.runTx((tx) async {
      final order = await db.queryOne('SELECT * FROM orders WHERE id = @id FOR UPDATE',
          params: {'id': orderId}, session: tx);
      if (order == null) throw const ApiException(404, 'Order not found');
      if (order['status'] == 'completed') {
        // Idempotent return if already completed
        return {
          'order_id': orderId,
          'already_completed': true,
          'kpra_invoice_id': null,
        };
      }
      if (order['status'] == 'voided') {
        throw const ApiException(400, 'Cannot checkout a voided order.');
      }

      final branchId = asInt(order['branch_id']);
      final effectiveRegisterId = registerId ?? (order['register_id'] == null ? null : asInt(order['register_id']));
      final effectiveCustomerId = customerId ?? (order['customer_id'] == null ? null : asInt(order['customer_id']));

      // Active shift
      int? shiftId = order['shift_id'] == null ? null : asInt(order['shift_id']);
      if (shiftId == null && effectiveRegisterId != null) {
        final sh = await db.queryOne(
          "SELECT id FROM cashier_shifts WHERE register_id = @rid AND status = 'open' ORDER BY id DESC LIMIT 1",
          params: {'rid': effectiveRegisterId},
          session: tx,
        );
        if (sh != null) shiftId = asInt(sh['id']);
      }

      // Business rules for loyalty
      final biz = await db.queryOne(
        'SELECT b.* FROM businesses b JOIN branches br ON br.business_id = b.id WHERE br.id = @bid',
        params: {'bid': branchId},
        session: tx,
      );
      final earnPkrPerPt = asInt(biz?['loyalty_earn_pkr_per_point'], 100);
      final redeemPkrPerPt = asInt(biz?['loyalty_redeem_pkr_per_point'], 1);

      var totalDiscount = asInt(order['discount_paisa']) + discountPaisa;
      final subtotal = asInt(order['subtotal_paisa']);

      // Handle loyalty redemption if requested
      var redeemedPts = 0;
      var loyaltyDiscountPaisa = 0;
      if (redeemLoyaltyPoints > 0) {
        if (effectiveCustomerId == null) {
          throw const ApiException(400, 'Customer must be linked to redeem loyalty points.');
        }
        final cust = await db.queryOne('SELECT * FROM customers WHERE id = @id FOR UPDATE',
            params: {'id': effectiveCustomerId}, session: tx);
        if (cust == null) throw const ApiException(404, 'Customer not found');
        final availablePts = asInt(cust['loyalty_points']);
        if (redeemLoyaltyPoints > availablePts) {
          throw ApiException(400, 'Customer only has $availablePts loyalty points available.');
        }
        redeemedPts = redeemLoyaltyPoints;
        loyaltyDiscountPaisa = redeemedPts * redeemPkrPerPt * 100;
        totalDiscount += loyaltyDiscountPaisa;
      }
      if (totalDiscount > subtotal) totalDiscount = subtotal;

      final taxable = subtotal - totalDiscount;
      final taxRate = asDouble(order['tax_rate'], 16.0);
      final taxPaisa = Money(taxable).percent(taxRate).paisa;
      final totalPaisa = taxable + taxPaisa;

      // Validate payments cover total
      var totalPaidApplied = 0;
      var totalChange = 0;
      final normalizedPayments = <Map<String, dynamic>>[];
      var hasCardOrDigital = false;

      for (final p in payments) {
        final method = (p['payment_method'] as String? ?? 'cash').toLowerCase();
        final amount = asInt(p['amount_paisa']);
        final tendered = asInt(p['tendered_paisa'], amount);
        if (amount <= 0) continue;
        if (PaymentMethod.fromCode(method).kpraPaymentMode == 2) {
          hasCardOrDigital = true;
        }
        final chg = method == 'cash' && tendered > amount ? tendered - amount : 0;
        totalPaidApplied += amount;
        totalChange += chg;
        normalizedPayments.add({
          'payment_method': method,
          'amount_paisa': amount,
          'tendered_paisa': tendered,
          'change_paisa': chg,
          'reference_no': p['reference_no'] as String? ?? '',
          'guest_label': p['guest_label'] as String? ?? '',
        });
      }

      if (totalPaidApplied < totalPaisa) {
        throw ApiException(
          400,
          'Insufficient payment: paid ${Money(totalPaidApplied)} is less than total ${Money(totalPaisa)}.',
        );
      }

      // If overpaid in cash without explicit tendered, calculate change cleanly;
      // if non-cash only overpaid, cap/reject cleanly so accounting never becomes unbalanced!
      if (totalPaidApplied > totalPaisa) {
        final excess = totalPaidApplied - totalPaisa;
        final cashIdx = normalizedPayments.indexWhere((p) => p['payment_method'] == 'cash');
        if (cashIdx >= 0 && asInt(normalizedPayments[cashIdx]['amount_paisa']) >= excess) {
          normalizedPayments[cashIdx]['tendered_paisa'] = asInt(normalizedPayments[cashIdx]['amount_paisa']);
          normalizedPayments[cashIdx]['amount_paisa'] = asInt(normalizedPayments[cashIdx]['amount_paisa']) - excess;
          normalizedPayments[cashIdx]['change_paisa'] = asInt(normalizedPayments[cashIdx]['change_paisa']) + excess;
          totalChange += excess;
          totalPaidApplied = totalPaisa;
        } else {
          throw ApiException(
            400,
            'Non-cash payment (${Money(totalPaidApplied)}) cannot exceed bill total (${Money(totalPaisa)}).',
          );
        }
      }

      final completedAt = customCompletedAtIso != null
          ? DateTime.parse(customCompletedAtIso).toUtc()
          : DateTime.now().toUtc();
      final businessDate = PktTime.formatDate(completedAt);
      final invoiceNumber = (order['invoice_number'] as String?) ?? await _nextInvoiceNumber(branchId, tx);

      // Loyalty points earned on net total
      var earnedPts = 0;
      if (effectiveCustomerId != null && earnPkrPerPt > 0) {
        earnedPts = (totalPaisa ~/ 100) ~/ earnPkrPerPt;
      }

      // Update order record
      await db.execute(
        '''
        UPDATE orders
        SET status = 'completed',
            invoice_number = @inv,
            register_id = COALESCE(@rid, register_id),
            shift_id = COALESCE(@sid, shift_id),
            cashier_user_id = @cuid,
            customer_id = COALESCE(@cid, customer_id),
            discount_paisa = @disc,
            discount_reason = CASE WHEN @dreason != '' THEN @dreason ELSE discount_reason END,
            tax_paisa = @tax,
            total_paisa = @tot,
            paid_paisa = @paid,
            change_paisa = @chg,
            loyalty_points_earned = @lpe,
            loyalty_points_redeemed = @lpr,
            business_date = CAST(@bdate AS DATE),
            completed_at = CAST(@cat AS TIMESTAMPTZ),
            updated_at = NOW()
        WHERE id = @id
        ''',
        params: {
          'id': orderId,
          'inv': invoiceNumber,
          'rid': effectiveRegisterId,
          'sid': shiftId,
          'cuid': actor.id,
          'cid': effectiveCustomerId,
          'disc': totalDiscount,
          'dreason': discountReason,
          'tax': taxPaisa,
          'tot': totalPaisa,
          'paid': totalPaidApplied,
          'chg': totalChange,
          'lpe': earnedPts,
          'lpr': redeemedPts,
          'bdate': businessDate,
          'cat': completedAt.toIso8601String(),
        },
        session: tx,
      );

      // Record payment lines
      for (final p in normalizedPayments) {
        await db.execute(
          '''
          INSERT INTO order_payments (
            order_id, shift_id, payment_method, amount_paisa, tendered_paisa,
            change_paisa, reference_no, guest_label, recorded_by_user_id, created_at
          ) VALUES (
            @oid, @sid, @pm, @amt, @tend, @chg, @ref, @glabel, @uid, CAST(@cat AS TIMESTAMPTZ)
          )
          ''',
          params: {
            'oid': orderId,
            'sid': shiftId,
            'pm': p['payment_method'],
            'amt': p['amount_paisa'],
            'tend': p['tendered_paisa'],
            'chg': p['change_paisa'],
            'ref': p['reference_no'],
            'glabel': p['guest_label'],
            'uid': actor.id,
            'cat': completedAt.toIso8601String(),
          },
          session: tx,
        );
      }

      // Free table if dine-in
      if (order['table_id'] != null) {
        await db.execute(
          "UPDATE dining_tables SET status = 'available', current_order_id = NULL WHERE id = @tid AND current_order_id = @oid",
          params: {'tid': asInt(order['table_id']), 'oid': orderId},
          session: tx,
        );
      }

      // Update customer loyalty balance
      if (effectiveCustomerId != null) {
        final cust = await db.queryOne('SELECT loyalty_points FROM customers WHERE id = @id FOR UPDATE',
            params: {'id': effectiveCustomerId}, session: tx);
        var bal = asInt(cust?['loyalty_points']);
        if (redeemedPts > 0) {
          bal -= redeemedPts;
          await db.execute(
            '''
            INSERT INTO loyalty_transactions (customer_id, order_id, transaction_type, points_delta, balance_after, description, actor_user_id)
            VALUES (@cid, @oid, 'redeem', @delta, @bal, @desc, @uid)
            ''',
            params: {
              'cid': effectiveCustomerId,
              'oid': orderId,
              'delta': -redeemedPts,
              'bal': bal,
              'desc': 'Redeemed on invoice $invoiceNumber',
              'uid': actor.id,
            },
            session: tx,
          );
        }
        if (earnedPts > 0) {
          bal += earnedPts;
          await db.execute(
            '''
            INSERT INTO loyalty_transactions (customer_id, order_id, transaction_type, points_delta, balance_after, description, actor_user_id)
            VALUES (@cid, @oid, 'earn', @delta, @bal, @desc, @uid)
            ''',
            params: {
              'cid': effectiveCustomerId,
              'oid': orderId,
              'delta': earnedPts,
              'bal': bal,
              'desc': 'Earned on invoice $invoiceNumber',
              'uid': actor.id,
            },
            session: tx,
          );
        }
        final usedReason = (discountReason.isNotEmpty ? discountReason : (order['discount_reason'] as String? ?? '')).toLowerCase();
        final redeemedWinback = totalDiscount > 0 && (usedReason.contains('win-back') || usedReason.contains('winback'));
        await db.execute(
          '''
          UPDATE customers
          SET loyalty_points = @bal,
              total_visits = total_visits + 1,
              total_spent_paisa = total_spent_paisa + @tot,
              winback_discount_type = CASE WHEN @clear_wb THEN '' ELSE winback_discount_type END,
              winback_discount_value = CASE WHEN @clear_wb THEN 0 ELSE winback_discount_value END,
              winback_discount_reason = CASE WHEN @clear_wb THEN '' ELSE winback_discount_reason END,
              winback_discount_expires_at = CASE WHEN @clear_wb THEN NULL ELSE winback_discount_expires_at END,
              updated_at = NOW()
          WHERE id = @cid
          ''',
          params: {'bal': bal, 'tot': totalPaisa, 'cid': effectiveCustomerId, 'clear_wb': redeemedWinback},
          session: tx,
        );
      }

      // Deduct recipes & compute COGS
      final cogsPaisa = await inventory.deductRecipesForOrder(
        branchId: branchId,
        orderId: orderId,
        orderNumber: order['order_number'] as String,
        actorUserId: actor.id,
        session: tx,
      );

      // Post balanced double-entry sale + COGS journal
      await accounting.postSaleJournal(
        branchId: branchId,
        orderId: orderId,
        invoiceNumber: invoiceNumber,
        businessDate: businessDate,
        subtotalPaisa: subtotal,
        discountPaisa: totalDiscount,
        taxPaisa: taxPaisa,
        payments: normalizedPayments,
        cogsPaisa: cogsPaisa,
        userId: actor.id,
        session: tx,
      );

      final distinctMethods = normalizedPayments.map((p) => p['payment_method'] as String).toSet();
      final paymentChannel = distinctMethods.length > 1
          ? 'split'
          : (distinctMethods.isEmpty ? 'cash' : distinctMethods.first);

      // Queue KPRA invoice inside transaction (durable & duplicate-safe)
      final kpraRow = await kpra.queueInvoiceForOrder(
        branchId: branchId,
        orderId: orderId,
        invoiceNo: invoiceNumber,
        taxExclusiveAmountPaisa: taxable,
        taxRate: taxRate,
        taxAmountPaisa: taxPaisa,
        totalAmountPaisa: totalPaisa,
        paymentMode: hasCardOrDigital ? 2 : 1,
        paymentChannel: paymentChannel,
        paymentBreakdown: normalizedPayments
            .map((p) => {'payment_method': p['payment_method'], 'amount_paisa': p['amount_paisa']})
            .toList(),
        invoiceTimeUtc: completedAt,
        session: tx,
      );

      return {
        'order_id': orderId,
        'already_completed': false,
        'kpra_invoice_id': asInt(kpraRow['id']),
      };
    });

    // Submit KPRA outside DB transaction so network latency never holds DB locks
    Map<String, dynamic>? kpraResult;
    if (submitKpraImmediately && result['kpra_invoice_id'] != null) {
      kpraResult = await kpra.submitInvoice(asInt(result['kpra_invoice_id']));
    }

    final fullOrder = await getOrderById(orderId);

    // Dispatch receipt print job if requested
    Map<String, dynamic>? printJob;
    if (printReceipt) {
      printJob = await printOrderReceipt(
        orderId: orderId,
        printerId: receiptPrinterId,
        isReprint: result['already_completed'] == true,
      );
    }

    hub.broadcast('order.completed', fullOrder);
    return {
      'order': fullOrder,
      'kpra_invoice': kpraResult ?? fullOrder['kpra_invoice'],
      'print_job': printJob,
    };
  }

  /// Prints or reprints a receipt for a completed order (never duplicates the sale!).
  Future<Map<String, dynamic>> printOrderReceipt({
    required int orderId,
    int? printerId,
    int? paperWidthMm,
    bool isReprint = false,
  }) async {
    final full = await getOrderById(orderId);
    final branch = await db.queryOne('SELECT * FROM branches WHERE id = @id',
        params: {'id': asInt(full['branch_id'])});
    final business = await db.queryOne('SELECT * FROM businesses WHERE id = @id',
        params: {'id': asInt(branch!['business_id'])});

    int effectiveWidth = paperWidthMm ?? 80;
    if (printerId != null) {
      final pr = await db.queryOne('SELECT paper_width_mm FROM printers WHERE id = @id',
          params: {'id': printerId});
      if (pr != null) effectiveWidth = asInt(pr['paper_width_mm'], 80);
    }

    final receiptText = printer.formatCustomerReceipt(
      business: business!,
      branch: branch,
      order: full,
      items: (full['items'] as List<dynamic>).cast<Map<String, dynamic>>(),
      payments: (full['payments'] as List<dynamic>).cast<Map<String, dynamic>>(),
      kpraInvoice: full['kpra_invoice'] as Map<String, dynamic>?,
      paperWidthMm: effectiveWidth,
      isReprint: isReprint,
    );

    return printer.dispatchPrintJob(
      branchId: asInt(full['branch_id']),
      printerId: printerId,
      orderId: orderId,
      jobType: 'customer_receipt',
      payloadText: receiptText,
      paperWidthMm: effectiveWidth,
    );
  }

  /// Manager-approved Void or Full/Partial Refund with audit trail, accounting,
  /// non-auto-restocking inventory policy, and KPRA Credit Note submission!
  Future<Map<String, dynamic>> refundOrVoidOrder({
    required int orderId,
    required String refundType, // full | partial | void
    required String reason,
    required AuthUser actor,
    String? managerUsername,
    String? managerPin,
    String paymentMethod = 'cash',
    bool restockInventory = false, // Prepared food does NOT auto-return to stock!
    List<Map<String, dynamic>>? partialItems, // [{order_item_id, quantity}]
    int? customAmountPaisa, // optional direct pre-tax refund amount
  }) async {
    if (reason.trim().isEmpty) {
      throw const ApiException(400, 'A reason is required for every void or refund.');
    }

    // Enforce backend RBAC + Manager Approval
    final requiredPerm = refundType == 'void' ? Permissions.posVoidOrder : Permissions.posRefund;
    int approvedByUserId;
    if (actor.has(requiredPerm)) {
      approvedByUserId = actor.id;
    } else {
      // Cashiers cannot self-approve; must provide valid manager credentials
      approvedByUserId = await security.requireManagerApproval(
        db: db,
        actor: actor,
        managerUsername: managerUsername,
        managerPin: managerPin,
      );
    }

    final txOut = await db.runTx((tx) async {
      final order = await db.queryOne('SELECT * FROM orders WHERE id = @id FOR UPDATE',
          params: {'id': orderId}, session: tx);
      if (order == null) throw const ApiException(404, 'Order not found');
      final branchId = asInt(order['branch_id']);
      final items = await db.queryMaps('SELECT * FROM order_items WHERE order_id = @id',
          params: {'id': orderId}, session: tx);

      // Voiding an unpaid open/held order
      if (refundType == 'void' && order['status'] != 'completed' && order['status'] != 'partially_refunded') {
        await db.execute("UPDATE orders SET status = 'voided', updated_at = NOW() WHERE id = @id",
            params: {'id': orderId}, session: tx);
        if (order['table_id'] != null) {
          await db.execute(
            "UPDATE dining_tables SET status = 'available', current_order_id = NULL WHERE id = @tid AND current_order_id = @oid",
            params: {'tid': asInt(order['table_id']), 'oid': orderId},
            session: tx,
          );
        }
        await security.logAudit(
          db: db,
          branchId: branchId,
          actorUserId: actor.id,
          approvedByUserId: approvedByUserId,
          action: 'order.void',
          entityType: 'order',
          entityId: orderId.toString(),
          reason: reason,
          before: {'status': order['status']},
          after: {'status': 'voided'},
          session: tx,
        );
        return {'refund_id': null, 'kpra_credit_note_id': null};
      }

      // Refunding a completed order (full, partial, or post-payment void)
      if (order['status'] != 'completed' && order['status'] != 'partially_refunded') {
        throw ApiException(400, 'Order status "${order['status']}" cannot be refunded.');
      }

      final taxRate = asDouble(order['tax_rate'], 16.0);
      final priorRefundRow = await db.queryOne(
        'SELECT COALESCE(SUM(amount_paisa), 0)::BIGINT AS refunded_pre_tax FROM order_refunds WHERE order_id = @oid',
        params: {'oid': orderId},
        session: tx,
      );
      final originalTaxable = (asInt(order['subtotal_paisa']) - asInt(order['discount_paisa'])).clamp(0, asInt(order['subtotal_paisa']));
      final remainingRefundablePreTax = (originalTaxable - asInt(priorRefundRow?['refunded_pre_tax'])).clamp(0, originalTaxable);

      var refundPreTax = 0;
      final refundedItemRecords = <Map<String, dynamic>>[];

      if (refundType == 'partial' && partialItems != null && partialItems.isNotEmpty) {
        final byId = {for (final it in items) asInt(it['id']): it};
        final subtotalFull = asInt(order['subtotal_paisa']);
        final orderDiscount = asInt(order['discount_paisa']);
        for (final req in partialItems) {
          final oid = asInt(req['order_item_id']);
          final qty = asInt(req['quantity'], 1);
          final orig = byId[oid];
          if (orig == null) throw ApiException(400, 'Order item $oid not found on order');
          final remaining = asInt(orig['quantity']) - asInt(orig['refunded_quantity']);
          if (qty <= 0 || qty > remaining) {
            throw ApiException(400, 'Invalid refund quantity $qty for ${orig['item_name']} (remaining: $remaining)');
          }
          final perUnit = asInt(orig['unit_price_paisa']) + asInt(orig['modifiers_price_paisa']);
          final rawLine = perUnit * qty;
          // Prorate order-level discount accurately across partial item refunds
          final proratedDisc = (orderDiscount > 0 && subtotalFull > 0)
              ? ((BigInt.from(rawLine) * BigInt.from(orderDiscount)) ~/ BigInt.from(subtotalFull)).toInt()
              : 0;
          refundPreTax += (rawLine - proratedDisc).clamp(0, rawLine);
          await db.execute(
            'UPDATE order_items SET refunded_quantity = refunded_quantity + @q WHERE id = @id',
            params: {'q': qty, 'id': oid},
            session: tx,
          );
          refundedItemRecords.add({
            'order_item_id': oid,
            'menu_item_id': orig['menu_item_id'],
            'variant_id': orig['variant_id'],
            'item_name': orig['item_name'],
            'quantity': qty,
          });
        }
      } else if (refundType == 'partial' && customAmountPaisa != null && customAmountPaisa > 0) {
        if (customAmountPaisa > remainingRefundablePreTax) {
          throw ApiException(
            400,
            'Partial refund ${Money(customAmountPaisa)} exceeds remaining refundable pre-tax amount (${Money(remainingRefundablePreTax)}).',
          );
        }
        refundPreTax = customAmountPaisa;
      } else {
        // Full refund / void of completed sale (respecting any prior partial refunds)
        refundPreTax = remainingRefundablePreTax;
        for (final orig in items) {
          final remaining = asInt(orig['quantity']) - asInt(orig['refunded_quantity']);
          if (remaining > 0) {
            await db.execute(
              'UPDATE order_items SET refunded_quantity = quantity WHERE id = @id',
              params: {'id': asInt(orig['id'])},
              session: tx,
            );
            refundedItemRecords.add({
              'order_item_id': orig['id'],
              'menu_item_id': orig['menu_item_id'],
              'variant_id': orig['variant_id'],
              'item_name': orig['item_name'],
              'quantity': remaining,
            });
          }
        }
      }

      if (refundPreTax <= 0) {
        throw const ApiException(400, 'Nothing remaining to refund on this order.');
      }

      final refundTax = Money(refundPreTax).percent(taxRate).paisa;
      final refundTotal = refundPreTax + refundTax;

      final seqRow = await db.queryOne("SELECT nextval('refund_number_seq') AS seq", session: tx);
      final refundNumber = 'CN-${PktTime.formatDate(DateTime.now()).replaceAll('-', '').substring(2)}-${asInt(seqRow?['seq'], 1).toString().padLeft(4, '0')}';

      final refundRow = await db.queryOne(
        '''
        INSERT INTO order_refunds (
          order_id, refund_number, refund_type, amount_paisa, tax_paisa, total_paisa,
          payment_method, reason, restock_inventory, requested_by_user_id, approved_by_user_id, items_json
        ) VALUES (
          @oid, @rno, @rtype, @amt, @tax, @tot,
          @pm, @reason, @restock, @req, @app, CAST(@ijson AS JSONB)
        ) RETURNING *
        ''',
        params: {
          'oid': orderId,
          'rno': refundNumber,
          'rtype': refundType,
          'amt': refundPreTax,
          'tax': refundTax,
          'tot': refundTotal,
          'pm': paymentMethod,
          'reason': reason,
          'restock': restockInventory,
          'req': actor.id,
          'app': approvedByUserId,
          'ijson': jsonEncode(refundedItemRecords),
        },
        session: tx,
      );
      final refundId = asInt(refundRow!['id']);

      final newStatus = refundType == 'partial' ? 'partially_refunded' : (refundType == 'void' ? 'voided' : 'refunded');
      await db.execute('UPDATE orders SET status = @st, updated_at = NOW() WHERE id = @id',
          params: {'st': newStatus, 'id': orderId}, session: tx);

      // Inventory impact (prepared food does NOT auto-return when restockInventory == false!)
      final restockedCogs = await inventory.handleRefundStockImpact(
        branchId: branchId,
        orderId: orderId,
        refundId: refundId,
        refundNumber: refundNumber,
        restockInventory: restockInventory,
        refundedItems: refundedItemRecords,
        actorUserId: actor.id,
        session: tx,
      );

      // Accounting double-entry refund journal
      await accounting.postRefundJournal(
        branchId: branchId,
        refundId: refundId,
        refundNumber: refundNumber,
        invoiceNumber: (order['invoice_number'] ?? order['order_number']).toString(),
        businessDate: PktTime.formatDate(DateTime.now()),
        amountPaisa: refundPreTax,
        taxPaisa: refundTax,
        totalPaisa: refundTotal,
        paymentMethod: paymentMethod,
        restockedCogsPaisa: restockedCogs,
        userId: actor.id,
        session: tx,
      );

      // Queue KPRA Credit Note
      int? kpraCreditNoteId;
      if (order['invoice_number'] != null) {
        final cn = await kpra.queueCreditNoteForRefund(
          branchId: branchId,
          orderId: orderId,
          orderRefundId: refundId,
          invoiceNo: order['invoice_number'] as String,
          creditNoteNo: refundNumber,
          noteType: refundType == 'partial' ? 'partial' : 'full',
          reason: reason,
          amountPaisa: refundPreTax,
          taxRate: taxRate,
          taxAmountPaisa: refundTax,
          totalAmountPaisa: refundTotal,
          noteTimeUtc: DateTime.now().toUtc(),
          session: tx,
        );
        kpraCreditNoteId = asInt(cn['id']);
      }

      await security.logAudit(
        db: db,
        branchId: branchId,
        actorUserId: actor.id,
        approvedByUserId: approvedByUserId,
        action: 'order.$refundType',
        entityType: 'order',
        entityId: orderId.toString(),
        reason: reason,
        before: {'status': order['status'], 'total_paisa': order['total_paisa']},
        after: {
          'status': newStatus,
          'refund_number': refundNumber,
          'refund_total_paisa': refundTotal,
          'restock_inventory': restockInventory,
        },
        session: tx,
      );

      return {'refund_id': refundId, 'kpra_credit_note_id': kpraCreditNoteId};
    });

    Map<String, dynamic>? cnResult;
    if (txOut['kpra_credit_note_id'] != null) {
      cnResult = await kpra.submitCreditNote(asInt(txOut['kpra_credit_note_id']));
    }

    final updatedOrder = await getOrderById(orderId);
    hub.broadcast('order.refunded', updatedOrder);
    return {
      'order': updatedOrder,
      'kpra_credit_note': cnResult,
    };
  }

  /// Syncs an offline sale recorded on Windows till during an internet outage.
  /// Idempotent via `client_idempotency_key`: calling twice never creates duplicates!
  Future<Map<String, dynamic>> syncOfflineSale({
    required Map<String, dynamic> payload,
    required AuthUser actor,
  }) async {
    final ikey = (payload['idempotency_key'] as String? ?? '').trim();
    if (ikey.isEmpty) {
      throw const ApiException(400, 'Offline sale must include a unique idempotency_key.');
    }

    final existing = await db.queryOne(
      'SELECT id, status FROM orders WHERE idempotency_key = @k',
      params: {'k': ikey},
    );
    if (existing != null && existing['status'] == 'completed') {
      final ord = await getOrderById(asInt(existing['id']));
      return {'order': ord, 'deduplicated': true};
    }

    final order = existing != null
        ? await getOrderById(asInt(existing['id']))
        : await createOrder(
            branchId: asInt(payload['branch_id'], actor.branchId ?? 1),
            registerId: payload['register_id'] == null ? null : asInt(payload['register_id']),
            orderType: payload['order_type'] as String? ?? 'takeaway',
            orderSource: payload['order_source'] as String? ?? 'counter',
            tableId: payload['table_id'] == null ? null : asInt(payload['table_id']),
            guestCount: asInt(payload['guest_count'], 1),
            serverNo: payload['server_no'] as String? ?? '',
            punchComment: payload['punch_comment'] as String? ?? '',
            customerId: payload['customer_id'] == null ? null : asInt(payload['customer_id']),
            customerName: payload['customer_name'] as String? ?? '',
            customerPhone: payload['customer_phone'] as String? ?? '',
            deliveryAddress: payload['delivery_address'] as String? ?? '',
            notes: payload['notes'] as String? ?? '',
            items: (payload['items'] as List<dynamic>).cast<Map<String, dynamic>>(),
            promoCode: payload['promo_code'] as String?,
            discountPaisa: asInt(payload['discount_paisa']),
            discountReason: payload['discount_reason'] as String? ?? '',
            idempotencyKey: ikey,
            isOfflineOrigin: true,
            customCreatedAtIso: payload['created_at'] as String?,
            actor: actor,
          );

    final completed = await checkoutOrder(
      orderId: asInt(order['id']),
      payments: (payload['payments'] as List<dynamic>).cast<Map<String, dynamic>>(),
      registerId: payload['register_id'] == null ? null : asInt(payload['register_id']),
      printReceipt: false,
      customCompletedAtIso: payload['completed_at'] as String? ?? payload['created_at'] as String?,
      actor: actor,
    );
    return {...completed, 'deduplicated': false};
  }

  /// Fetches full order with items, payments, refunds, violations, KPRA invoice & credit notes.
  Future<Map<String, dynamic>> getOrderById(int orderId) async {
    final order = await db.queryOne(
      '''
      SELECT o.*, dt.table_number, u1.full_name AS waiter_name, u2.full_name AS cashier_name,
             b.high_value_bill_threshold_paisa
      FROM orders o
      JOIN branches br ON br.id = o.branch_id
      JOIN businesses b ON b.id = br.business_id
      LEFT JOIN dining_tables dt ON dt.id = o.table_id
      LEFT JOIN users u1 ON u1.id = o.waiter_user_id
      LEFT JOIN users u2 ON u2.id = o.cashier_user_id
      WHERE o.id = @id
      ''',
      params: {'id': orderId},
    );
    if (order == null) throw ApiException(404, 'Order $orderId not found');

    final items = await db.queryMaps('SELECT * FROM order_items WHERE order_id = @id ORDER BY id ASC',
        params: {'id': orderId});
    final payments = await db.queryMaps('SELECT * FROM order_payments WHERE order_id = @id ORDER BY id ASC',
        params: {'id': orderId});
    final refunds = await db.queryMaps('SELECT * FROM order_refunds WHERE order_id = @id ORDER BY id ASC',
        params: {'id': orderId});
    final violations = await db.queryMaps(
      '''
      SELECT v.*, u1.full_name AS actor_name, u2.full_name AS approved_by_name
      FROM order_item_violations v
      LEFT JOIN users u1 ON u1.id = v.actor_user_id
      LEFT JOIN users u2 ON u2.id = v.approved_by_user_id
      WHERE v.order_id = @id
      ORDER BY v.id ASC
      ''',
      params: {'id': orderId},
    );
    final kpraInv = await db.queryOne('SELECT * FROM kpra_invoices WHERE order_id = @id',
        params: {'id': orderId});
    final kpraCns = await db.queryMaps('SELECT * FROM kpra_credit_notes WHERE order_id = @id ORDER BY id ASC',
        params: {'id': orderId});

    final threshold = asInt(order['high_value_bill_threshold_paisa'], 1200000);
    final total = asInt(order['total_paisa']);

    return {
      ...order,
      'has_printed_kot': items.any((i) => i['kot_printed'] == true),
      'is_high_value': total >= threshold,
      'high_value_threshold_paisa': threshold,
      'items': items,
      'payments': payments,
      'refunds': refunds,
      'violations': violations,
      'kpra_invoice': kpraInv,
      'kpra_credit_notes': kpraCns,
    };
  }

  // ===================== CASHIER SHIFTS (OPEN ACCOUNT / END ACCOUNT) =====================

  Future<Map<String, dynamic>> openShift({
    required int branchId,
    required int registerId,
    required int openingCashPaisa,
    String notes = '',
    required AuthUser actor,
  }) async {
    security.requirePermission(actor, Permissions.posShiftManage);
    final existing = await db.queryOne(
      "SELECT id FROM cashier_shifts WHERE register_id = @rid AND status = 'open'",
      params: {'rid': registerId},
    );
    if (existing != null) {
      throw const ApiException(400, 'A cashier shift is already open on this register. Close it first.');
    }
    final shift = await db.queryOne(
      '''
      INSERT INTO cashier_shifts (branch_id, register_id, opened_by_user_id, opening_cash_paisa, expected_cash_paisa, notes)
      VALUES (@bid, @rid, @uid, @oc, @oc, @notes) RETURNING *
      ''',
      params: {'bid': branchId, 'rid': registerId, 'uid': actor.id, 'oc': openingCashPaisa, 'notes': notes},
    );
    return getShiftSummary(asInt(shift!['id']));
  }

  Future<Map<String, dynamic>> recordShiftCashMovement({
    required int shiftId,
    required String movementType, // cash_in | cash_out
    required int amountPaisa,
    required String reason,
    required AuthUser actor,
  }) async {
    security.requirePermission(actor, Permissions.posShiftManage);
    if (amountPaisa <= 0) throw const ApiException(400, 'Amount must be positive.');
    if (reason.trim().isEmpty) throw const ApiException(400, 'Reason is required for cash in/out.');
    final shift = await db.queryOne('SELECT * FROM cashier_shifts WHERE id = @id', params: {'id': shiftId});
    if (shift == null || shift['status'] != 'open') {
      throw const ApiException(400, 'Shift not found or already closed.');
    }
    await db.execute(
      '''
      INSERT INTO shift_cash_movements (shift_id, movement_type, amount_paisa, reason, actor_user_id)
      VALUES (@sid, @mt, @amt, @reason, @uid)
      ''',
      params: {'sid': shiftId, 'mt': movementType, 'amt': amountPaisa, 'reason': reason.trim(), 'uid': actor.id},
    );
    await security.logAudit(
      db: db,
      branchId: asInt(shift['branch_id']),
      actorUserId: actor.id,
      action: 'shift.$movementType',
      entityType: 'cashier_shift',
      entityId: shiftId.toString(),
      reason: reason.trim(),
      after: {'amount_paisa': amountPaisa, 'movement_type': movementType},
    );
    return getShiftSummary(shiftId);
  }

  Future<Map<String, dynamic>> closeShift({
    required int shiftId,
    required int countedCashPaisa,
    String notes = '',
    required AuthUser actor,
  }) async {
    security.requirePermission(actor, Permissions.posShiftManage);
    final summary = await getShiftSummary(shiftId);
    if (summary['status'] != 'open') {
      throw const ApiException(400, 'Shift is already closed.');
    }
    final expectedCash = asInt(summary['expected_cash_paisa']);
    final diff = countedCashPaisa - expectedCash;

    await db.execute(
      '''
      UPDATE cashier_shifts
      SET status = 'closed',
          closed_by_user_id = @uid,
          closed_at = NOW(),
          expected_cash_paisa = @exp,
          counted_cash_paisa = @cnt,
          cash_difference_paisa = @diff,
          card_sales_paisa = @card,
          sadapay_sales_paisa = @sada,
          safe_transfers_paisa = @safe,
          pending_petty_cash_paisa = @ppc,
          notes = CASE WHEN @notes != '' THEN notes || E'\n' || @notes ELSE notes END
      WHERE id = @id
      ''',
      params: {
        'id': shiftId,
        'uid': actor.id,
        'exp': expectedCash,
        'cnt': countedCashPaisa,
        'diff': diff,
        'card': asInt(summary['card_sales_paisa']),
        'sada': asInt(summary['sadapay_sales_paisa']),
        'safe': asInt(summary['safe_transfers_paisa']),
        'ppc': asInt(summary['pending_petty_cash_paisa']),
        'notes': notes,
      },
    );

    // Flag significant cash shortage/surplus (>= PKR 500) to Owner Security Center automatically!
    if (diff.abs() >= 50000) {
      await security.recordSecurityIncident(
        db: db,
        branchId: asInt(summary['branch_id']),
        actorUserId: actor.id,
        actorUsername: actor.username,
        incidentType: 'cash_variance',
        severity: diff < -100000 ? 'critical' : 'high',
        title: 'Shift Close Cash Variance (${Money(diff)})',
        description:
            '${actor.fullName} closed shift #$shiftId with expected ${Money(expectedCash)} vs counted ${Money(countedCashPaisa)} (variance: ${Money(diff)}).',
        entityType: 'cashier_shift',
        entityId: shiftId.toString(),
        amountPaisa: diff.abs(),
      );
    }

    return getShiftSummary(shiftId);
  }

  Future<Map<String, dynamic>> getShiftSummary(int shiftId) async {
    final shift = await db.queryOne(
      '''
      SELECT cs.*, r.name AS register_name, u1.full_name AS opened_by_name, u2.full_name AS closed_by_name
      FROM cashier_shifts cs
      JOIN registers r ON r.id = cs.register_id
      JOIN users u1 ON u1.id = cs.opened_by_user_id
      LEFT JOIN users u2 ON u2.id = cs.closed_by_user_id
      WHERE cs.id = @id
      ''',
      params: {'id': shiftId},
    );
    if (shift == null) throw ApiException(404, 'Shift $shiftId not found');

    final movements = await db.queryMaps(
      'SELECT * FROM shift_cash_movements WHERE shift_id = @id ORDER BY created_at ASC',
      params: {'id': shiftId},
    );
    var cashIn = 0;
    var cashOut = 0;
    for (final m in movements) {
      if (m['movement_type'] == 'cash_in') cashIn += asInt(m['amount_paisa']);
      if (m['movement_type'] == 'cash_out') cashOut += asInt(m['amount_paisa']);
    }

    final payRows = await db.queryMaps(
      '''
      SELECT op.payment_method, COALESCE(SUM(op.amount_paisa), 0) AS total_paisa, COUNT(*) AS tx_count
      FROM order_payments op
      JOIN orders o ON o.id = op.order_id
      WHERE op.shift_id = @id AND o.status IN ('completed', 'partially_refunded', 'refunded')
      GROUP BY op.payment_method
      ORDER BY op.payment_method
      ''',
      params: {'id': shiftId},
    );

    final cashRefundsRow = await db.queryOne(
      '''
      SELECT COALESCE(SUM(r.total_paisa), 0) AS cash_refunds_paisa
      FROM order_refunds r
      JOIN orders o ON o.id = r.order_id
      WHERE o.shift_id = @id AND r.payment_method = 'cash'
      ''',
      params: {'id': shiftId},
    );
    final cashRefunds = asInt(cashRefundsRow?['cash_refunds_paisa']);

    final safeRow = await db.queryOne(
      "SELECT COALESCE(SUM(amount_paisa), 0)::BIGINT AS safe_drops FROM safe_transactions WHERE shift_id = @id AND tx_type = 'deposit_from_till'",
      params: {'id': shiftId},
    );
    final safeTransfers = asInt(safeRow?['safe_drops']);

    final pettyRow = await db.queryOne(
      '''
      SELECT
        COALESCE(SUM(CASE WHEN status = 'pending_settlement' THEN cash_taken_paisa ELSE 0 END), 0)::BIGINT AS pending_out,
        COALESCE(SUM(CASE WHEN status = 'settled' THEN actual_spent_paisa ELSE 0 END), 0)::BIGINT AS settled_spent
      FROM petty_cash_advances
      WHERE shift_id = @id
      ''',
      params: {'id': shiftId},
    );
    final pendingPettyCash = asInt(pettyRow?['pending_out']);
    final settledPettyCash = asInt(pettyRow?['settled_spent']);

    var cashSales = 0;
    var cardSales = 0;
    var sadaPaySales = 0;
    var totalSales = 0;
    for (final p in payRows) {
      final amt = asInt(p['total_paisa']);
      final pm = (p['payment_method'] as String? ?? '').toLowerCase();
      totalSales += amt;
      if (pm == 'cash') cashSales += amt;
      if (pm == 'card') cardSales += amt;
      if (pm == 'sadapay') sadaPaySales += amt;
    }

    final expectedCash = asInt(shift['opening_cash_paisa']) +
        cashSales +
        cashIn -
        cashOut -
        cashRefunds -
        safeTransfers -
        pendingPettyCash -
        settledPettyCash;

    return {
      ...shift,
      'cash_in_paisa': cashIn,
      'cash_out_paisa': cashOut,
      'cash_sales_paisa': cashSales,
      'card_sales_paisa': cardSales,
      'sadapay_sales_paisa': sadaPaySales,
      'cash_refunds_paisa': cashRefunds,
      'safe_transfers_paisa': safeTransfers,
      'pending_petty_cash_paisa': pendingPettyCash,
      'settled_petty_cash_paisa': settledPettyCash,
      'expected_cash_paisa': expectedCash,
      'total_sales_paisa': totalSales,
      'sales_by_payment_method': payRows,
      'cash_movements': movements,
    };
  }
}
