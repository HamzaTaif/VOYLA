import 'package:postgres/postgres.dart';
import 'package:viola_shared/viola_shared.dart';
import '../auth/security.dart';
import '../db/database.dart';

class JournalLineInput {
  final String accountCode;
  final int debitPaisa;
  final int creditPaisa;
  final int? supplierId;
  final String description;

  const JournalLineInput({
    required this.accountCode,
    this.debitPaisa = 0,
    this.creditPaisa = 0,
    this.supplierId,
    this.description = '',
  });
}

class AccountingService {
  final Database db;
  final SecurityService security;

  AccountingService(this.db, this.security);

  /// Standard Chart of Accounts codes seeded for every business.
  static const accCashInHand = '1010';
  static const accBankMain = '1020';
  static const accDigitalWallets = '1030';
  static const accCardSettlement = '1040';
  static const accInventory = '1200';
  static const accAccountsPayable = '2010';
  static const accSalesTaxPayable = '2100';
  static const accLoyaltyLiability = '2200';
  static const accOwnerEquity = '3010';
  static const accSalesRevenue = '4010';
  static const accSalesDiscounts = '4020';
  static const accSalesReturns = '4030';
  static const accCogs = '5010';
  static const accWasteExpense = '5020';
  static const accInventoryVariance = '5030';
  static const accRentExpense = '6010';
  static const accUtilitiesExpense = '6020';
  static const accStaffSalaries = '6030';
  static const accGeneralExpense = '6090';

  Future<Map<String, int>> _loadAccountIds(Session? session) async {
    final rows = await db.queryMaps('SELECT id, code FROM accounts', session: session);
    return {for (final r in rows) r['code'] as String: asInt(r['id'])};
  }

  Future<String> _nextVoucherNumber(String prefix, Session? session) async {
    final row = await db.queryOne(
      'SELECT COUNT(*) + 1 AS seq FROM journal_entries WHERE voucher_number LIKE @pat',
      params: {'pat': '$prefix-%'},
      session: session,
    );
    final seq = asInt(row?['seq'], 1);
    final datePart = PktTime.formatDate(DateTime.now()).replaceAll('-', '');
    return '$prefix-$datePart-${seq.toString().padLeft(4, '0')}';
  }

  /// Posts a balanced double-entry journal entry. Throws if debits != credits.
  Future<Map<String, dynamic>> postJournal({
    required int branchId,
    required String voucherType,
    required String voucherPrefix,
    required String entryDate,
    required String description,
    required List<JournalLineInput> lines,
    String referenceType = '',
    String referenceId = '',
    String? customVoucherNumber,
    int? createdByUserId,
    Session? session,
  }) async {
    final nonZero = lines.where((l) => l.debitPaisa > 0 || l.creditPaisa > 0).toList();
    if (nonZero.isEmpty) {
      throw const ApiException(400, 'Journal entry must contain at least one non-zero line.');
    }
    final totalDebit = nonZero.fold<int>(0, (s, l) => s + l.debitPaisa);
    final totalCredit = nonZero.fold<int>(0, (s, l) => s + l.creditPaisa);
    if (totalDebit != totalCredit) {
      throw ApiException(
        400,
        'Unbalanced journal entry: debit=$totalDebit paisa != credit=$totalCredit paisa',
      );
    }

    final accMap = await _loadAccountIds(session);
    final voucherNo = customVoucherNumber ?? await _nextVoucherNumber(voucherPrefix, session);

    final entry = await db.queryOne(
      '''
      INSERT INTO journal_entries (
        branch_id, voucher_number, voucher_type, entry_date, description,
        reference_type, reference_id, created_by_user_id
      ) VALUES (
        @branch_id, @voucher_number, @voucher_type, CAST(@entry_date AS DATE), @description,
        @reference_type, @reference_id, @created_by_user_id
      ) RETURNING *
      ''',
      params: {
        'branch_id': branchId,
        'voucher_number': voucherNo,
        'voucher_type': voucherType,
        'entry_date': entryDate,
        'description': description,
        'reference_type': referenceType,
        'reference_id': referenceId,
        'created_by_user_id': createdByUserId,
      },
      session: session,
    );
    final entryId = asInt(entry!['id']);

    for (final line in nonZero) {
      final accountId = accMap[line.accountCode];
      if (accountId == null) {
        throw ApiException(400, 'Unknown account code: ${line.accountCode}');
      }
      await db.execute(
        '''
        INSERT INTO journal_lines (
          journal_entry_id, account_id, supplier_id, description, debit_paisa, credit_paisa
        ) VALUES (
          @eid, @aid, @sid, @desc, @dr, @cr
        )
        ''',
        params: {
          'eid': entryId,
          'aid': accountId,
          'sid': line.supplierId,
          'desc': line.description.isEmpty ? description : line.description,
          'dr': line.debitPaisa,
          'cr': line.creditPaisa,
        },
        session: session,
      );
    }

    return entry;
  }

