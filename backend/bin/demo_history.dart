// Adds clearly flagged DEMO sales history (orders.is_demo = TRUE) so the Overview
// and Reports charts have a few weeks of data to draw in a preview or a trial.
//
//   dart run bin/demo_history.dart            -> add demo history (once)
//   dart run bin/demo_history.dart --remove   -> delete every demo order again
//
// Demo bills never touch stock, accounts, KPRA or customer records.
import 'dart:io';
import 'dart:math';
import 'package:viola_cafe_backend/config/app_config.dart';
import 'package:viola_cafe_backend/db/database.dart';
import 'package:viola_shared/viola_shared.dart';

Future<void> main(List<String> args) async {
  final db = await Database.connect(AppConfig.fromEnv());
  try {
    if (args.contains('--remove')) {
      await db.execute('DELETE FROM order_refunds WHERE order_id IN (SELECT id FROM orders WHERE is_demo)');
      await db.execute('DELETE FROM orders WHERE is_demo');
      stdout.writeln('Removed demo orders.');
      return;
    }
    final existing = await db.queryOne('SELECT COUNT(*)::INT AS n FROM orders WHERE is_demo');
    if (asInt(existing?['n']) > 0) {
      stdout.writeln('Demo history already present (${existing?['n']} bills). Use --remove first to rebuild.');
      return;
    }
    final branch = await db.queryOne("SELECT id FROM branches WHERE code = 'PSH-MAIN'");
    final manager = await db.queryOne("SELECT id FROM users WHERE role = 'manager' ORDER BY id LIMIT 1");
    final register = await db.queryOne('SELECT id FROM registers ORDER BY id LIMIT 1');
    final items = await db.queryMaps('SELECT id, name, base_price_paisa, kitchen_station FROM menu_items WHERE is_active = TRUE ORDER BY id');
    if (branch == null || manager == null || items.isEmpty) {
      stderr.writeln('Run the seed first (branch, manager and menu are missing).');
      exit(1);
    }
    final rng = Random(2026);
    final today = PktTime.formatDate(DateTime.now());
    final end = DateTime.parse(today);
    // Busy hours (PKT) get more bills: breakfast, lunch, evening.
    const hourWeights = {8: 3, 9: 6, 10: 7, 11: 5, 12: 6, 13: 9, 14: 8, 15: 5, 16: 4, 17: 5, 18: 6, 19: 9, 20: 10, 21: 7, 22: 3};
    final hourPool = [for (final e in hourWeights.entries) ...List.filled(e.value, e.key)];
    const methods = ['cash', 'cash', 'cash', 'cash', 'card', 'card', 'card', 'jazzcash', 'jazzcash', 'easypaisa'];
    const types = ['dine_in', 'dine_in', 'dine_in', 'takeaway', 'takeaway', 'pickup'];
    var seq = 0;
    var billCount = 0;
    var refundCount = 0;
    for (var back = 29; back >= 0; back--) {
      final day = end.subtract(Duration(days: back));
      final dateStr = PktTime.formatDate(day);
      final weekend = day.weekday == DateTime.friday || day.weekday == DateTime.saturday;
      var count = 22 + rng.nextInt(14) + (weekend ? 12 : 0);
      if (back == 0) count = 6; // today: only a handful, earlier hours
      for (var i = 0; i < count; i++) {
        final hour = hourPool[rng.nextInt(hourPool.length)];
        final minute = rng.nextInt(60);
        // Today: never create a bill that is later than the current café time (PKT = UTC+5).
        final nowPkt = DateTime.now().toUtc().add(const Duration(hours: 5));
        if (back == 0 && hour * 60 + minute + 6 > nowPkt.hour * 60 + nowPkt.minute) continue;
        final lines = 1 + rng.nextInt(3);
        var subtotal = 0;
        final chosen = <Map<String, dynamic>>[];
        for (var l = 0; l < lines; l++) {
          final it = items[rng.nextInt(items.length)];
          final qty = 1 + (rng.nextInt(5) == 0 ? 1 : 0);
          final unit = asInt(it['base_price_paisa']);
          chosen.add({'it': it, 'qty': qty, 'unit': unit});
          subtotal += unit * qty;
        }
        final discount = rng.nextInt(12) == 0 ? (subtotal * 0.05).round() : 0;
        final tax = ((subtotal - discount) * 0.16).round();
        final total = subtotal - discount + tax;
        seq++;
        final number = 'DEMO-${dateStr.replaceAll('-', '').substring(2)}-${seq.toString().padLeft(4, '0')}';
        final isRefunded = rng.nextInt(70) == 0;
        final order = await db.queryOne(
          '''
          INSERT INTO orders (
            branch_id, register_id, order_number, order_type, order_source, status,
            guest_count, customer_name, cashier_user_id, subtotal_paisa, discount_paisa,
            discount_reason, tax_rate, tax_paisa, total_paisa, paid_paisa, notes,
            business_date, created_at, completed_at, is_demo
          ) VALUES (
            @bid, @reg, @num, @type, 'counter', @status,
            1, 'Demo guest', @uid, @sub, @disc,
            @dreason, 16.00, @tax, @tot, @tot, 'Seeded demo bill',
            CAST(@d AS DATE),
            (CAST(@d AS DATE) + make_interval(hours => @h, mins => @m)) AT TIME ZONE 'Asia/Karachi',
            (CAST(@d AS DATE) + make_interval(hours => @h, mins => @m + 6)) AT TIME ZONE 'Asia/Karachi',
            TRUE
          ) RETURNING id
          ''',
          params: {
            'bid': asInt(branch['id']),
            'reg': register == null ? null : asInt(register['id']),
            'num': number,
            'type': types[rng.nextInt(types.length)],
            'status': isRefunded ? 'refunded' : 'completed',
            'uid': asInt(manager['id']),
            'sub': subtotal,
            'disc': discount,
            'dreason': discount > 0 ? 'Regular guest 5%' : '',
            'tax': tax,
            'tot': total,
            'd': dateStr,
            'h': hour,
            'm': minute,
          },
        );
        final oid = asInt(order!['id']);
        for (final c in chosen) {
          final it = c['it'] as Map<String, dynamic>;
          await db.execute(
            '''
            INSERT INTO order_items (order_id, menu_item_id, item_name, quantity, unit_price_paisa, line_total_paisa,
                                     kitchen_station, kitchen_status, refunded_quantity)
            VALUES (@oid, @mid, @name, @q, @unit, @line, @st, 'served', @rq)
            ''',
            params: {
              'oid': oid,
              'mid': asInt(it['id']),
              'name': it['name'],
              'q': c['qty'],
              'unit': c['unit'],
              'line': (c['unit'] as int) * (c['qty'] as int),
              'st': it['kitchen_station'],
              'rq': isRefunded ? c['qty'] : 0,
            },
          );
        }
        await db.execute(
          '''
          INSERT INTO order_payments (order_id, payment_method, amount_paisa, tendered_paisa, recorded_by_user_id, created_at)
          VALUES (@oid, @pm, @amt, @amt, @uid,
                  (CAST(@d AS DATE) + make_interval(hours => @h, mins => @m + 6)) AT TIME ZONE 'Asia/Karachi')
          ''',
          params: {
            'oid': oid,
            'pm': methods[rng.nextInt(methods.length)],
            'amt': total,
            'uid': asInt(manager['id']),
            'd': dateStr,
            'h': hour,
            'm': minute,
          },
        );
        if (isRefunded) {
          refundCount++;
          await db.execute(
            '''
            INSERT INTO order_refunds (order_id, refund_number, refund_type, amount_paisa, tax_paisa, total_paisa,
                                       payment_method, reason, restock_inventory, requested_by_user_id, approved_by_user_id, items_json)
            VALUES (@oid, @rno, 'full', @amt, @tax, @tot, 'cash', 'Demo refund', FALSE, @uid, @uid, '[]'::JSONB)
            ''',
            params: {
              'oid': oid,
              'rno': 'DEMO-CN-${refundCount.toString().padLeft(4, '0')}',
              'amt': subtotal - discount,
              'tax': tax,
              'tot': total,
              'uid': asInt(manager['id']),
            },
          );
        }
        billCount++;
      }
    }
    stdout.writeln('Added $billCount demo bills ($refundCount demo refunds) over 30 days.');
  } finally {
    await db.close();
  }
}
