import 'package:postgres/postgres.dart';
import 'package:viola_shared/viola_shared.dart';
import '../auth/security.dart';
import '../db/database.dart';
import 'accounting_service.dart';
import 'inventory_service.dart';

class SupplierService {
  final Database db;
  final SecurityService security;
  final AccountingService accounting;
  final InventoryService inventory;

  SupplierService(this.db, this.security, this.accounting, this.inventory);

  Future<Map<String, dynamic>> createSupplier({
    required int businessId,
    required String code,
    required String name,
    String contactPerson = '',
    String phone = '',
    String email = '',
    String address = '',
    String ntn = '',
    int paymentTermsDays = 15,
    int openingBalancePaisa = 0,
    required AuthUser actor,
  }) async {
    security.requirePermission(actor, Permissions.suppliersManage);
    final row = await db.queryOne(
      '''
      INSERT INTO suppliers (
        business_id, code, name, contact_person, phone, email, address, ntn,
        payment_terms_days, opening_balance_paisa
      ) VALUES (
        @bid, @code, @name, @cp, @phone, @email, @addr, @ntn, @terms, @ob
      ) RETURNING *
      ''',
      params: {
        'bid': businessId,
        'code': code.trim().toUpperCase(),
        'name': name.trim(),
        'cp': contactPerson,
        'phone': phone,
        'email': email,
        'addr': address,
        'ntn': ntn,
        'terms': paymentTermsDays,
        'ob': openingBalancePaisa,
      },
    );
    return row!;
  }

  Future<Map<String, dynamic>> createPurchaseOrder({
    required int branchId,
    required int supplierId,
    String? expectedDate,
    String notes = '',
    required List<Map<String, dynamic>> lines,
    required AuthUser actor,
  }) async {
    security.requirePermission(actor, Permissions.purchasesPost);
    if (lines.isEmpty) throw const ApiException(400, 'Purchase order requires at least one line.');

    return db.runTx((tx) async {
      final seqRow = await db.queryOne('SELECT COUNT(*) + 1 AS seq FROM purchase_orders', session: tx);
      final poNo = 'PO-${PktTime.formatDate(DateTime.now()).replaceAll('-', '').substring(2)}-${asInt(seqRow?['seq'], 1).toString().padLeft(4, '0')}';

      var total = 0;
      final parsed = <Map<String, dynamic>>[];
      for (final l in lines) {
        final ingId = asInt(l['ingredient_id']);
        final qty = asDouble(l['quantity']);
        final unit = (l['unit'] as String).trim();
        final unitPrice = asInt(l['unit_price_paisa']);
        final ing = await db.queryOne('SELECT base_unit FROM ingredients WHERE id = @id',
            params: {'id': ingId}, session: tx);
        if (ing == null) throw ApiException(400, 'Ingredient $ingId not found');
        final qtyBase = UnitConverter.convert(qty, unit, ing['base_unit'] as String);
        final lineTotal = (qty * unitPrice).round();
        total += lineTotal;
        parsed.add({
          'ingredient_id': ingId,
          'quantity_entered': qty,
          'unit_entered': UnitConverter.parse(unit).canonicalCode,
          'quantity_base': qtyBase,
          'unit_price_paisa': unitPrice,
          'line_total_paisa': lineTotal,
        });
      }

      final po = await db.queryOne(
        '''
        INSERT INTO purchase_orders (branch_id, supplier_id, po_number, status, expected_date, total_paisa, notes, created_by_user_id)
        VALUES (@bid, @sid, @pno, 'ordered', CAST(@ed AS DATE), @tot, @notes, @uid)
        RETURNING *
        ''',
        params: {
          'bid': branchId,
          'sid': supplierId,
          'pno': poNo,
          'ed': expectedDate,
          'tot': total,
          'notes': notes,
          'uid': actor.id,
        },
        session: tx,
      );
      final poId = asInt(po!['id']);
      for (final p in parsed) {
        await db.execute(
          '''
          INSERT INTO purchase_order_lines (
            purchase_order_id, ingredient_id, quantity_entered, unit_entered,
            quantity_base, unit_price_paisa, line_total_paisa
          ) VALUES (@pid, @ingredient_id, @quantity_entered, @unit_entered, @quantity_base, @unit_price_paisa, @line_total_paisa)
          ''',
          params: {'pid': poId, ...p},
          session: tx,
        );
      }
      return {...po, 'lines': parsed};
    });
  }