  /// Automatically posts sale revenue, discount, KPRA sales tax, payment methods, and recipe COGS.
  Future<Map<String, dynamic>> postSaleJournal({
    required int branchId,
    required int orderId,
    required String invoiceNumber,
    required String businessDate,
    required int subtotalPaisa,
    required int discountPaisa,
    required int taxPaisa,
    required List<Map<String, dynamic>> payments,
    required int cogsPaisa,
    int? userId,
    Session? session,
  }) async {
    final lines = <JournalLineInput>[];

    // Debit payment asset accounts
    for (final p in payments) {
      final method = p['payment_method'] as String;
      final amt = asInt(p['amount_paisa']);
      if (amt <= 0) continue;
      final accCode = _accountForPaymentMethod(method);
      lines.add(JournalLineInput(
        accountCode: accCode,
        debitPaisa: amt,
        description: 'Sale $invoiceNumber ($method)',
      ));
    }

    if (discountPaisa > 0) {
      lines.add(JournalLineInput(
        accountCode: accSalesDiscounts,
        debitPaisa: discountPaisa,
        description: 'Discount on $invoiceNumber',
      ));
    }

    // Credit gross sales & tax payable
    if (subtotalPaisa > 0) {
      lines.add(JournalLineInput(
        accountCode: accSalesRevenue,
        creditPaisa: subtotalPaisa,
        description: 'Sales revenue $invoiceNumber',
      ));
    }
    if (taxPaisa > 0) {
      lines.add(JournalLineInput(
        accountCode: accSalesTaxPayable,
        creditPaisa: taxPaisa,
        description: 'KPRA Sales Tax $invoiceNumber',
      ));
    }

    // Recipe COGS
    if (cogsPaisa > 0) {
      lines.add(JournalLineInput(
        accountCode: accCogs,
        debitPaisa: cogsPaisa,
        description: 'Recipe COGS $invoiceNumber',
      ));
      lines.add(JournalLineInput(
        accountCode: accInventory,
        creditPaisa: cogsPaisa,
        description: 'Inventory consumed $invoiceNumber',
      ));
    }

    return postJournal(
      branchId: branchId,
      voucherType: 'sales',
      voucherPrefix: 'SV',
      entryDate: businessDate,
      description: 'POS Sale Invoice $invoiceNumber',
      referenceType: 'order',
      referenceId: orderId.toString(),
      lines: lines,
      createdByUserId: userId,
      session: session,
    );
  }

  /// Posts double-entry refund/void journal (sales return + tax reversal + cash/bank refund + optional restock).
  Future<Map<String, dynamic>> postRefundJournal({
    required int branchId,
    required int refundId,
    required String refundNumber,
    required String invoiceNumber,
    required String businessDate,
    required int amountPaisa,
    required int taxPaisa,
    required int totalPaisa,
    required String paymentMethod,
    required int restockedCogsPaisa,
    int? userId,
    Session? session,
  }) async {
    final lines = <JournalLineInput>[
      JournalLineInput(
        accountCode: accSalesReturns,
        debitPaisa: amountPaisa,
        description: 'Refund $refundNumber for $invoiceNumber',
      ),
      if (taxPaisa > 0)
        JournalLineInput(
          accountCode: accSalesTaxPayable,
          debitPaisa: taxPaisa,
          description: 'KPRA Credit Note tax reversal $refundNumber',
        ),
      JournalLineInput(
        accountCode: _accountForPaymentMethod(paymentMethod),
        creditPaisa: totalPaisa,
        description: 'Refund paid ($paymentMethod) $refundNumber',
      ),
    ];

    if (restockedCogsPaisa > 0) {
      lines.add(JournalLineInput(
        accountCode: accInventory,
        debitPaisa: restockedCogsPaisa,
        description: 'Restocked inventory $refundNumber',
      ));
      lines.add(JournalLineInput(
        accountCode: accCogs,
        creditPaisa: restockedCogsPaisa,
        description: 'COGS reversal on restock $refundNumber',
      ));
    }

    return postJournal(
      branchId: branchId,
      voucherType: 'refund',
      voucherPrefix: 'RV',
      entryDate: businessDate,
      description: 'Refund / Void $refundNumber (Invoice $invoiceNumber)',
      referenceType: 'order_refund',
      referenceId: refundId.toString(),
      lines: lines,
      createdByUserId: userId,
      session: session,
    );
  }

