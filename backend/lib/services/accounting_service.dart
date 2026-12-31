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
  static const accSafeVault = '1015';
  static const accBankMain = '1020';
  static const accDigitalWallets = '1030';
  static const accSadaPay = '1035';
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
      "SELECT nextval('journal_voucher_seq') AS seq",
      session: session,
    );
    final seq = asInt(row?['seq'], 1);
    final datePart = PktTime.formatDate(DateTime.now()).replaceAll('-', '');
    return '$prefix-$datePart-${seq.toString().padLeft(5, '0')}';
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

  Future<Map<String, dynamic>> getCashbook({
    String? fromDate,
    String? toDate,
    int? accountId,
    int? branchId,
  }) async {
    final where = <String>["a.sub_type IN ('cash', 'bank')"];
    final params = <String, dynamic>{};
    if (accountId != null) {
      where.add('a.id = @aid');
      params['aid'] = accountId;
    }
    if (branchId != null) {
      where.add('je.branch_id = @bid');
      params['bid'] = branchId;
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

  Future<Map<String, dynamic>> getTrialBalance({String? asOfDate, int? branchId}) async {
    final conds = <String>[];
    final params = <String, dynamic>{};
    if (asOfDate != null && asOfDate.isNotEmpty) {
      conds.add('je.entry_date <= CAST(@as_of AS DATE)');
      params['as_of'] = asOfDate;
    }
    if (branchId != null) {
      conds.add('je.branch_id = @bid');
      params['bid'] = branchId;
    }
    final condSql = conds.isEmpty ? 'TRUE' : conds.join(' AND ');

    final rows = await db.queryMaps(
      '''
      SELECT a.id, a.code, a.name, a.account_type,
             COALESCE(SUM(CASE WHEN $condSql THEN jl.debit_paisa ELSE 0 END), 0)::BIGINT AS debit_paisa,
             COALESCE(SUM(CASE WHEN $condSql THEN jl.credit_paisa ELSE 0 END), 0)::BIGINT AS credit_paisa
      FROM accounts a
      LEFT JOIN journal_lines jl ON jl.account_id = a.id
      LEFT JOIN journal_entries je ON je.id = jl.journal_entry_id
      GROUP BY a.id
      HAVING COALESCE(SUM(CASE WHEN $condSql THEN jl.debit_paisa ELSE 0 END), 0) != 0
          OR COALESCE(SUM(CASE WHEN $condSql THEN jl.credit_paisa ELSE 0 END), 0) != 0
      ORDER BY a.code
      ''',
      params: params.isEmpty ? null : params,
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
      'branch_id': branchId,
      'rows': formatted,
      'total_debit_paisa': totalDr,
      'total_credit_paisa': totalCr,
      'is_balanced': totalDr == totalCr,
    };
  }

  Future<Map<String, dynamic>> getProfitAndLoss({
    String? fromDate,
    String? toDate,
    int? branchId,
  }) async {
    final where = <String>["a.account_type IN ('revenue', 'expense')"];
    final entryWhere = <String>['TRUE'];
    final params = <String, dynamic>{};
    if (fromDate != null && fromDate.isNotEmpty) {
      where.add('je.entry_date >= CAST(@from AS DATE)');
      entryWhere.add('je.entry_date >= CAST(@from AS DATE)');
      params['from'] = fromDate;
    }
    if (toDate != null && toDate.isNotEmpty) {
      where.add('je.entry_date <= CAST(@to AS DATE)');
      entryWhere.add('je.entry_date <= CAST(@to AS DATE)');
      params['to'] = toDate;
    }
    if (branchId != null) {
      where.add('je.branch_id = @bid');
      entryWhere.add('je.branch_id = @bid');
      params['bid'] = branchId;
    }

    final rows = await db.queryMaps(
      '''
      SELECT a.code, a.name, a.account_type, a.sub_type,
             COALESCE(SUM(jl.debit_paisa), 0)::BIGINT AS debit_paisa,
             COALESCE(SUM(jl.credit_paisa), 0)::BIGINT AS credit_paisa
      FROM journal_lines jl
      JOIN journal_entries je ON je.id = jl.journal_entry_id
      JOIN accounts a ON a.id = jl.account_id
      WHERE ${where.join(' AND ')}
      GROUP BY a.id
      ORDER BY a.code
      ''',
      params: params,
    );

    final statsRow = await db.queryOne(
      '''
      SELECT COUNT(DISTINCT je.id)::INTEGER AS entry_count,
             COALESCE(SUM(jl.debit_paisa), 0)::BIGINT AS total_debit_paisa,
             COALESCE(SUM(jl.credit_paisa), 0)::BIGINT AS total_credit_paisa,
             MAX(je.created_at) AS last_posted_at
      FROM journal_entries je
      JOIN journal_lines jl ON jl.journal_entry_id = je.id
      WHERE ${entryWhere.join(' AND ')}
      ''',
      params: params,
    );

    var grossSales = 0;
    var salesDiscounts = 0;
    var salesReturns = 0;
    var revenue = 0;
    var cogs = 0;
    var wasteAndVariance = 0;
    var operatingExpenses = 0;
    final revenueRows = <Map<String, dynamic>>[];
    final cogsRows = <Map<String, dynamic>>[];
    final expenseRows = <Map<String, dynamic>>[];

    for (final r in rows) {
      final code = r['code'] as String;
      final type = r['account_type'] as String;
      final sub = r['sub_type'] as String;
      final dr = asInt(r['debit_paisa']);
      final cr = asInt(r['credit_paisa']);
      if (type == 'revenue') {
        final net = cr - dr;
        revenue += net;
        if (code == accSalesRevenue) grossSales += net;
        if (code == accSalesDiscounts) salesDiscounts += (dr - cr);
        if (code == accSalesReturns) salesReturns += (dr - cr);
        revenueRows.add({...r, 'amount_paisa': net});
      } else {
        final net = dr - cr;
        if (sub == 'cogs') {
          cogs += net;
          cogsRows.add({...r, 'amount_paisa': net});
        } else {
          if (code == accWasteExpense || code == accInventoryVariance) {
            wasteAndVariance += net;
          }
          operatingExpenses += net;
          expenseRows.add({...r, 'amount_paisa': net});
        }
      }
    }

    final grossProfit = revenue - cogs;
    final netProfit = grossProfit - operatingExpenses;
    final grossMarginPct = revenue > 0 ? double.parse(((grossProfit * 100.0) / revenue).toStringAsFixed(2)) : 0.0;
    final netMarginPct = revenue > 0 ? double.parse(((netProfit * 100.0) / revenue).toStringAsFixed(2)) : 0.0;
    final foodCostPct = revenue > 0 ? double.parse(((cogs * 100.0) / revenue).toStringAsFixed(2)) : 0.0;
    final totalDr = asInt(statsRow?['total_debit_paisa']);
    final totalCr = asInt(statsRow?['total_credit_paisa']);

    return {
      'from_date': fromDate,
      'to_date': toDate,
      'branch_id': branchId,
      'auto_posted': true,
      'auto_posted_entries_count': asInt(statsRow?['entry_count']),
      'last_posted_at': statsRow?['last_posted_at'],
      'books_balanced': totalDr == totalCr,
      'revenue_rows': revenueRows,
      'cogs_rows': cogsRows,
      'expense_rows': expenseRows,
      'gross_sales_paisa': grossSales,
      'sales_discounts_paisa': salesDiscounts,
      'sales_returns_paisa': salesReturns,
      'total_revenue_paisa': revenue,
      'total_cogs_paisa': cogs,
      'gross_profit_paisa': grossProfit,
      'gross_margin_percent': grossMarginPct,
      'food_cost_percent': foodCostPct,
      'waste_and_variance_paisa': wasteAndVariance,
      'total_operating_expenses_paisa': operatingExpenses,
      'net_profit_paisa': netProfit,
      'net_margin_percent': netMarginPct,
    };
  }

  /// Auto-generated General & Sub-Ledgers:
  /// - `sjl`: Auto SJL (Sales Journal Ledger) — every sale, discount, return, tax & recipe COGS entry
  /// - `cjl` / `cjl_cash`: Auto CJL (Cash & Bank Journal Ledger) — every cash, card, SadaPay, bank & safe movement
  /// - `cjl_cogs`: Auto Cost / COGS & Inventory Journal Ledger — recipe COGS, supplier purchases, waste & adjustments
  /// - `gl`: Auto GL (General Ledger) — full account-by-account ledger with opening, running & closing balances
  Future<Map<String, dynamic>> getAutoLedger({
    required String ledgerType, // sjl | cjl | cjl_cash | cjl_cogs | gl
    String? fromDate,
    String? toDate,
    int? branchId,
    int? accountId,
    String? search,
  }) async {
    final norm = ledgerType.trim().toLowerCase();
    final filterClauses = <String>[];
    final titleMap = {
      'sjl': 'Auto SJL — Sales Journal Ledger',
      'cjl': 'Auto CJL — Cash & Payment Journal Ledger',
      'cjl_cash': 'Auto CJL — Cash & Payment Journal Ledger',
      'cjl_cogs': 'Auto CJL — Cost / COGS & Stock Journal Ledger',
      'gl': 'Auto GL — General Ledger',
    };

    switch (norm) {
      case 'sjl':
        filterClauses.add("(je.voucher_type IN ('sales', 'refund') OR a.code IN ('4010', '4020', '4030', '2100'))");
        break;
      case 'cjl':
      case 'cjl_cash':
        filterClauses.add("a.sub_type IN ('cash', 'bank')");
        break;
      case 'cjl_cogs':
        filterClauses.add("(a.code IN ('5010', '5020', '5030', '1200') OR je.voucher_type IN ('purchase', 'waste', 'inventory_adjustment'))");
        break;
      case 'gl':
      default:
        filterClauses.add('TRUE');
        break;
    }

    final baseParams = <String, dynamic>{};
    if (branchId != null) {
      filterClauses.add('je.branch_id = @bid');
      baseParams['bid'] = branchId;
    }
    var creditNormalAccount = false;
    if (accountId != null) {
      filterClauses.add('a.id = @aid');
      baseParams['aid'] = accountId;
      final accRow = await db.queryOne('SELECT account_type FROM accounts WHERE id = @aid', params: {'aid': accountId});
      final at = (accRow?['account_type'] as String? ?? '');
      creditNormalAccount = at == 'revenue' || at == 'liability' || at == 'equity';
    }

    // Opening balance strictly before fromDate (for running balance continuity!)
    var openingBalance = 0;
    if (fromDate != null && fromDate.isNotEmpty) {
      final openRow = await db.queryOne(
        '''
        SELECT COALESCE(SUM(${creditNormalAccount ? 'jl.credit_paisa - jl.debit_paisa' : 'jl.debit_paisa - jl.credit_paisa'}), 0)::BIGINT AS bal
        FROM journal_lines jl
        JOIN journal_entries je ON je.id = jl.journal_entry_id
        JOIN accounts a ON a.id = jl.account_id
        WHERE ${filterClauses.join(' AND ')}
          AND je.entry_date < CAST(@from AS DATE)
        ''',
        params: {...baseParams, 'from': fromDate},
      );
      openingBalance = asInt(openRow?['bal']);
    }

    final periodClauses = <String>[...filterClauses];
    final periodParams = <String, dynamic>{...baseParams};
    if (fromDate != null && fromDate.isNotEmpty) {
      periodClauses.add('je.entry_date >= CAST(@from AS DATE)');
      periodParams['from'] = fromDate;
    }
    if (toDate != null && toDate.isNotEmpty) {
      periodClauses.add('je.entry_date <= CAST(@to AS DATE)');
      periodParams['to'] = toDate;
    }
    if (search != null && search.trim().isNotEmpty) {
      periodClauses.add(
        '(LOWER(je.voucher_number) LIKE LOWER(@q) OR LOWER(je.description) LIKE LOWER(@q) '
        'OR LOWER(jl.description) LIKE LOWER(@q) OR LOWER(a.name) LIKE LOWER(@q) OR LOWER(a.code) LIKE LOWER(@q))',
      );
      periodParams['q'] = '%${search.trim()}%';
    }

    final rows = await db.queryMaps(
      '''
      SELECT jl.id AS line_id,
             je.id AS journal_entry_id,
             je.branch_id,
             je.voucher_number,
             je.voucher_type,
             je.status,
             je.entry_date::TEXT AS entry_date,
             je.description AS entry_description,
             je.reference_type,
             je.reference_id,
             je.created_at,
             a.id AS account_id,
             a.code AS account_code,
             a.name AS account_name,
             a.account_type,
             a.sub_type,
             jl.description AS line_description,
             jl.debit_paisa,
             jl.credit_paisa
      FROM journal_lines jl
      JOIN journal_entries je ON je.id = jl.journal_entry_id
      JOIN accounts a ON a.id = jl.account_id
      WHERE ${periodClauses.join(' AND ')}
      ORDER BY je.entry_date ASC, je.id ASC, jl.id ASC
      LIMIT 1000
      ''',
      params: periodParams,
    );

    var running = openingBalance;
    var totalDebit = 0;
    var totalCredit = 0;
    var sjlGrossSales = 0;
    var sjlDiscounts = 0;
    var sjlReturns = 0;
    var sjlTax = 0;
    var sjlCogs = 0;
    final voucherIds = <int>{};
    final byAccount = <String, Map<String, dynamic>>{};
    final entries = <Map<String, dynamic>>[];

    for (final r in rows) {
      final dr = asInt(r['debit_paisa']);
      final cr = asInt(r['credit_paisa']);
      final code = r['account_code'] as String;
      final accType = (r['account_type'] as String? ?? 'asset');

      final delta = creditNormalAccount ? (cr - dr) : (dr - cr);
      running += delta;
      totalDebit += dr;
      totalCredit += cr;
      voucherIds.add(asInt(r['journal_entry_id']));

      if (code == accSalesRevenue) sjlGrossSales += (cr - dr);
      if (code == accSalesDiscounts) sjlDiscounts += (dr - cr);
      if (code == accSalesReturns) sjlReturns += (dr - cr);
      if (code == accSalesTaxPayable) sjlTax += (cr - dr);
      if (code == accCogs) sjlCogs += (dr - cr);

      final accAgg = byAccount.putIfAbsent(
        code,
        () => {
          'account_id': asInt(r['account_id']),
          'account_code': code,
          'account_name': r['account_name'],
          'account_type': accType,
          'sub_type': r['sub_type'],
          'debit_paisa': 0,
          'credit_paisa': 0,
          'net_paisa': 0,
          'line_count': 0,
        },
      );
      accAgg['debit_paisa'] = asInt(accAgg['debit_paisa']) + dr;
      accAgg['credit_paisa'] = asInt(accAgg['credit_paisa']) + cr;
      accAgg['net_paisa'] = (accType == 'revenue' || accType == 'liability' || accType == 'equity')
          ? asInt(accAgg['credit_paisa']) - asInt(accAgg['debit_paisa'])
          : asInt(accAgg['debit_paisa']) - asInt(accAgg['credit_paisa']);
      accAgg['line_count'] = asInt(accAgg['line_count']) + 1;

      entries.add({
        ...r,
        'running_balance_paisa': running,
      });
    }

    final accountSummary = byAccount.values.toList()
      ..sort((a, b) => (a['account_code'] as String).compareTo(b['account_code'] as String));

    return {
      'ledger_type': norm,
      'title': titleMap[norm] ?? 'Auto Ledger',
      'from_date': fromDate,
      'to_date': toDate,
      'branch_id': branchId,
      'account_id': accountId,
      'auto_posted': true,
      'opening_balance_paisa': openingBalance,
      'total_debit_paisa': totalDebit,
      'total_credit_paisa': totalCredit,
      'closing_balance_paisa': running,
      'voucher_count': voucherIds.length,
      'line_count': entries.length,
      'is_balanced': (norm == 'gl' && accountId == null) || (norm == 'sjl' && accountId == null)
          ? totalDebit == totalCredit
          : true,
      'sales_summary': {
        'gross_sales_paisa': sjlGrossSales,
        'discounts_paisa': sjlDiscounts,
        'returns_paisa': sjlReturns,
        'net_sales_paisa': sjlGrossSales - sjlDiscounts - sjlReturns,
        'tax_paisa': sjlTax,
        'cogs_paisa': sjlCogs,
      },
      'account_summary': accountSummary,
      'entries': entries,
    };
  }

  /// Compares Profit & Loss (P&L / Munafa) between two periods (e.g., Current Month vs Last Month,
  /// or any Day A vs Day B) with exact paisa & percentage deltas.
  Future<Map<String, dynamic>> compareProfitAndLoss({
    required String currentFrom,
    required String currentTo,
    required String previousFrom,
    required String previousTo,
    int? branchId,
  }) async {
    final current = await getProfitAndLoss(fromDate: currentFrom, toDate: currentTo, branchId: branchId);
    final previous = await getProfitAndLoss(fromDate: previousFrom, toDate: previousTo, branchId: branchId);

    Map<String, dynamic> diffMetric(String key) {
      final cur = asInt(current[key]);
      final prev = asInt(previous[key]);
      final delta = cur - prev;
      final pct = prev != 0
          ? double.parse(((delta * 100.0) / prev.abs()).toStringAsFixed(2))
          : (cur != 0 ? 100.0 : 0.0);
      return {
        'current_paisa': cur,
        'previous_paisa': prev,
        'delta_paisa': delta,
        'delta_percent': pct,
      };
    }

    return {
      'current_period': {'from_date': currentFrom, 'to_date': currentTo},
      'previous_period': {'from_date': previousFrom, 'to_date': previousTo},
      'current': current,
      'previous': previous,
      'comparison': {
        'gross_sales': diffMetric('gross_sales_paisa'),
        'discounts': diffMetric('sales_discounts_paisa'),
        'returns': diffMetric('sales_returns_paisa'),
        'revenue': diffMetric('total_revenue_paisa'),
        'cogs': diffMetric('total_cogs_paisa'),
        'gross_profit': diffMetric('gross_profit_paisa'),
        'waste': diffMetric('waste_and_variance_paisa'),
        'operating_expenses': diffMetric('total_operating_expenses_paisa'),
        'net_profit': diffMetric('net_profit_paisa'),
      },
    };
  }

  /// Edits an existing expense by reversing its original journal entry and posting a corrected balanced entry.
  Future<Map<String, dynamic>> updateExpense({
    required int expenseId,
    required String expenseDate,
    required int expenseAccountId,
    required int paymentAccountId,
    required int amountPaisa,
    required String payee,
    required String description,
    required String editReason,
    required AuthUser actor,
  }) async {
    security.requirePermission(actor, Permissions.accountingPost);
    if (amountPaisa <= 0) throw const ApiException(400, 'Expense amount must be positive.');
    if (editReason.trim().isEmpty) {
      throw const ApiException(400, 'Please enter a reason for editing this expense.');
    }

    return db.runTx((tx) async {
      final orig = await db.queryOne('SELECT * FROM expenses WHERE id = @id FOR UPDATE',
          params: {'id': expenseId}, session: tx);
      if (orig == null) throw const ApiException(404, 'Expense not found');

      final expAcc = await db.queryOne('SELECT code FROM accounts WHERE id = @id',
          params: {'id': expenseAccountId}, session: tx);
      final payAcc = await db.queryOne('SELECT code FROM accounts WHERE id = @id',
          params: {'id': paymentAccountId}, session: tx);
      if (expAcc == null || payAcc == null) {
        throw const ApiException(400, 'Invalid expense or payment account.');
      }

      // Reverse original journal entry cleanly
      if (orig['journal_entry_id'] != null) {
        final origJeId = asInt(orig['journal_entry_id']);
        final origJe = await db.queryOne('SELECT * FROM journal_entries WHERE id = @id',
            params: {'id': origJeId}, session: tx);
        if (origJe != null && origJe['status'] != 'reversed') {
          final origLines = await db.queryMaps(
            '''
            SELECT jl.*, a.code AS account_code
            FROM journal_lines jl JOIN accounts a ON a.id = jl.account_id
            WHERE jl.journal_entry_id = @id
            ''',
            params: {'id': origJeId},
            session: tx,
          );
          final rev = await postJournal(
            branchId: asInt(orig['branch_id']),
            voucherType: 'reversal',
            voucherPrefix: 'REV',
            entryDate: PktTime.formatDate(DateTime.now()),
            description: 'Expense edit reversal (${orig['voucher_number']}): $editReason',
            referenceType: 'expense',
            referenceId: expenseId.toString(),
            lines: origLines
                .map((l) => JournalLineInput(
                      accountCode: l['account_code'] as String,
                      debitPaisa: asInt(l['credit_paisa']),
                      creditPaisa: asInt(l['debit_paisa']),
                      description: 'Reversal on edit: ${l['description']}',
                    ))
                .toList(),
            createdByUserId: actor.id,
            session: tx,
          );
          await db.execute(
            "UPDATE journal_entries SET status = 'reversed', reversed_by_entry_id = @rev WHERE id = @id",
            params: {'rev': asInt(rev['id']), 'id': origJeId},
            session: tx,
          );
        }
      }

      // Post new balanced journal
      final newJe = await postJournal(
        branchId: asInt(orig['branch_id']),
        voucherType: 'expense',
        voucherPrefix: 'EV',
        entryDate: expenseDate,
        description: 'Expense ($payee): $description',
        referenceType: 'expense',
        referenceId: expenseId.toString(),
        lines: [
          JournalLineInput(accountCode: expAcc['code'] as String, debitPaisa: amountPaisa, description: description),
          JournalLineInput(accountCode: payAcc['code'] as String, creditPaisa: amountPaisa, description: 'Paid to $payee'),
        ],
        createdByUserId: actor.id,
        session: tx,
      );

      final updated = await db.queryOne(
        '''
        UPDATE expenses
        SET expense_date = CAST(@dt AS DATE),
            expense_account_id = @ea,
            payment_account_id = @pa,
            amount_paisa = @amt,
            payee = @payee,
            description = @desc,
            voucher_number = @vn,
            journal_entry_id = @je
        WHERE id = @id
        RETURNING *
        ''',
        params: {
          'id': expenseId,
          'dt': expenseDate,
          'ea': expenseAccountId,
          'pa': paymentAccountId,
          'amt': amountPaisa,
          'payee': payee,
          'desc': description,
          'vn': newJe['voucher_number'],
          'je': asInt(newJe['id']),
        },
        session: tx,
      );

      await security.logAudit(
        db: db,
        branchId: asInt(orig['branch_id']),
        actorUserId: actor.id,
        approvedByUserId: actor.id,
        action: 'expense.edit',
        entityType: 'expense',
        entityId: expenseId.toString(),
        reason: editReason,
        before: {
          'amount_paisa': orig['amount_paisa'],
          'payee': orig['payee'],
          'description': orig['description'],
        },
        after: {
          'amount_paisa': amountPaisa,
          'payee': payee,
          'description': description,
        },
        session: tx,
      );

      return updated!;
    });
  }

  /// Channel-wise Plus (+) and Minus (-) money flow for Cash, CC (Card), SadaPay, JazzCash, EasyPaisa, Bank.
  Future<Map<String, dynamic>> getPaymentChannelPlusMinus({
    String? fromDate,
    String? toDate,
    int? branchId,
  }) async {
    final params = <String, dynamic>{};
    final orderWhere = <String>["o.status IN ('completed', 'partially_refunded', 'refunded')"];
    final refundWhere = <String>['TRUE'];
    final expWhere = <String>['TRUE'];
    if (fromDate != null && fromDate.isNotEmpty) {
      orderWhere.add('o.business_date >= CAST(@from AS DATE)');
      refundWhere.add("(r.created_at AT TIME ZONE 'Asia/Karachi')::DATE >= CAST(@from AS DATE)");
      expWhere.add('e.expense_date >= CAST(@from AS DATE)');
      params['from'] = fromDate;
    }
    if (toDate != null && toDate.isNotEmpty) {
      orderWhere.add('o.business_date <= CAST(@to AS DATE)');
      refundWhere.add("(r.created_at AT TIME ZONE 'Asia/Karachi')::DATE <= CAST(@to AS DATE)");
      expWhere.add('e.expense_date <= CAST(@to AS DATE)');
      params['to'] = toDate;
    }
    if (branchId != null) {
      orderWhere.add('o.branch_id = @bid');
      refundWhere.add('o.branch_id = @bid');
      expWhere.add('e.branch_id = @bid');
      params['bid'] = branchId;
    }

    final inflows = await db.queryMaps(
      '''
      SELECT op.payment_method,
             COUNT(*)::INTEGER AS tx_count,
             COALESCE(SUM(op.amount_paisa), 0)::BIGINT AS plus_paisa
      FROM order_payments op
      JOIN orders o ON o.id = op.order_id
      WHERE ${orderWhere.join(' AND ')}
      GROUP BY op.payment_method
      ''',
      params: params,
    );

    final refunds = await db.queryMaps(
      '''
      SELECT r.payment_method,
             COUNT(*)::INTEGER AS refund_count,
             COALESCE(SUM(r.total_paisa), 0)::BIGINT AS minus_refunds_paisa
      FROM order_refunds r
      JOIN orders o ON o.id = r.order_id
      WHERE ${refundWhere.join(' AND ')}
      GROUP BY r.payment_method
      ''',
      params: params,
    );

    final expRows = await db.queryMaps(
      '''
      SELECT a.code AS account_code, COALESCE(SUM(e.amount_paisa), 0)::BIGINT AS minus_expenses_paisa
      FROM expenses e
      JOIN accounts a ON a.id = e.payment_account_id
      WHERE ${expWhere.join(' AND ')}
      GROUP BY a.code
      ''',
      params: params,
    );

    final shiftMovs = await db.queryOne(
      '''
      SELECT
        COALESCE(SUM(CASE WHEN scm.movement_type = 'cash_in' THEN scm.amount_paisa ELSE 0 END), 0)::BIGINT AS cash_in_paisa,
        COALESCE(SUM(CASE WHEN scm.movement_type = 'cash_out' THEN scm.amount_paisa ELSE 0 END), 0)::BIGINT AS cash_out_paisa
      FROM shift_cash_movements scm
      JOIN cashier_shifts cs ON cs.id = scm.shift_id
      WHERE 1=1
        ${fromDate != null && fromDate.isNotEmpty ? "AND (scm.created_at AT TIME ZONE 'Asia/Karachi')::DATE >= CAST(@from AS DATE)" : ''}
        ${toDate != null && toDate.isNotEmpty ? "AND (scm.created_at AT TIME ZONE 'Asia/Karachi')::DATE <= CAST(@to AS DATE)" : ''}
        ${branchId != null ? 'AND cs.branch_id = @bid' : ''}
      ''',
      params: params,
    );

    final channels = ['cash', 'card', 'sadapay', 'jazzcash', 'easypaisa', 'bank_transfer'];
    final inflowByMethod = {for (final r in inflows) (r['payment_method'] as String).toLowerCase(): r};
    final refundByMethod = {for (final r in refunds) (r['payment_method'] as String).toLowerCase(): r};
    final expByCode = {for (final r in expRows) r['account_code'] as String: asInt(r['minus_expenses_paisa'])};

    final rows = <Map<String, dynamic>>[];
    var grandPlus = 0;
    var grandMinus = 0;

    for (final ch in channels) {
      final inf = inflowByMethod[ch];
      final ref = refundByMethod[ch];
      var plus = asInt(inf?['plus_paisa']);
      var minus = asInt(ref?['minus_refunds_paisa']);
      var cashInExtra = 0;
      var cashOutExtra = 0;
      var expensesOut = 0;

      if (ch == 'cash') {
        cashInExtra = asInt(shiftMovs?['cash_in_paisa']);
        cashOutExtra = asInt(shiftMovs?['cash_out_paisa']);
        expensesOut = expByCode[accCashInHand] ?? 0;
      } else if (ch == 'sadapay') {
        expensesOut = expByCode[accSadaPay] ?? 0;
      } else if (ch == 'bank_transfer') {
        expensesOut = expByCode[accBankMain] ?? 0;
      } else if (ch == 'card') {
        expensesOut = expByCode[accCardSettlement] ?? 0;
      }

      final totalPlus = plus + cashInExtra;
      final totalMinus = minus + cashOutExtra + expensesOut;
      final net = totalPlus - totalMinus;
      grandPlus += totalPlus;
      grandMinus += totalMinus;

      rows.add({
        'channel': ch,
        'label': PaymentMethod.fromCode(ch).label,
        'tx_count': asInt(inf?['tx_count']),
        'sales_plus_paisa': plus,
        'other_plus_paisa': cashInExtra,
        'total_plus_paisa': totalPlus,
        'refunds_minus_paisa': minus,
        'expenses_minus_paisa': expensesOut,
        'cash_out_minus_paisa': cashOutExtra,
        'total_minus_paisa': totalMinus,
        'net_paisa': net,
      });
    }

    return {
      'from_date': fromDate,
      'to_date': toDate,
      'channels': rows,
      'grand_plus_paisa': grandPlus,
      'grand_minus_paisa': grandMinus,
      'grand_net_paisa': grandPlus - grandMinus,
    };
  }

  // ===================== SAFE ACCOUNT (VAULT) =====================

  Future<Map<String, dynamic>> getSafeSummary({int? branchId}) async {
    final where = branchId != null ? 'WHERE st.branch_id = @bid' : '';
    final params = branchId != null ? {'bid': branchId} : null;

    final txs = await db.queryMaps(
      '''
      SELECT st.*, u1.full_name AS actor_name, u2.full_name AS approved_by_name
      FROM safe_transactions st
      JOIN users u1 ON u1.id = st.actor_user_id
      LEFT JOIN users u2 ON u2.id = st.approved_by_user_id
      $where
      ORDER BY st.created_at DESC, st.id DESC
      LIMIT 200
      ''',
      params: params,
    );

    final totals = await db.queryOne(
      '''
      SELECT
        COALESCE(SUM(CASE WHEN tx_type IN ('deposit_from_till', 'owner_deposit') THEN amount_paisa ELSE 0 END), 0)::BIGINT AS total_in_paisa,
        COALESCE(SUM(CASE WHEN tx_type IN ('owner_withdrawal', 'bank_deposit', 'expense_payout') THEN amount_paisa ELSE 0 END), 0)::BIGINT AS total_out_paisa
      FROM safe_transactions st
      $where
      ''',
      params: params,
    );

    final totalIn = asInt(totals?['total_in_paisa']);
    final totalOut = asInt(totals?['total_out_paisa']);
    return {
      'safe_balance_paisa': totalIn - totalOut,
      'total_in_paisa': totalIn,
      'total_out_paisa': totalOut,
      'transactions': txs,
    };
  }

  Future<Map<String, dynamic>> recordSafeTransaction({
    required int branchId,
    required String txType, // deposit_from_till | owner_deposit | owner_withdrawal | bank_deposit | expense_payout
    required int amountPaisa,
    required String reason,
    int? shiftId,
    String? ownerPin,
    required AuthUser actor,
  }) async {
    if (amountPaisa <= 0) throw const ApiException(400, 'Amount must be positive.');
    if (reason.trim().isEmpty) throw const ApiException(400, 'Reason is required for every safe transaction.');
    const allowedTypes = {'deposit_from_till', 'owner_deposit', 'owner_withdrawal', 'bank_deposit', 'expense_payout'};
    if (!allowedTypes.contains(txType)) {
      throw ApiException(400, 'Invalid safe transaction type "$txType".');
    }

    final isOutflow = txType == 'owner_withdrawal' || txType == 'bank_deposit' || txType == 'expense_payout';
    int? approvedBy = actor.id;
    if (isOutflow && !actor.has(Permissions.safeManage)) {
      // Non-owners cannot take money out of Safe without Owner PIN; failed attempts trigger CRITICAL alert!
      try {
        approvedBy = await security.verifyHighValueAccessPin(
          db: db,
          actor: actor,
          pin: ownerPin ?? '',
          entityType: 'safe_account',
          entityId: txType,
          amountPaisa: amountPaisa,
        );
      } catch (_) {
        await security.recordSecurityIncident(
          db: db,
          branchId: branchId,
          actorUserId: actor.id,
          actorUsername: actor.username,
          incidentType: 'safe_access_attempt',
          severity: 'critical',
          title: 'Unauthorized Safe Withdrawal Attempt',
          description: '${actor.fullName} attempted to withdraw ${Money(amountPaisa)} from Safe ($txType) without owner authorization.',
          entityType: 'safe_account',
          entityId: txType,
          amountPaisa: amountPaisa,
        );
        throw const ApiException(403, 'Owner authorization PIN required to withdraw from Safe Account.');
      }
    }

    return db.runTx((tx) async {
      final seqRow = await db.queryOne("SELECT nextval('safe_tx_seq') AS seq", session: tx);
      final datePart = PktTime.formatDate(DateTime.now()).replaceAll('-', '');
      final txNumber = 'SAFE-$datePart-${asInt(seqRow?['seq'], 1).toString().padLeft(4, '0')}';

      final row = await db.queryOne(
        '''
        INSERT INTO safe_transactions (
          branch_id, tx_number, tx_type, amount_paisa, shift_id, reason, actor_user_id, approved_by_user_id
        ) VALUES (
          @bid, @tno, @ttype, @amt, @sid, @reason, @uid, @app
        ) RETURNING *
        ''',
        params: {
          'bid': branchId,
          'tno': txNumber,
          'ttype': txType,
          'amt': amountPaisa,
          'sid': shiftId,
          'reason': reason.trim(),
          'uid': actor.id,
          'app': approvedBy,
        },
        session: tx,
      );

      // Post balanced journal between Till Cash (1010), Safe Vault (1015), Bank (1020), Owner Equity (3010)
      List<JournalLineInput> lines;
      switch (txType) {
        case 'deposit_from_till':
          lines = [
            JournalLineInput(accountCode: accSafeVault, debitPaisa: amountPaisa, description: 'Till drop to Safe: $reason'),
            JournalLineInput(accountCode: accCashInHand, creditPaisa: amountPaisa, description: 'Transferred to Safe ($txNumber)'),
          ];
          break;
        case 'owner_deposit':
          lines = [
            JournalLineInput(accountCode: accSafeVault, debitPaisa: amountPaisa, description: 'Owner deposit to Safe: $reason'),
            JournalLineInput(accountCode: accOwnerEquity, creditPaisa: amountPaisa, description: 'Owner deposit ($txNumber)'),
          ];
          break;
        case 'bank_deposit':
          lines = [
            JournalLineInput(accountCode: accBankMain, debitPaisa: amountPaisa, description: 'Bank deposit from Safe: $reason'),
            JournalLineInput(accountCode: accSafeVault, creditPaisa: amountPaisa, description: 'Moved from Safe to Bank ($txNumber)'),
          ];
          break;
        case 'expense_payout':
          lines = [
            JournalLineInput(accountCode: accGeneralExpense, debitPaisa: amountPaisa, description: 'Safe payout: $reason'),
            JournalLineInput(accountCode: accSafeVault, creditPaisa: amountPaisa, description: 'Paid from Safe ($txNumber)'),
          ];
          break;
        case 'owner_withdrawal':
        default:
          lines = [
            JournalLineInput(accountCode: accOwnerEquity, debitPaisa: amountPaisa, description: 'Owner withdrawal: $reason'),
            JournalLineInput(accountCode: accSafeVault, creditPaisa: amountPaisa, description: 'Withdrawn from Safe ($txNumber)'),
          ];
          break;
      }

      await postJournal(
        branchId: branchId,
        voucherType: 'manual',
        voucherPrefix: 'SF',
        entryDate: PktTime.formatDate(DateTime.now()),
        description: 'Safe $txType ($txNumber): $reason',
        referenceType: 'safe_transaction',
        referenceId: row!['id'].toString(),
        lines: lines,
        createdByUserId: actor.id,
        session: tx,
      );

      await security.logAudit(
        db: db,
        branchId: branchId,
        actorUserId: actor.id,
        approvedByUserId: approvedBy,
        action: 'safe.$txType',
        entityType: 'safe_transaction',
        entityId: row['id'].toString(),
        reason: reason,
        after: {'tx_number': txNumber, 'amount_paisa': amountPaisa, 'tx_type': txType},
        session: tx,
      );

      return row;
    });
  }

  // ===================== LIVE PETTY CASH / ADVANCE ("PATTY CHAT") =====================

  Future<Map<String, dynamic>> listPettyCashAdvances({int? branchId, String? status}) async {
    final where = <String>['TRUE'];
    final params = <String, dynamic>{};
    if (branchId != null) {
      where.add('pc.branch_id = @bid');
      params['bid'] = branchId;
    }
    if (status != null && status.isNotEmpty) {
      where.add('pc.status = @st');
      params['st'] = status;
    }
    final rows = await db.queryMaps(
      '''
      SELECT pc.*, u1.full_name AS taken_by_staff_name, u2.full_name AS settled_by_name
      FROM petty_cash_advances pc
      LEFT JOIN users u1 ON u1.id = pc.taken_by_user_id
      LEFT JOIN users u2 ON u2.id = pc.settled_by_user_id
      WHERE ${where.join(' AND ')}
      ORDER BY (pc.status = 'pending_settlement') DESC, pc.taken_at DESC
      LIMIT 200
      ''',
      params: params,
    );

    final pendingTotal = rows
        .where((r) => r['status'] == 'pending_settlement')
        .fold<int>(0, (s, r) => s + asInt(r['cash_taken_paisa']));
    final settledSpent = rows
        .where((r) => r['status'] == 'settled')
        .fold<int>(0, (s, r) => s + asInt(r['actual_spent_paisa']));

    return {
      'pending_count': rows.where((r) => r['status'] == 'pending_settlement').length,
      'pending_cash_out_paisa': pendingTotal,
      'settled_spent_paisa': settledSpent,
      'advances': rows,
    };
  }

  Future<Map<String, dynamic>> createPettyCashAdvance({
    required int branchId,
    int? shiftId,
    required String takenByName,
    required String purpose,
    required int cashTakenPaisa,
    required AuthUser actor,
  }) async {
    if (cashTakenPaisa <= 0) throw const ApiException(400, 'Cash taken amount must be positive.');
    if (takenByName.trim().isEmpty || purpose.trim().isEmpty) {
      throw const ApiException(400, 'Who took the cash and purpose are both required.');
    }

    return db.runTx((tx) async {
      final seqRow = await db.queryOne("SELECT nextval('petty_cash_seq') AS seq", session: tx);
      final datePart = PktTime.formatDate(DateTime.now()).replaceAll('-', '');
      final advNo = 'PC-$datePart-${asInt(seqRow?['seq'], 1).toString().padLeft(4, '0')}';

      final row = await db.queryOne(
        '''
        INSERT INTO petty_cash_advances (
          branch_id, shift_id, advance_number, taken_by_name, taken_by_user_id,
          purpose, cash_taken_paisa, status
        ) VALUES (
          @bid, @sid, @ano, @tname, @uid, @purp, @amt, 'pending_settlement'
        ) RETURNING *
        ''',
        params: {
          'bid': branchId,
          'sid': shiftId,
          'ano': advNo,
          'tname': takenByName.trim(),
          'uid': actor.id,
          'purp': purpose.trim(),
          'amt': cashTakenPaisa,
        },
        session: tx,
      );

      await security.logAudit(
        db: db,
        branchId: branchId,
        actorUserId: actor.id,
        action: 'petty_cash.taken',
        entityType: 'petty_cash_advance',
        entityId: row!['id'].toString(),
        reason: '$takenByName took ${Money(cashTakenPaisa)} for: $purpose',
        after: {'advance_number': advNo, 'cash_taken_paisa': cashTakenPaisa, 'status': 'pending_settlement'},
        session: tx,
      );

      return row;
    });
  }

  Future<Map<String, dynamic>> settlePettyCashAdvance({
    required int advanceId,
    required int actualSpentPaisa,
    String receiptNote = '',
    required AuthUser actor,
  }) async {
    if (actualSpentPaisa < 0) throw const ApiException(400, 'Actual spent amount cannot be negative.');
    return db.runTx((tx) async {
      final adv = await db.queryOne('SELECT * FROM petty_cash_advances WHERE id = @id FOR UPDATE',
          params: {'id': advanceId}, session: tx);
      if (adv == null) throw const ApiException(404, 'Petty cash advance not found.');
      if (adv['status'] == 'settled') throw const ApiException(400, 'Advance is already settled.');

      final taken = asInt(adv['cash_taken_paisa']);
      final changeReturned = taken - actualSpentPaisa;

      final updated = await db.queryOne(
        '''
        UPDATE petty_cash_advances
        SET actual_spent_paisa = @spent,
            change_returned_paisa = @chg,
            receipt_note = @note,
            status = 'settled',
            settled_at = NOW(),
            settled_by_user_id = @uid
        WHERE id = @id
        RETURNING *
        ''',
        params: {
          'id': advanceId,
          'spent': actualSpentPaisa,
          'chg': changeReturned,
          'note': receiptNote.trim(),
          'uid': actor.id,
        },
        session: tx,
      );

      // Post expense journal for the actual spent amount
      if (actualSpentPaisa > 0) {
        await postJournal(
          branchId: asInt(adv['branch_id']),
          voucherType: 'expense',
          voucherPrefix: 'PCE',
          entryDate: PktTime.formatDate(DateTime.now()),
          description: 'Petty cash settled (${adv['advance_number']} - ${adv['taken_by_name']}): ${adv['purpose']}',
          referenceType: 'petty_cash_advance',
          referenceId: advanceId.toString(),
          lines: [
            JournalLineInput(accountCode: accGeneralExpense, debitPaisa: actualSpentPaisa, description: adv['purpose'] as String),
            JournalLineInput(accountCode: accCashInHand, creditPaisa: actualSpentPaisa, description: 'Petty cash spent by ${adv['taken_by_name']}'),
          ],
          createdByUserId: actor.id,
          session: tx,
        );
      }

      await security.logAudit(
        db: db,
        branchId: asInt(adv['branch_id']),
        actorUserId: actor.id,
        action: 'petty_cash.settled',
        entityType: 'petty_cash_advance',
        entityId: advanceId.toString(),
        reason: receiptNote.isEmpty ? 'Settled petty cash' : receiptNote,
        before: {'cash_taken_paisa': taken, 'status': 'pending_settlement'},
        after: {
          'actual_spent_paisa': actualSpentPaisa,
          'change_returned_paisa': changeReturned,
          'status': 'settled',
        },
        session: tx,
      );

      return updated!;
    });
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
    switch (method.toLowerCase()) {
      case 'cash':
        return accCashInHand;
      case 'card':
        return accCardSettlement;
      case 'sadapay':
        return accSadaPay;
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