  /// Posts a Supplier Invoice (with duplicate invoice protection!), posts balanced Purchase Voucher
  /// (DR Inventory / CR Accounts Payable), and optionally receives stock immediately.
  Future<Map<String, dynamic>> postSupplierInvoice({
    required int branchId,
    required int supplierId,
    int? purchaseOrderId,
    int? storageLocationId,
    required String invoiceNumber,
    required String invoiceDate,
    String? dueDate,
    int taxPaisa = 0,
    bool receiveStockNow = false,
    String notes = '',
    required List<Map<String, dynamic>> lines,
    required AuthUser actor,
  }) async {
    security.requirePermission(actor, Permissions.purchasesPost);
    if (lines.isEmpty) throw const ApiException(400, 'Supplier invoice requires at least one line.');

    final cleanInv = invoiceNumber.trim();
    if (cleanInv.isEmpty) throw const ApiException(400, 'Supplier invoice number is required.');

    return db.runTx((tx) async {
      // Explicit duplicate invoice protection per supplier
      final dup = await db.queryOne(
        'SELECT id, voucher_number FROM supplier_invoices WHERE supplier_id = @sid AND LOWER(invoice_number) = LOWER(@inv)',
        params: {'sid': supplierId, 'inv': cleanInv},
        session: tx,
      );
      if (dup != null) {
        throw ApiException(
          409,
          'Duplicate supplier invoice "$cleanInv": already posted as voucher ${dup['voucher_number']}.',
        );
      }

      final supplier = await db.queryOne('SELECT * FROM suppliers WHERE id = @id',
          params: {'id': supplierId}, session: tx);
      if (supplier == null) throw ApiException(404, 'Supplier $supplierId not found');

      final slId = storageLocationId ?? await inventory.getDefaultStorageLocationId(branchId, session: tx);
      final terms = asInt(supplier['payment_terms_days'], 15);
      final invDateObj = DateTime.parse(invoiceDate);
      final effectiveDue = dueDate != null && dueDate.isNotEmpty
          ? dueDate
          : PktTime.formatDate(invDateObj.add(Duration(days: terms)));

      var subtotalPaisa = 0;
      final parsedLines = <Map<String, dynamic>>[];
      for (final l in lines) {
        final ingId = asInt(l['ingredient_id']);
        final qty = asDouble(l['quantity']);
        final unit = (l['unit'] as String).trim();
        final unitPrice = asInt(l['unit_price_paisa']);
        if (qty <= 0 || unitPrice < 0) {
          throw const ApiException(400, 'Line quantity must be > 0 and unit price >= 0.');
        }
        final ing = await db.queryOne('SELECT base_unit FROM ingredients WHERE id = @id',
            params: {'id': ingId}, session: tx);
        if (ing == null) throw ApiException(400, 'Ingredient $ingId not found');
        final qtyBase = UnitConverter.convert(qty, unit, ing['base_unit'] as String);
        final lineTotal = l['line_total_paisa'] != null ? asInt(l['line_total_paisa']) : (qty * unitPrice).round();
        subtotalPaisa += lineTotal;
        parsedLines.add({
          'ingredient_id': ingId,
          'quantity_entered': qty,
          'unit_entered': UnitConverter.parse(unit).canonicalCode,
          'quantity_base': qtyBase,
          'unit_price_paisa': unitPrice,
          'line_total_paisa': lineTotal,
        });
      }

      final totalPaisa = subtotalPaisa + taxPaisa;
      final seqRow = await db.queryOne('SELECT COUNT(*) + 1 AS seq FROM supplier_invoices', session: tx);
      final voucherNo = 'PV-${PktTime.formatDate(DateTime.now()).replaceAll('-', '').substring(2)}-${asInt(seqRow?['seq'], 1).toString().padLeft(4, '0')}';

      final invRow = await db.queryOne(
        '''
        INSERT INTO supplier_invoices (
          branch_id, supplier_id, purchase_order_id, storage_location_id,
          invoice_number, voucher_number, invoice_date, due_date,
          subtotal_paisa, tax_paisa, total_paisa, status, stock_received, notes, created_by_user_id
        ) VALUES (
          @bid, @sid, @poid, @slid,
          @ino, @vno, CAST(@idate AS DATE), CAST(@ddate AS DATE),
          @sub, @tax, @tot, 'posted', FALSE, @notes, @uid
        ) RETURNING *
        ''',
        params: {
          'bid': branchId,
          'sid': supplierId,
          'poid': purchaseOrderId,
          'slid': slId,
          'ino': cleanInv,
          'vno': voucherNo,
          'idate': invoiceDate,
          'ddate': effectiveDue,
          'sub': subtotalPaisa,
          'tax': taxPaisa,
          'tot': totalPaisa,
          'notes': notes,
          'uid': actor.id,
        },
        session: tx,
      );
      final invId = asInt(invRow!['id']);

      for (final p in parsedLines) {
        await db.execute(
          '''
          INSERT INTO supplier_invoice_lines (
            supplier_invoice_id, ingredient_id, quantity_entered, unit_entered,
            quantity_base, unit_price_paisa, line_total_paisa
          ) VALUES (@iid, @ingredient_id, @quantity_entered, @unit_entered, @quantity_base, @unit_price_paisa, @line_total_paisa)
          ''',
          params: {'iid': invId, ...p},
          session: tx,
        );
      }

      // Post Purchase Accounting Voucher: DR Inventory / CR Accounts Payable (tagged with supplier_id)
      await accounting.postJournal(
        branchId: branchId,
        voucherType: 'purchase',
        voucherPrefix: 'PV',
        customVoucherNumber: voucherNo,
        entryDate: invoiceDate,
        description: 'Supplier Purchase Invoice $cleanInv — ${supplier['name']}',
        referenceType: 'supplier_invoice',
        referenceId: invId.toString(),
        lines: [
          JournalLineInput(
            accountCode: AccountingService.accInventory,
            debitPaisa: totalPaisa,
            description: 'Inventory purchased ($cleanInv)',
          ),
          JournalLineInput(
            accountCode: AccountingService.accAccountsPayable,
            creditPaisa: totalPaisa,
            supplierId: supplierId,
            description: 'Payable to ${supplier['name']} ($cleanInv)',
          ),
        ],
        createdByUserId: actor.id,
        session: tx,
      );

      if (receiveStockNow) {
        await _receiveStockInTx(invId, actor.id, tx);
      }

      if (purchaseOrderId != null) {
        await db.execute("UPDATE purchase_orders SET status = 'received' WHERE id = @id",
            params: {'id': purchaseOrderId}, session: tx);
      }

      await security.logAudit(
        db: db,
        branchId: branchId,
        actorUserId: actor.id,
        action: 'supplier_invoice.post',
        entityType: 'supplier_invoice',
        entityId: invId.toString(),
        after: {'voucher_number': voucherNo, 'invoice_number': cleanInv, 'total_paisa': totalPaisa},
        session: tx,
      );

      return getPurchaseVoucher(invId, session: tx);
    });
  }