  /// Creates a traceable reversal entry for a posted journal entry.
  Future<Map<String, dynamic>> reverseJournalEntry({
    required int entryId,
    required String reason,
    required AuthUser actor,
  }) async {
    security.requirePermission(actor, Permissions.accountingReverse);
    return db.runTx((tx) async {
      final orig = await db.queryOne(
        'SELECT * FROM journal_entries WHERE id = @id',
        params: {'id': entryId},
        session: tx,
      );
      if (orig == null) throw const ApiException(404, 'Journal entry not found');
      if (orig['status'] == 'reversed') {
        throw const ApiException(400, 'Journal entry has already been reversed.');
      }
      final origLines = await db.queryMaps(
        '''
        SELECT jl.*, a.code AS account_code
        FROM journal_lines jl
        JOIN accounts a ON a.id = jl.account_id
        WHERE jl.journal_entry_id = @id
        ''',
        params: {'id': entryId},
        session: tx,
      );
      final reversedLines = origLines
          .map((l) => JournalLineInput(
                accountCode: l['account_code'] as String,
                debitPaisa: asInt(l['credit_paisa']),
                creditPaisa: asInt(l['debit_paisa']),
                supplierId: l['supplier_id'] == null ? null : asInt(l['supplier_id']),
                description: 'Reversal of ${orig['voucher_number']}: ${l['description']}',
              ))
          .toList();

      final reversal = await postJournal(
        branchId: asInt(orig['branch_id']),
        voucherType: 'reversal',
        voucherPrefix: 'REV',
        entryDate: PktTime.formatDate(DateTime.now()),
        description: 'Reversal of ${orig['voucher_number']}: $reason',
        referenceType: 'journal_entry',
        referenceId: entryId.toString(),
        lines: reversedLines,
        createdByUserId: actor.id,
        session: tx,
      );
      final revId = asInt(reversal['id']);
      await db.execute(
        'UPDATE journal_entries SET status = \'reversed\', reversed_by_entry_id = @rev WHERE id = @id',
        params: {'rev': revId, 'id': entryId},
        session: tx,
      );
      await db.execute(
        'UPDATE journal_entries SET reverses_entry_id = @orig WHERE id = @rev',
        params: {'orig': entryId, 'rev': revId},
        session: tx,
      );

      await security.logAudit(
        db: db,
        branchId: asInt(orig['branch_id']),
        actorUserId: actor.id,
        approvedByUserId: actor.id,
        action: 'journal.reverse',
        entityType: 'journal_entry',
        entityId: entryId.toString(),
        reason: reason,
        before: {'voucher_number': orig['voucher_number'], 'status': 'posted'},
        after: {'reversal_voucher_number': reversal['voucher_number'], 'status': 'reversed'},
        session: tx,
      );
      return reversal;
    });
  }

  Future<Map<String, dynamic>> recordExpense({
    required int branchId,
    required String expenseDate,
    required int expenseAccountId,
    required int paymentAccountId,
    required int amountPaisa,
    required String payee,
    required String description,
    required AuthUser actor,
  }) async {
    security.requirePermission(actor, Permissions.accountingPost);
    if (amountPaisa <= 0) throw const ApiException(400, 'Expense amount must be positive.');
    return db.runTx((tx) async {
      final expAcc = await db.queryOne('SELECT code FROM accounts WHERE id = @id',
          params: {'id': expenseAccountId}, session: tx);
      final payAcc = await db.queryOne('SELECT code FROM accounts WHERE id = @id',
          params: {'id': paymentAccountId}, session: tx);
      if (expAcc == null || payAcc == null) {
        throw const ApiException(400, 'Invalid expense or payment account.');
      }

      final journal = await postJournal(
        branchId: branchId,
        voucherType: 'expense',
        voucherPrefix: 'EV',
        entryDate: expenseDate,
        description: 'Expense ($payee): $description',
        referenceType: 'expense',
        lines: [
          JournalLineInput(accountCode: expAcc['code'] as String, debitPaisa: amountPaisa, description: description),
          JournalLineInput(accountCode: payAcc['code'] as String, creditPaisa: amountPaisa, description: 'Paid to $payee'),
        ],
        createdByUserId: actor.id,
        session: tx,
      );

      final exp = await db.queryOne(
        '''
        INSERT INTO expenses (
          branch_id, voucher_number, expense_date, expense_account_id, payment_account_id,
          amount_paisa, payee, description, journal_entry_id, created_by_user_id
        ) VALUES (
          @bid, @vn, CAST(@dt AS DATE), @ea, @pa, @amt, @payee, @desc, @je, @uid
        ) RETURNING *
        ''',
        params: {
          'bid': branchId,
          'vn': journal['voucher_number'],
          'dt': expenseDate,
          'ea': expenseAccountId,
          'pa': paymentAccountId,
          'amt': amountPaisa,
          'payee': payee,
          'desc': description,
          'je': asInt(journal['id']),
          'uid': actor.id,
        },
        session: tx,
      );
      return exp!;
    });
  }

