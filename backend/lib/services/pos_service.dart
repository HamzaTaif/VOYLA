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
    final row = await db.queryOne('SELECT COUNT(*) + 1 AS seq FROM orders', session: s);
    final seq = asInt(row?['seq'], 1);
    final datePart = PktTime.formatDate(DateTime.now()).replaceAll('-', '').substring(2);
    return 'ORD-$datePart-${seq.toString().padLeft(4, '0')}';
  }

  Future<String> _nextInvoiceNumber(int branchId, Session s) async {
    final branch = await db.queryOne('SELECT code FROM branches WHERE id = @id',
        params: {'id': branchId}, session: s);
    final bcode = (branch?['code'] as String? ?? 'MAIN').toUpperCase();
    final row = await db.queryOne(
      'SELECT COUNT(*) + 1 AS seq FROM orders WHERE invoice_number IS NOT NULL',
      session: s,
    );
    final seq = asInt(row?['seq'], 1);
    final datePart = PktTime.formatDate(DateTime.now()).replaceAll('-', '').substring(2);
    return '$bcode-$datePart-${seq.toString().padLeft(5, '0')}';
  }

  /// Creates an order (from Counter POS, Waiter phone, Phone call, or Online QR menu).
  Future<Map<String, dynamic>> createOrder({
    required int branchId,
    int? registerId,
    required String orderType, // dine_in | takeaway | pickup | delivery
    required String orderSource, // counter | waiter_app | phone (online_menu is retired; kept only on past orders)
    int? tableId,
    int guestCount = 1,
    int? customerId,
    String customerName = '',
    String customerPhone = '',
    String deliveryAddress = '',
    String notes = '',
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
            unitPrice = expected; // Honor the price quoted to customer at the till during outage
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
            final pct = asInt(promo['discount_value']) / 100.0; // basis points -> percent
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

      final ord = await db.queryOne(
        '''
        INSERT INTO orders (
          branch_id, register_id, shift_id, order_number, order_type, order_source,
          status, table_id, guest_count, customer_id, customer_name, customer_phone,
          delivery_address, waiter_user_id, subtotal_paisa, discount_paisa,
          discount_reason, promo_code, tax_rate, tax_paisa, total_paisa, notes,
          idempotency_key, is_offline_origin, business_date, created_at
        ) VALUES (
          @bid, @rid, @sid, @ono, @otype, @osrc,
          @st, @tid, @gcnt, @cid, @cname, @cphone,
          @daddr, @wuid, @sub, @disc,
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
          'gcnt': guestCount,
          'cid': customerId,
          'cname': customerName,
          'cphone': customerPhone,
          'daddr': deliveryAddress,
          'wuid': actor?.id,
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
            notes, guest_label, kitchen_station, kitchen_status
          ) VALUES (
            @oid, @menu_item_id, @variant_id, @item_name, @variant_name, @quantity,
            @unit_price_paisa, @modifiers_price_paisa, @line_total_paisa, CAST(@modifiers_json AS JSONB),
            @notes, @guest_label, @kitchen_station, 'new'
          )
          ''',
          params: {'oid': newOrderId, ...pi},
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

      return newOrderId;
    });

    final fullOrder = await getOrderById(orderId);
    hub.broadcast(startAsPendingReview ? 'qr_order.new' : 'order.created', fullOrder);
    return fullOrder;
  }

  Future<Map<String, dynamic>> addItemsToOrder({
    required int orderId,
    required List<Map<String, dynamic>> items,
    required AuthUser actor,
  }) async {
    await db.runTx((tx) async {
      final order = await db.queryOne('SELECT * FROM orders WHERE id = @id',
          params: {'id': orderId}, session: tx);
      if (order == null) throw const ApiException(404, 'Order not found');
      if (order['status'] == 'completed' || order['status'] == 'voided') {
        throw const ApiException(400, 'Cannot modify a finalized order.');
      }

      var addedSubtotal = 0;
      for (final raw in items) {
        final menuItemId = asInt(raw['menu_item_id']);
        final variantId = raw['variant_id'] == null ? null : asInt(raw['variant_id']);
        final qty = asInt(raw['quantity'], 1);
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
        addedSubtotal += lineTotal;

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

      final newSubtotal = asInt(order['subtotal_paisa']) + addedSubtotal;
      final disc = asInt(order['discount_paisa']);
      final taxable = (newSubtotal - disc).clamp(0, newSubtotal);
      final tax = Money(taxable).percent(asDouble(order['tax_rate'], 16.0)).paisa;
      final total = taxable + tax;

      await db.execute(
        '''
        UPDATE orders
        SET subtotal_paisa = @sub, tax_paisa = @tax, total_paisa = @tot, updated_at = NOW()
        WHERE id = @id
        ''',
        params: {'sub': newSubtotal, 'tax': tax, 'tot': total, 'id': orderId},
        session: tx,
      );
    });

    final updated = await getOrderById(orderId);
    hub.broadcast('order.updated', updated);
    return updated;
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
        if (method != 'cash') hasCardOrDigital = true;
        final amount = asInt(p['amount_paisa']);
        final tendered = asInt(p['tendered_paisa'], amount);
        if (amount <= 0) continue;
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

      // If overpaid in cash without explicit tendered, calculate change cleanly
      if (totalPaidApplied > totalPaisa) {
        final excess = totalPaidApplied - totalPaisa;
        final cashIdx = normalizedPayments.indexWhere((p) => p['payment_method'] == 'cash');
        if (cashIdx >= 0) {
          normalizedPayments[cashIdx]['tendered_paisa'] = asInt(normalizedPayments[cashIdx]['amount_paisa']);
          normalizedPayments[cashIdx]['amount_paisa'] = asInt(normalizedPayments[cashIdx]['amount_paisa']) - excess;
          normalizedPayments[cashIdx]['change_paisa'] = asInt(normalizedPayments[cashIdx]['change_paisa']) + excess;
          totalChange += excess;
          totalPaidApplied = totalPaisa;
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
        await db.execute(
          '''
          UPDATE customers
          SET loyalty_points = @bal,
              total_visits = total_visits + 1,
              total_spent_paisa = total_spent_paisa + @tot,
              updated_at = NOW()
          WHERE id = @cid
          ''',
          params: {'bal': bal, 'tot': totalPaisa, 'cid': effectiveCustomerId},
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
      var refundPreTax = 0;
      final refundedItemRecords = <Map<String, dynamic>>[];

      if (refundType == 'partial' && partialItems != null && partialItems.isNotEmpty) {
        final byId = {for (final it in items) asInt(it['id']): it};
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
          refundPreTax += perUnit * qty;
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
        refundPreTax = customAmountPaisa;
      } else {
        // Full refund / void of completed sale
        refundPreTax = asInt(order['subtotal_paisa']) - asInt(order['discount_paisa']);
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

      final refundTax = Money(refundPreTax).percent(taxRate).paisa;
      final refundTotal = refundPreTax + refundTax;

      final seqRow = await db.queryOne('SELECT COUNT(*) + 1 AS seq FROM order_refunds', session: tx);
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

  /// Fetches full order with items, payments, refunds, KPRA invoice & credit notes.
  Future<Map<String, dynamic>> getOrderById(int orderId) async {
    final order = await db.queryOne(
      '''
      SELECT o.*, dt.table_number, u1.full_name AS waiter_name, u2.full_name AS cashier_name
      FROM orders o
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
    final kpraInv = await db.queryOne('SELECT * FROM kpra_invoices WHERE order_id = @id',
        params: {'id': orderId});
    final kpraCns = await db.queryMaps('SELECT * FROM kpra_credit_notes WHERE order_id = @id ORDER BY id ASC',
        params: {'id': orderId});

    return {
      ...order,
      'items': items,
      'payments': payments,
      'refunds': refunds,
      'kpra_invoice': kpraInv,
      'kpra_credit_notes': kpraCns,
    };
  }

  // ===================== CASHIER SHIFTS =====================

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
    final shift = await db.queryOne('SELECT * FROM cashier_shifts WHERE id = @id', params: {'id': shiftId});
    if (shift == null || shift['status'] != 'open') {
      throw const ApiException(400, 'Shift not found or already closed.');
    }
    await db.execute(
      '''
      INSERT INTO shift_cash_movements (shift_id, movement_type, amount_paisa, reason, actor_user_id)
      VALUES (@sid, @mt, @amt, @reason, @uid)
      ''',
      params: {'sid': shiftId, 'mt': movementType, 'amt': amountPaisa, 'reason': reason, 'uid': actor.id},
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
          notes = CASE WHEN @notes != '' THEN notes || E'\n' || @notes ELSE notes END
      WHERE id = @id
      ''',
      params: {
        'id': shiftId,
        'uid': actor.id,
        'exp': expectedCash,
        'cnt': countedCashPaisa,
        'diff': diff,
        'notes': notes,
      },
    );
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

    var cashSales = 0;
    var totalSales = 0;
    for (final p in payRows) {
      final amt = asInt(p['total_paisa']);
      totalSales += amt;
      if (p['payment_method'] == 'cash') cashSales += amt;
    }

    final expectedCash = asInt(shift['opening_cash_paisa']) + cashSales + cashIn - cashOut - cashRefunds;

    return {
      ...shift,
      'cash_in_paisa': cashIn,
      'cash_out_paisa': cashOut,
      'cash_sales_paisa': cashSales,
      'cash_refunds_paisa': cashRefunds,
      'expected_cash_paisa': expectedCash,
      'total_sales_paisa': totalSales,
      'sales_by_payment_method': payRows,
      'cash_movements': movements,
    };
  }
}