  /// Receives stock for an already posted supplier invoice (idempotent — won't double-receive!).
  Future<Map<String, dynamic>> receiveStockForInvoice({
    required int supplierInvoiceId,
    required AuthUser actor,
  }) async {
    security.requirePermission(actor, Permissions.purchasesPost);
    return db.runTx((tx) async {
      await _receiveStockInTx(supplierInvoiceId, actor.id, tx);
      return getPurchaseVoucher(supplierInvoiceId, session: tx);
    });
  }

  Future<void> _receiveStockInTx(int invId, int actorUserId, Session tx) async {
    final inv = await db.queryOne('SELECT * FROM supplier_invoices WHERE id = @id FOR UPDATE',
        params: {'id': invId}, session: tx);
    if (inv == null) throw const ApiException(404, 'Supplier invoice not found');
    if (inv['stock_received'] == true) return; // Idempotent

    final lines = await db.queryMaps(
      'SELECT * FROM supplier_invoice_lines WHERE supplier_invoice_id = @id',
      params: {'id': invId},
      session: tx,
    );

    for (final l in lines) {
      final qtyBase = asDouble(l['quantity_base']);
      final lineTotal = asInt(l['line_total_paisa']);
      final costPerBase = qtyBase > 0 ? lineTotal / qtyBase : 0.0;
      await inventory.recordMovement(
        branchId: asInt(inv['branch_id']),
        storageLocationId: asInt(inv['storage_location_id']),
        ingredientId: asInt(l['ingredient_id']),
        movementType: 'purchase_receipt',
        quantityEntered: asDouble(l['quantity_entered']),
        unitEntered: l['unit_entered'] as String,
        isInbound: true,
        unitCostPerBasePaisa: costPerBase,
        referenceType: 'supplier_invoice',
        referenceId: invId.toString(),
        notes: 'Received against ${inv['voucher_number']} (${inv['invoice_number']})',
        actorUserId: actorUserId,
        idempotencyKey: 'grn_inv_${invId}_line_${l['id']}',
        session: tx,
      );
    }

    await db.execute(
      'UPDATE supplier_invoices SET stock_received = TRUE, received_at = NOW() WHERE id = @id',
      params: {'id': invId},
      session: tx,
    );
  }