  Future<List<Map<String, dynamic>>> listAccounts() async {
    return db.queryMaps('''
      SELECT a.*,
        COALESCE(SUM(jl.debit_paisa), 0) AS total_debit_paisa,
        COALESCE(SUM(jl.credit_paisa), 0) AS total_credit_paisa
      FROM accounts a
      LEFT JOIN journal_lines jl ON jl.account_id = a.id
      GROUP BY a.id
      ORDER BY a.code
    ''');
  }

  Future<Map<String, dynamic>> getCashbook({String? fromDate, String? toDate, int? accountId}) async {
    final where = <String>["a.sub_type IN ('cash', 'bank')"];
    final params = <String, dynamic>{};
    if (accountId != null) {
      where.add('a.id = @aid');
      params['aid'] = accountId;
    }
    if (fromDate != null && fromDate.isNotEmpty) {
      where.add('je.entry_date >= CAST(@from AS DATE)');
      params['from'] = fromDate;
    }
    if (toDate != null && toDate.isNotEmpty) {
      where.add('je.entry_date <= CAST(@to AS DATE)');
      params['to'] = toDate;
    }

    final rows = await db.queryMaps(
      '''
      SELECT je.id AS journal_entry_id, je.voucher_number, je.voucher_type,
             je.entry_date::TEXT AS entry_date, je.description,
             a.code AS account_code, a.name AS account_name,
             jl.debit_paisa, jl.credit_paisa
      FROM journal_lines jl
      JOIN journal_entries je ON je.id = jl.journal_entry_id
      JOIN accounts a ON a.id = jl.account_id
      WHERE ${where.join(' AND ')}
      ORDER BY je.entry_date ASC, je.id ASC, jl.id ASC
      ''',
      params: params,
    );

    var running = 0;
    final entries = <Map<String, dynamic>>[];
    for (final r in rows) {
      running += asInt(r['debit_paisa']) - asInt(r['credit_paisa']);
      entries.add({...r, 'running_balance_paisa': running});
    }
    return {
      'entries': entries,
      'closing_balance_paisa': running,
    };
  }

  Future<Map<String, dynamic>> getTrialBalance({String? asOfDate}) async {
    final where = asOfDate != null && asOfDate.isNotEmpty
        ? 'AND je.entry_date <= CAST(@as_of AS DATE)'
        : '';
    final params = asOfDate != null && asOfDate.isNotEmpty ? {'as_of': asOfDate} : null;

    final rows = await db.queryMaps(
      '''
      SELECT a.id, a.code, a.name, a.account_type,
             COALESCE(SUM(jl.debit_paisa), 0) AS debit_paisa,
             COALESCE(SUM(jl.credit_paisa), 0) AS credit_paisa
      FROM accounts a
      LEFT JOIN journal_lines jl ON jl.account_id = a.id
      LEFT JOIN journal_entries je ON je.id = jl.journal_entry_id $where
      GROUP BY a.id
      HAVING COALESCE(SUM(jl.debit_paisa), 0) != 0 OR COALESCE(SUM(jl.credit_paisa), 0) != 0
      ORDER BY a.code
      ''',
      params: params,
    );

    var totalDr = 0;
    var totalCr = 0;
    final formatted = rows.map((r) {
      final dr = asInt(r['debit_paisa']);
      final cr = asInt(r['credit_paisa']);
      final net = dr - cr;
      final balDr = net > 0 ? net : 0;
      final balCr = net < 0 ? -net : 0;
      totalDr += balDr;
      totalCr += balCr;
      return {
        ...r,
        'balance_debit_paisa': balDr,
        'balance_credit_paisa': balCr,
      };
    }).toList();

    return {
      'as_of_date': asOfDate ?? PktTime.formatDate(DateTime.now()),
      'rows': formatted,
      'total_debit_paisa': totalDr,
      'total_credit_paisa': totalCr,
      'is_balanced': totalDr == totalCr,
    };
  }