  /// Records a purchase return against a supplier invoice (deducts stock & reduces AP).
  Future<Map<String, dynamic>> recordPurchaseReturn({
    required int branchId,
    required int supplierId,
    int? supplierInvoiceId,
    required int ingredientId,
    required double quantity,
    required String unit,
    required int totalPaisa,
    required String reason,
    required AuthUser actor,
  }) async {
    security.requirePermission(actor, Permissions.purchasesPost);
    return db.runTx((tx) async {
      final slId = await inventory.getDefaultStorageLocationId(branchId, session: tx);
      final seqRow = await db.queryOne('SELECT COUNT(*) + 1 AS seq FROM purchase_returns', session: tx);
      final retNo = 'PR-${PktTime.formatDate(DateTime.now()).replaceAll('-', '').substring(2)}-${asInt(seqRow?['seq'], 1).toString().padLeft(4, '0')}';

      final ret = await db.queryOne(
        '''
        INSERT INTO purchase_returns (branch_id, supplier_id, supplier_invoice_id, return_number, return_date, total_paisa, reason, created_by_user_id)
        VALUES (@bid, @sid, @siid, @rno, CURRENT_DATE, @tot, @reason, @uid)
        RETURNING *
        ''',
        params: {
          'bid': branchId,
          'sid': supplierId,
          'siid': supplierInvoiceId,
          'rno': retNo,
          'tot': totalPaisa,
          'reason': reason,
          'uid': actor.id,
        },
        session: tx,
      );

      await inventory.recordMovement(
        branchId: branchId,
        storageLocationId: slId,
        ingredientId: ingredientId,
        movementType: 'purchase_return',
        quantityEntered: quantity,
        unitEntered: unit,
        isInbound: false,
        referenceType: 'purchase_return',
        referenceId: ret!['id'].toString(),
        notes: 'Purchase return $retNo: $reason',
        actorUserId: actor.id,
        session: tx,
      );

      await accounting.postJournal(
        branchId: branchId,
        voucherType: 'purchase',
        voucherPrefix: 'PR',
        customVoucherNumber: retNo,
        entryDate: PktTime.formatDate(DateTime.now()),
        description: 'Purchase Return $retNo: $reason',
        referenceType: 'purchase_return',
        referenceId: ret['id'].toString(),
        lines: [
          JournalLineInput(
            accountCode: AccountingService.accAccountsPayable,
            debitPaisa: totalPaisa,
            supplierId: supplierId,
          ),
          JournalLineInput(
            accountCode: AccountingService.accInventory,
            creditPaisa: totalPaisa,
          ),
        ],
        createdByUserId: actor.id,
        session: tx,
      );

      return ret;
    });
  }

  /// Records a full or partial supplier payment linked to specific supplier invoices.
  Future<Map<String, dynamic>> recordSupplierPayment({
    required int branchId,
    required int supplierId,
    required String paymentDate,
    required int paymentAccountId,
    required String paymentMethod,
    String referenceNo = '',
    String notes = '',
    required List<Map<String, dynamic>> allocations, // [{supplier_invoice_id, allocated_paisa}]
    String? idempotencyKey,
    required AuthUser actor,
  }) async {
    security.requirePermission(actor, Permissions.supplierPay);
    if (allocations.isEmpty) {
      throw const ApiException(400, 'Specify at least one invoice allocation for the supplier payment.');
    }

    if (idempotencyKey != null && idempotencyKey.isNotEmpty) {
      final existing = await db.queryOne('SELECT id FROM supplier_payments WHERE idempotency_key = @k',
          params: {'k': idempotencyKey});
      if (existing != null) return getPaymentVoucher(asInt(existing['id']));
    }

    return db.runTx((tx) async {
      final supplier = await db.queryOne('SELECT * FROM suppliers WHERE id = @id',
          params: {'id': supplierId}, session: tx);
      if (supplier == null) throw ApiException(404, 'Supplier $supplierId not found');

      final payAcc = await db.queryOne('SELECT * FROM accounts WHERE id = @id',
          params: {'id': paymentAccountId}, session: tx);
      if (payAcc == null) throw const ApiException(400, 'Invalid cash/bank payment account.');

      var totalPaymentPaisa = 0;
      for (final a in allocations) {
        final invId = asInt(a['supplier_invoice_id']);
        final amt = asInt(a['allocated_paisa']);
        if (amt <= 0) throw const ApiException(400, 'Allocated amount must be positive.');
        final inv = await db.queryOne(
          'SELECT * FROM supplier_invoices WHERE id = @id AND supplier_id = @sid FOR UPDATE',
          params: {'id': invId, 'sid': supplierId},
          session: tx,
        );
        if (inv == null) throw ApiException(404, 'Supplier invoice $invId not found for this supplier.');
        final remaining = asInt(inv['total_paisa']) - asInt(inv['paid_paisa']);
        if (amt > remaining) {
          throw ApiException(
            400,
            'Payment ${Money(amt)} exceeds remaining balance ${Money(remaining)} on invoice ${inv['invoice_number']}.',
          );
        }
        totalPaymentPaisa += amt;
      }

      final seqRow = await db.queryOne('SELECT COUNT(*) + 1 AS seq FROM supplier_payments', session: tx);
      final voucherNo = 'SPV-${PktTime.formatDate(DateTime.now()).replaceAll('-', '').substring(2)}-${asInt(seqRow?['seq'], 1).toString().padLeft(4, '0')}';

      final journal = await accounting.postJournal(
        branchId: branchId,
        voucherType: 'supplier_payment',
        voucherPrefix: 'SPV',
        customVoucherNumber: voucherNo,
        entryDate: paymentDate,
        description: 'Supplier Payment $voucherNo to ${supplier['name']} ($paymentMethod)',
        referenceType: 'supplier_payment',
        lines: [
          JournalLineInput(
            accountCode: AccountingService.accAccountsPayable,
            debitPaisa: totalPaymentPaisa,
            supplierId: supplierId,
            description: 'Payment to ${supplier['name']}',
          ),
          JournalLineInput(
            accountCode: payAcc['code'] as String,
            creditPaisa: totalPaymentPaisa,
            description: 'Paid via ${payAcc['name']} ($referenceNo)',
          ),
        ],
        createdByUserId: actor.id,
        session: tx,
      );

      final payRow = await db.queryOne(
        '''
        INSERT INTO supplier_payments (
          branch_id, supplier_id, voucher_number, payment_date, payment_account_id,
          payment_method, reference_no, total_paisa, notes, journal_entry_id,
          created_by_user_id, idempotency_key
        ) VALUES (
          @bid, @sid, @vno, CAST(@pdate AS DATE), @paid,
          @pm, @ref, @tot, @notes, @jeid, @uid, @ikey
        ) RETURNING *
        ''',
        params: {
          'bid': branchId,
          'sid': supplierId,
          'vno': voucherNo,
          'pdate': paymentDate,
          'paid': paymentAccountId,
          'pm': paymentMethod,
          'ref': referenceNo,
          'tot': totalPaymentPaisa,
          'notes': notes,
          'jeid': asInt(journal['id']),
          'uid': actor.id,
          'ikey': idempotencyKey,
        },
        session: tx,
      );
      final paymentId = asInt(payRow!['id']);

      // Update reference_id on journal
      await db.execute('UPDATE journal_entries SET reference_id = @rid WHERE id = @id',
          params: {'rid': paymentId.toString(), 'id': asInt(journal['id'])}, session: tx);

      // Apply allocations & update invoice statuses
      for (final a in allocations) {
        final invId = asInt(a['supplier_invoice_id']);
        final amt = asInt(a['allocated_paisa']);
        await db.execute(
          'INSERT INTO supplier_payment_allocations (supplier_payment_id, supplier_invoice_id, allocated_paisa) VALUES (@pid, @iid, @amt)',
          params: {'pid': paymentId, 'iid': invId, 'amt': amt},
          session: tx,
        );
        await db.execute(
          '''
          UPDATE supplier_invoices
          SET paid_paisa = paid_paisa + @amt,
              status = CASE WHEN paid_paisa + @amt >= total_paisa THEN 'paid' ELSE 'partially_paid' END
          WHERE id = @iid
          ''',
          params: {'amt': amt, 'iid': invId},
          session: tx,
        );
      }

      await security.logAudit(
        db: db,
        branchId: branchId,
        actorUserId: actor.id,
        action: 'supplier_payment.record',
        entityType: 'supplier_payment',
        entityId: paymentId.toString(),
        after: {'voucher_number': voucherNo, 'total_paisa': totalPaymentPaisa, 'allocations': allocations},
        session: tx,
      );

      return getPaymentVoucher(paymentId, session: tx);
    });
  }