  Future<Map<String, dynamic>> getProfitAndLoss({String? fromDate, String? toDate}) async {
    final where = <String>["a.account_type IN ('revenue', 'expense')"];
    final params = <String, dynamic>{};
    if (fromDate != null && fromDate.isNotEmpty) {
      where.add('je.entry_date >= CAST(@from AS DATE)');
      params['from'] = fromDate;
    }
    if (toDate != null && toDate.isNotEmpty) {
      where.add('je.entry_date <= CAST(@to AS DATE)');
      params['to'] = toDate;
    }

    final rows = await db.queryMaps(
      '''
      SELECT a.code, a.name, a.account_type, a.sub_type,
             COALESCE(SUM(jl.debit_paisa), 0) AS debit_paisa,
             COALESCE(SUM(jl.credit_paisa), 0) AS credit_paisa
      FROM journal_lines jl
      JOIN journal_entries je ON je.id = jl.journal_entry_id
      JOIN accounts a ON a.id = jl.account_id
      WHERE ${where.join(' AND ')}
      GROUP BY a.id
      ORDER BY a.code
      ''',
      params: params,
    );

    var revenue = 0;
    var cogs = 0;
    var operatingExpenses = 0;
    final revenueRows = <Map<String, dynamic>>[];
    final cogsRows = <Map<String, dynamic>>[];
    final expenseRows = <Map<String, dynamic>>[];

    for (final r in rows) {
      final type = r['account_type'] as String;
      final sub = r['sub_type'] as String;
      final dr = asInt(r['debit_paisa']);
      final cr = asInt(r['credit_paisa']);
      if (type == 'revenue') {
        final net = cr - dr;
        revenue += net;
        revenueRows.add({...r, 'amount_paisa': net});
      } else {
        final net = dr - cr;
        if (sub == 'cogs') {
          cogs += net;
          cogsRows.add({...r, 'amount_paisa': net});
        } else {
          operatingExpenses += net;
          expenseRows.add({...r, 'amount_paisa': net});
        }
      }
    }

    final grossProfit = revenue - cogs;
    final netProfit = grossProfit - operatingExpenses;

    return {
      'from_date': fromDate,
      'to_date': toDate,
      'revenue_rows': revenueRows,
      'cogs_rows': cogsRows,
      'expense_rows': expenseRows,
      'total_revenue_paisa': revenue,
      'total_cogs_paisa': cogs,
      'gross_profit_paisa': grossProfit,
      'total_operating_expenses_paisa': operatingExpenses,
      'net_profit_paisa': netProfit,
    };
  }

  Future<Map<String, dynamic>> getPayablesAging() async {
    final rows = await db.queryMaps('''
      SELECT si.id, si.invoice_number, si.voucher_number, si.supplier_id,
             s.name AS supplier_name, s.code AS supplier_code,
             si.invoice_date::TEXT AS invoice_date, si.due_date::TEXT AS due_date,
             si.total_paisa, si.paid_paisa,
             (si.total_paisa - si.paid_paisa) AS balance_paisa,
             GREATEST(0, ((NOW() AT TIME ZONE 'Asia/Karachi')::DATE - si.due_date)) AS days_overdue
      FROM supplier_invoices si
      JOIN suppliers s ON s.id = si.supplier_id
      WHERE si.status IN ('posted', 'partially_paid') AND (si.total_paisa - si.paid_paisa) > 0
      ORDER BY si.due_date ASC
    ''');

    var current = 0, d1_30 = 0, d31_60 = 0, d61_90 = 0, d90Plus = 0;
    for (final r in rows) {
      final bal = asInt(r['balance_paisa']);
      final overdue = asInt(r['days_overdue']);
      if (overdue <= 0) {
        current += bal;
      } else if (overdue <= 30) {
        d1_30 += bal;
      } else if (overdue <= 60) {
        d31_60 += bal;
      } else if (overdue <= 90) {
        d61_90 += bal;
      } else {
        d90Plus += bal;
      }
    }

    return {
      'invoices': rows,
      'buckets': {
        'current_paisa': current,
        'days_1_30_paisa': d1_30,
        'days_31_60_paisa': d31_60,
        'days_61_90_paisa': d61_90,
        'days_90_plus_paisa': d90Plus,
        'total_payable_paisa': current + d1_30 + d31_60 + d61_90 + d90Plus,
      },
    };
  }

  static String _accountForPaymentMethod(String method) {
    switch (method) {
      case 'cash':
        return accCashInHand;
      case 'card':
        return accCardSettlement;
      case 'jazzcash':
      case 'easypaisa':
        return accDigitalWallets;
      case 'bank_transfer':
        return accBankMain;
      case 'loyalty_points':
        return accLoyaltyLiability;
      default:
        return accCashInHand;
    }
  }
}