  /// Returns a supplier's chronological ledger with running balance.
  /// Each row includes `entry_type` (`purchase` | `payment` | `return`) and `voucher_id`
  /// so clicking a purchase opens its Purchase Voucher and clicking a payment opens its Payment Voucher!
  Future<Map<String, dynamic>> getSupplierLedger(int supplierId) async {
    final supplier = await db.queryOne('SELECT * FROM suppliers WHERE id = @id', params: {'id': supplierId});
    if (supplier == null) throw ApiException(404, 'Supplier $supplierId not found');

    final invoices = await db.queryMaps(
      '''
      SELECT id, invoice_number, voucher_number, invoice_date::TEXT AS tx_date,
             due_date::TEXT AS due_date, total_paisa, paid_paisa,
             (total_paisa - paid_paisa) AS balance_paisa, status, stock_received, created_at
      FROM supplier_invoices
      WHERE supplier_id = @sid
      ORDER BY invoice_date ASC, id ASC
      ''',
      params: {'sid': supplierId},
    );

    final payments = await db.queryMaps(
      '''
      SELECT sp.id, sp.voucher_number, sp.payment_date::TEXT AS tx_date,
             sp.payment_method, sp.reference_no, sp.total_paisa, a.name AS payment_account_name, sp.created_at
      FROM supplier_payments sp
      JOIN accounts a ON a.id = sp.payment_account_id
      WHERE sp.supplier_id = @sid
      ORDER BY sp.payment_date ASC, sp.id ASC
      ''',
      params: {'sid': supplierId},
    );

    final returns = await db.queryMaps(
      '''
      SELECT id, return_number AS voucher_number, return_date::TEXT AS tx_date,
             total_paisa, reason, created_at
      FROM purchase_returns
      WHERE supplier_id = @sid
      ORDER BY return_date ASC, id ASC
      ''',
      params: {'sid': supplierId},
    );

    final entries = <Map<String, dynamic>>[];
    for (final inv in invoices) {
      entries.add({
        'entry_type': 'purchase',
        'voucher_id': inv['id'],
        'voucher_number': inv['voucher_number'],
        'reference': inv['invoice_number'],
        'date': inv['tx_date'],
        'due_date': inv['due_date'],
        'description': 'Purchase Invoice ${inv['invoice_number']} (${inv['status']})',
        'debit_paisa': 0,
        'credit_paisa': asInt(inv['total_paisa']),
        'sort_ts': inv['created_at'],
      });
    }
    for (final pay in payments) {
      entries.add({
        'entry_type': 'payment',
        'voucher_id': pay['id'],
        'voucher_number': pay['voucher_number'],
        'reference': pay['reference_no'],
        'date': pay['tx_date'],
        'description': 'Payment via ${pay['payment_method']} (${pay['payment_account_name']})',
        'debit_paisa': asInt(pay['total_paisa']),
        'credit_paisa': 0,
        'sort_ts': pay['created_at'],
      });
    }
    for (final ret in returns) {
      entries.add({
        'entry_type': 'return',
        'voucher_id': ret['id'],
        'voucher_number': ret['voucher_number'],
        'reference': ret['voucher_number'],
        'date': ret['tx_date'],
        'description': 'Purchase Return: ${ret['reason']}',
        'debit_paisa': asInt(ret['total_paisa']),
        'credit_paisa': 0,
        'sort_ts': ret['created_at'],
      });
    }

    entries.sort((a, b) {
      final d = (a['date'] as String).compareTo(b['date'] as String);
      if (d != 0) return d;
      return (a['sort_ts'] as String).compareTo(b['sort_ts'] as String);
    });

    // Positive running balance = amount owed TO supplier
    var running = asInt(supplier['opening_balance_paisa']);
    final ledgerRows = <Map<String, dynamic>>[];
    if (running != 0) {
      ledgerRows.add({
        'entry_type': 'opening',
        'voucher_id': null,
        'voucher_number': 'OPENING',
        'date': '',
        'description': 'Opening Balance',
        'debit_paisa': 0,
        'credit_paisa': running,
        'running_balance_paisa': running,
      });
    }
    for (final e in entries) {
      running += asInt(e['credit_paisa']) - asInt(e['debit_paisa']);
      ledgerRows.add({...e, 'running_balance_paisa': running});
    }

    return {
      'supplier': supplier,
      'opening_balance_paisa': asInt(supplier['opening_balance_paisa']),
      'closing_balance_paisa': running,
      'invoices': invoices,
      'ledger': ledgerRows,
    };
  }

  /// Full Purchase Voucher detail (opened by clicking a purchase in the Supplier Ledger).
  Future<Map<String, dynamic>> getPurchaseVoucher(int invoiceId, {Session? session}) async {
    final inv = await db.queryOne(
      '''
      SELECT si.*, s.name AS supplier_name, s.code AS supplier_code, s.phone AS supplier_phone,
             sl.name AS storage_location_name, b.name AS branch_name
      FROM supplier_invoices si
      JOIN suppliers s ON s.id = si.supplier_id
      JOIN storage_locations sl ON sl.id = si.storage_location_id
      JOIN branches b ON b.id = si.branch_id
      WHERE si.id = @id
      ''',
      params: {'id': invoiceId},
      session: session,
    );
    if (inv == null) throw ApiException(404, 'Purchase voucher $invoiceId not found');

    final lines = await db.queryMaps(
      '''
      SELECT sil.*, i.sku AS ingredient_sku, i.name AS ingredient_name, i.base_unit
      FROM supplier_invoice_lines sil
      JOIN ingredients i ON i.id = sil.ingredient_id
      WHERE sil.supplier_invoice_id = @id
      ORDER BY sil.id ASC
      ''',
      params: {'id': invoiceId},
      session: session,
    );

    final linkedPayments = await db.queryMaps(
      '''
      SELECT sp.id AS payment_id, sp.voucher_number, sp.payment_date::TEXT AS payment_date,
             sp.payment_method, spa.allocated_paisa
      FROM supplier_payment_allocations spa
      JOIN supplier_payments sp ON sp.id = spa.supplier_payment_id
      WHERE spa.supplier_invoice_id = @id
      ORDER BY sp.payment_date ASC
      ''',
      params: {'id': invoiceId},
      session: session,
    );

    final journal = await db.queryOne(
      "SELECT * FROM journal_entries WHERE reference_type = 'supplier_invoice' AND reference_id = @id LIMIT 1",
      params: {'id': invoiceId.toString()},
      session: session,
    );

    return {
      ...inv,
      'balance_paisa': asInt(inv['total_paisa']) - asInt(inv['paid_paisa']),
      'lines': lines,
      'linked_payments': linkedPayments,
      'journal_entry': journal,
    };
  }

  /// Full Payment Voucher detail (opened by clicking a payment in the Supplier Ledger).
  Future<Map<String, dynamic>> getPaymentVoucher(int paymentId, {Session? session}) async {
    final pay = await db.queryOne(
      '''
      SELECT sp.*, s.name AS supplier_name, s.code AS supplier_code,
             a.code AS payment_account_code, a.name AS payment_account_name,
             b.name AS branch_name, u.full_name AS created_by_name
      FROM supplier_payments sp
      JOIN suppliers s ON s.id = sp.supplier_id
      JOIN accounts a ON a.id = sp.payment_account_id
      JOIN branches b ON b.id = sp.branch_id
      LEFT JOIN users u ON u.id = sp.created_by_user_id
      WHERE sp.id = @id
      ''',
      params: {'id': paymentId},
      session: session,
    );
    if (pay == null) throw ApiException(404, 'Payment voucher $paymentId not found');

    final allocations = await db.queryMaps(
      '''
      SELECT spa.allocated_paisa, si.id AS supplier_invoice_id,
             si.invoice_number, si.voucher_number AS invoice_voucher_number,
             si.invoice_date::TEXT AS invoice_date, si.total_paisa, si.paid_paisa,
             (si.total_paisa - si.paid_paisa) AS remaining_balance_paisa
      FROM supplier_payment_allocations spa
      JOIN supplier_invoices si ON si.id = spa.supplier_invoice_id
      WHERE spa.supplier_payment_id = @id
      ORDER BY si.invoice_date ASC
      ''',
      params: {'id': paymentId},
      session: session,
    );

    final journalLines = pay['journal_entry_id'] == null
        ? <Map<String, dynamic>>[]
        : await db.queryMaps(
            '''
            SELECT jl.*, a.code AS account_code, a.name AS account_name
            FROM journal_lines jl
            JOIN accounts a ON a.id = jl.account_id
            WHERE jl.journal_entry_id = @jeid
            ORDER BY jl.id ASC
            ''',
            params: {'jeid': asInt(pay['journal_entry_id'])},
            session: session,
          );

    return {
      ...pay,
      'linked_invoices': allocations,
      'journal_lines': journalLines,
    };
  }

  /// Edits an existing supplier invoice (manual or imported) with balanced accounting adjustment & audit trail.
  Future<Map<String, dynamic>> updateSupplierInvoice({
    required int invoiceId,
    String? invoiceNumber,
    String? invoiceDate,
    String? dueDate,
    int? taxPaisa,
    String? notes,
    List<Map<String, dynamic>>? lines,
    required String editReason,
    required AuthUser actor,
  }) async {
    security.requirePermission(actor, Permissions.purchasesPost);
    if (editReason.trim().isEmpty) {
      throw const ApiException(400, 'Please enter a reason for editing this supplier invoice.');
    }

    return db.runTx((tx) async {
      final orig = await db.queryOne('SELECT * FROM supplier_invoices WHERE id = @id FOR UPDATE',
          params: {'id': invoiceId}, session: tx);
      if (orig == null) throw ApiException(404, 'Supplier invoice $invoiceId not found');

      final oldTotal = asInt(orig['total_paisa']);
      final paid = asInt(orig['paid_paisa']);
      var newSubtotal = asInt(orig['subtotal_paisa']);
      final newTax = taxPaisa ?? asInt(orig['tax_paisa']);
      final newInvNo = (invoiceNumber != null && invoiceNumber.trim().isNotEmpty)
          ? invoiceNumber.trim()
          : orig['invoice_number'] as String;
      final newInvDate = (invoiceDate != null && invoiceDate.trim().isNotEmpty)
          ? invoiceDate.trim()
          : orig['invoice_date'].toString().substring(0, 10);
      final newDueDate = (dueDate != null && dueDate.trim().isNotEmpty)
          ? dueDate.trim()
          : orig['due_date'].toString().substring(0, 10);
      final newNotes = notes ?? (orig['notes'] as String? ?? '');

      if (lines != null && lines.isNotEmpty) {
        newSubtotal = 0;
        final parsed = <Map<String, dynamic>>[];
        for (final l in lines) {
          final ingId = asInt(l['ingredient_id']);
          final qty = asDouble(l['quantity']);
          final unit = (l['unit'] as String).trim();
          final unitPrice = asInt(l['unit_price_paisa']);
          if (qty <= 0 || unitPrice < 0) {
            throw const ApiException(400, 'Line quantity must be > 0 and unit price >= 0.');
          }
          final ing = await db.queryOne('SELECT base_unit FROM ingredients WHERE id = @id',
              params: {'id': ingId}, session: tx);
          if (ing == null) throw ApiException(400, 'Ingredient $ingId not found');
          final qtyBase = UnitConverter.convert(qty, unit, ing['base_unit'] as String);
          final lineTotal = (qty * unitPrice).round();
          newSubtotal += lineTotal;
          parsed.add({
            'ingredient_id': ingId,
            'quantity_entered': qty,
            'unit_entered': UnitConverter.parse(unit).canonicalCode,
            'quantity_base': qtyBase,
            'unit_price_paisa': unitPrice,
            'line_total_paisa': lineTotal,
          });
        }
        await db.execute('DELETE FROM supplier_invoice_lines WHERE supplier_invoice_id = @id',
            params: {'id': invoiceId}, session: tx);
        for (final p in parsed) {
          await db.execute(
            '''
            INSERT INTO supplier_invoice_lines (
              supplier_invoice_id, ingredient_id, quantity_entered, unit_entered,
              quantity_base, unit_price_paisa, line_total_paisa
            ) VALUES (@sid, @ingredient_id, @quantity_entered, @unit_entered, @quantity_base, @unit_price_paisa, @line_total_paisa)
            ''',
            params: {'sid': invoiceId, ...p},
            session: tx,
          );
        }
      }

      final newTotal = newSubtotal + newTax;
      if (newTotal < paid) {
        throw ApiException(
          400,
          'New invoice total (${Money(newTotal)}) cannot be less than already paid amount (${Money(paid)}).',
        );
      }
      final newStatus = paid == 0 ? 'posted' : (paid >= newTotal ? 'paid' : 'partially_paid');

      await db.execute(
        '''
        UPDATE supplier_invoices
        SET invoice_number = @ino,
            invoice_date = CAST(@idate AS DATE),
            due_date = CAST(@ddate AS DATE),
            subtotal_paisa = @sub,
            tax_paisa = @tax,
            total_paisa = @tot,
            status = @st,
            notes = @notes
        WHERE id = @id
        ''',
        params: {
          'id': invoiceId,
          'ino': newInvNo,
          'idate': newInvDate,
          'ddate': newDueDate,
          'sub': newSubtotal,
          'tax': newTax,
          'tot': newTotal,
          'st': newStatus,
          'notes': newNotes,
        },
        session: tx,
      );

      // Post delta accounting adjustment if total changed
      final delta = newTotal - oldTotal;
      if (delta != 0) {
        final absDelta = delta.abs();
        await accounting.postJournal(
          branchId: asInt(orig['branch_id']),
          voucherType: 'purchase',
          voucherPrefix: 'PVA',
          entryDate: PktTime.formatDate(DateTime.now()),
          description: 'Supplier invoice edit adjustment ($newInvNo): $editReason',
          referenceType: 'supplier_invoice',
          referenceId: invoiceId.toString(),
          lines: delta > 0
              ? [
                  JournalLineInput(accountCode: AccountingService.accInventory, debitPaisa: absDelta),
                  JournalLineInput(
                    accountCode: AccountingService.accAccountsPayable,
                    creditPaisa: absDelta,
                    supplierId: asInt(orig['supplier_id']),
                  ),
                ]
              : [
                  JournalLineInput(
                    accountCode: AccountingService.accAccountsPayable,
                    debitPaisa: absDelta,
                    supplierId: asInt(orig['supplier_id']),
                  ),
                  JournalLineInput(accountCode: AccountingService.accInventory, creditPaisa: absDelta),
                ],
          createdByUserId: actor.id,
          session: tx,
        );
      }

      await security.logAudit(
        db: db,
        branchId: asInt(orig['branch_id']),
        actorUserId: actor.id,
        action: 'supplier_invoice.edit',
        entityType: 'supplier_invoice',
        entityId: invoiceId.toString(),
        reason: editReason.trim(),
        before: {'invoice_number': orig['invoice_number'], 'total_paisa': oldTotal},
        after: {'invoice_number': newInvNo, 'total_paisa': newTotal},
        session: tx,
      );

      return getPurchaseVoucher(invoiceId, session: tx);
    });
  }
}
