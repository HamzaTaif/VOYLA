import 'dart:convert';
import 'dart:typed_data';
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';
import 'package:viola_shared/viola_shared.dart';
import '../auth/security.dart';
import '../db/database.dart';
import 'app_context.dart';

/// Mounts all enterprise operations, security, comparison, forecasting, safe/petty-cash,
/// biometric attendance, multi-supplier, wastage/reconciliation, and smart Excel agent routes.
void registerEnterpriseRoutes(Router r, AppContext ctx) {
  int? qInt(Request req, String key) {
    final v = req.url.queryParameters[key];
    return (v == null || v.isEmpty) ? null : int.tryParse(v);
  }

  // ==================== POS KOT, VIOLATIONS & SAME-ORDER REPLACEMENT ====================

  r.post('/api/orders/<id>/kot', (Request req, String id) async {
    final user = authenticate(req, ctx.security);
    final b = await readJsonBody(req);
    final res = await ctx.pos.printOrderKot(
      orderId: int.parse(id),
      reprintAll: b['reprint_all'] == true,
      actor: user,
    );
    return jsonOk(res);
  });

  r.post('/api/orders/<id>/items/<itemId>/modify', (Request req, String id, String itemId) async {
    final user = authenticate(req, ctx.security);
    final b = await readJsonBody(req);
    final res = await ctx.pos.modifyOrViolateOrderItem(
      orderId: int.parse(id),
      orderItemId: int.parse(itemId),
      newQuantity: asInt(b['new_quantity'], 0),
      madeStatus: (b['made_status'] as String? ?? 'unmade'),
      comment: (b['comment'] as String? ?? b['reason'] as String? ?? ''),
      replacementItem: b['replacement_item'] is Map<String, dynamic>
          ? b['replacement_item'] as Map<String, dynamic>
          : null,
      managerUsername: b['manager_username'] as String?,
      managerPin: b['manager_pin'] as String?,
      actor: user,
    );
    return jsonOk(res);
  });

  r.post('/api/orders/preview-recipe', (Request req) async {
    authenticate(req, ctx.security);
    final b = await readJsonBody(req);
    final items = (b['items'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();
    final ingredients = await ctx.inventory.previewRecipeIngredientsForItems(items);
    return jsonOk({'ingredients': ingredients});
  });

  // ==================== SECURITY, HIGH-VALUE PIN GUARD & AUTO SCREENSHOTS ====================

  r.post('/api/security/verify-high-value-pin', (Request req) async {
    final user = authenticate(req, ctx.security);
    final b = await readJsonBody(req);
    final approverId = await ctx.security.verifyHighValueAccessPin(
      db: ctx.db,
      actor: user,
      pin: (b['pin'] ?? '').toString(),
      entityType: (b['entity_type'] ?? 'order').toString(),
      entityId: (b['entity_id'] ?? '').toString(),
      amountPaisa: asInt(b['amount_paisa']),
    );
    if (b['order_id'] != null) {
      await ctx.db.execute(
        'UPDATE orders SET high_value_pin_verified = TRUE, high_value_verified_by = @uid WHERE id = @oid',
        params: {'uid': approverId, 'oid': asInt(b['order_id'])},
      );
    }
    return jsonOk({'verified': true, 'approved_by_user_id': approverId});
  });

  r.post('/api/security/incidents', (Request req) async {
    final user = authenticate(req, ctx.security);
    final b = await readJsonBody(req);
    final shot = b['screenshot_base64'] as String?;
    // Cap screenshot size to ~2MB base64 to keep DB healthy
    final safeShot = (shot != null && shot.length <= 2800000) ? shot : null;
    final incident = await ctx.security.recordSecurityIncident(
      db: ctx.db,
      branchId: asInt(b['branch_id'], user.branchId ?? 1),
      actorUserId: user.id,
      actorUsername: user.username,
      incidentType: (b['incident_type'] as String? ?? 'suspicious_screenshot'),
      severity: (b['severity'] as String? ?? 'high'),
      title: (b['title'] as String? ?? 'Suspicious Activity Captured'),
      description: (b['description'] as String? ?? ''),
      routeName: (b['route_name'] as String? ?? ''),
      entityType: (b['entity_type'] as String? ?? ''),
      entityId: (b['entity_id'] as String? ?? ''),
      amountPaisa: asInt(b['amount_paisa']),
      metadata: b['metadata'] is Map<String, dynamic> ? b['metadata'] as Map<String, dynamic> : {},
      screenshotBase64: safeShot,
    );
    ctx.hub.broadcast('security.incident', {
      'id': incident['id'],
      'severity': incident['severity'],
      'title': incident['title'],
      'actor_username': user.username,
      'has_screenshot': safeShot != null,
    });
    return jsonOk({'incident': incident}, statusCode: 201);
  });

  r.get('/api/security/incidents', (Request req) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.securityView);
    final includeScreenshots = req.url.queryParameters['include_screenshots'] != 'false';
    final rows = await ctx.db.queryMaps(
      '''
      SELECT si.id, si.branch_id, si.actor_user_id, si.actor_username,
             u1.full_name AS actor_full_name, si.incident_type, si.severity,
             si.title, si.description, si.route_name, si.entity_type, si.entity_id,
             si.amount_paisa, si.metadata_json,
             ${includeScreenshots ? 'si.screenshot_base64,' : '(si.screenshot_base64 IS NOT NULL) AS has_screenshot,'}
             si.is_reviewed, si.reviewed_at, u2.full_name AS reviewed_by_name,
             si.prev_hash, si.entry_hash, si.created_at
      FROM security_incidents si
      LEFT JOIN users u1 ON u1.id = si.actor_user_id
      LEFT JOIN users u2 ON u2.id = si.reviewed_by_user_id
      ORDER BY si.created_at DESC
      LIMIT 150
      ''',
    );
    final integrity = await ctx.security.verifyIntegrityChain(ctx.db);
    return jsonOk({
      'integrity': integrity,
      'unreviewed_count': rows.where((r) => r['is_reviewed'] != true).length,
      'incidents': rows,
    });
  });

  r.patch('/api/security/incidents/<id>/review', (Request req, String id) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.securityView);
    final row = await ctx.db.queryOne(
      '''
      UPDATE security_incidents
      SET is_reviewed = TRUE, reviewed_by_user_id = @uid, reviewed_at = NOW()
      WHERE id = @id
      RETURNING id, is_reviewed, reviewed_at
      ''',
      params: {'uid': user.id, 'id': int.parse(id)},
    );
    return jsonOk({'incident': row});
  });

  /// Owner-only login & activity report: shows how many times each person logged in,
  /// exact timestamps, failed attempts, suspicious flags, AND every action they performed!
  r.get('/api/security/login-report', (Request req) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.securityView);
    final fromDate = req.url.queryParameters['from_date'];
    final toDate = req.url.queryParameters['to_date'];
    final params = <String, dynamic>{};
    final logWhere = <String>['TRUE'];
    final auditWhere = <String>['TRUE'];
    if (fromDate != null && fromDate.isNotEmpty) {
      logWhere.add("(ll.created_at AT TIME ZONE 'Asia/Karachi')::DATE >= CAST(@from AS DATE)");
      auditWhere.add("(al.created_at AT TIME ZONE 'Asia/Karachi')::DATE >= CAST(@from AS DATE)");
      params['from'] = fromDate;
    }
    if (toDate != null && toDate.isNotEmpty) {
      logWhere.add("(ll.created_at AT TIME ZONE 'Asia/Karachi')::DATE <= CAST(@to AS DATE)");
      auditWhere.add("(al.created_at AT TIME ZONE 'Asia/Karachi')::DATE <= CAST(@to AS DATE)");
      params['to'] = toDate;
    }

    final summaryByUser = await ctx.db.queryMaps(
      '''
      SELECT COALESCE(u.id, 0) AS user_id,
             COALESCE(u.full_name, ll.username_attempted) AS full_name,
             COALESCE(u.username, ll.username_attempted) AS username,
             COALESCE(u.role, 'unknown') AS role,
             COUNT(*) FILTER (WHERE ll.event_type = 'login_success')::INTEGER AS login_count,
             COUNT(*) FILTER (WHERE ll.event_type = 'login_failed')::INTEGER AS failed_login_count,
             COUNT(*) FILTER (WHERE ll.event_type = 'pin_verify_failed')::INTEGER AS failed_pin_count,
             COUNT(*) FILTER (WHERE ll.is_suspicious = TRUE)::INTEGER AS suspicious_count,
             MAX(ll.created_at) AS last_event_at
      FROM user_login_logs ll
      LEFT JOIN users u ON u.id = ll.user_id
      WHERE ${logWhere.join(' AND ')}
      GROUP BY 1, 2, 3, 4
      ORDER BY suspicious_count DESC, login_count DESC
      ''',
      params: params,
    );

    final recentEvents = await ctx.db.queryMaps(
      '''
      SELECT ll.*, u.full_name, u.role
      FROM user_login_logs ll
      LEFT JOIN users u ON u.id = ll.user_id
      WHERE ${logWhere.join(' AND ')}
      ORDER BY ll.created_at DESC
      LIMIT 200
      ''',
      params: params,
    );

    final actionsByUser = await ctx.db.queryMaps(
      '''
      SELECT al.id, al.actor_user_id, u1.full_name AS actor_name, u1.username AS actor_username,
             u2.full_name AS approved_by_name, al.action, al.entity_type, al.entity_id,
             al.reason, al.before_json, al.after_json, al.created_at
      FROM audit_logs al
      LEFT JOIN users u1 ON u1.id = al.actor_user_id
      LEFT JOIN users u2 ON u2.id = al.approved_by_user_id
      WHERE ${auditWhere.join(' AND ')}
      ORDER BY al.created_at DESC
      LIMIT 250
      ''',
      params: params,
    );

    return jsonOk({
      'summary_by_user': summaryByUser,
      'login_events': recentEvents,
      'user_actions': actionsByUser,
    });
  });

  // ==================== SAFE ACCOUNT & LIVE PETTY CASH ("PATTY CHAT") ====================

  r.get('/api/safe', (Request req) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.accountingView);
    final res = await ctx.accounting.getSafeSummary(branchId: qInt(req, 'branch_id'));
    return jsonOk(res);
  });

  r.post('/api/safe/transactions', (Request req) async {
    final user = authenticate(req, ctx.security);
    final b = await readJsonBody(req);
    final row = await ctx.accounting.recordSafeTransaction(
      branchId: asInt(b['branch_id'], user.branchId ?? 1),
      txType: (b['tx_type'] as String? ?? 'deposit_from_till'),
      amountPaisa: asInt(b['amount_paisa']),
      reason: (b['reason'] as String? ?? ''),
      shiftId: b['shift_id'] == null ? null : asInt(b['shift_id']),
      ownerPin: b['owner_pin'] as String?,
      actor: user,
    );
    ctx.hub.broadcast('safe.updated', {'tx_id': row['id'], 'tx_type': row['tx_type']});
    return jsonOk({'transaction': row}, statusCode: 201);
  });

  r.get('/api/petty-cash', (Request req) async {
    authenticate(req, ctx.security);
    final res = await ctx.accounting.listPettyCashAdvances(
      branchId: qInt(req, 'branch_id'),
      status: req.url.queryParameters['status'],
    );
    return jsonOk(res);
  });

  r.post('/api/petty-cash', (Request req) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.posOperate);
    final b = await readJsonBody(req);
    final adv = await ctx.accounting.createPettyCashAdvance(
      branchId: asInt(b['branch_id'], user.branchId ?? 1),
      shiftId: b['shift_id'] == null ? null : asInt(b['shift_id']),
      takenByName: (b['taken_by_name'] as String? ?? user.fullName),
      purpose: (b['purpose'] as String? ?? ''),
      cashTakenPaisa: asInt(b['cash_taken_paisa']),
      actor: user,
    );
    ctx.hub.broadcast('petty_cash.updated', adv);
    return jsonOk({'advance': adv}, statusCode: 201);
  });

  r.post('/api/petty-cash/<id>/settle', (Request req, String id) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.posOperate);
    final b = await readJsonBody(req);
    final adv = await ctx.accounting.settlePettyCashAdvance(
      advanceId: int.parse(id),
      actualSpentPaisa: asInt(b['actual_spent_paisa']),
      receiptNote: (b['receipt_note'] as String? ?? ''),
      actor: user,
    );
    ctx.hub.broadcast('petty_cash.updated', adv);
    return jsonOk({'advance': adv});
  });

  // ==================== MULTI-SUPPLIER INGREDIENTS, WASTAGE & RAW MATERIAL RECONCILIATION ====================

  r.get('/api/ingredient-suppliers', (Request req) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.inventoryView);
    final rows = await ctx.inventory.listIngredientSuppliers(ingredientId: qInt(req, 'ingredient_id'));
    return jsonOk({'ingredient_suppliers': rows});
  });

  r.post('/api/ingredient-suppliers', (Request req) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.suppliersManage);
    final b = await readJsonBody(req);
    final row = await ctx.inventory.upsertIngredientSupplier(
      ingredientId: asInt(b['ingredient_id']),
      supplierId: asInt(b['supplier_id']),
      supplierSku: (b['supplier_sku'] as String? ?? ''),
      unitPricePaisa: asInt(b['unit_price_paisa']),
      unitEntered: (b['unit_entered'] as String? ?? 'kg'),
      packSizeBase: asDouble(b['pack_size_base'], 1000),
      leadTimeDays: asInt(b['lead_time_days'], 1),
      isPreferred: b['is_preferred'] == true,
      qualityRating: asDouble(b['quality_rating'], 5.0),
      notes: (b['notes'] as String? ?? ''),
    );
    ctx.hub.broadcast('inventory.updated', {'ingredient_id': asInt(b['ingredient_id'])});
    return jsonOk({'ingredient_supplier': row}, statusCode: 201);
  });

  r.delete('/api/ingredient-suppliers/<id>', (Request req, String id) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.suppliersManage);
    await ctx.db.execute('DELETE FROM ingredient_suppliers WHERE id = @id', params: {'id': int.parse(id)});
    return jsonOk({'deleted': true});
  });

  r.get('/api/inventory/wastage-comparison', (Request req) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.inventoryView);
    final res = await ctx.inventory.getWastageComparisonReport(
      fromDate: req.url.queryParameters['from_date'],
      toDate: req.url.queryParameters['to_date'],
      branchId: qInt(req, 'branch_id'),
    );
    return jsonOk(res);
  });

  r.get('/api/inventory/raw-requisitions', (Request req) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.inventoryView);
    final date = req.url.queryParameters['date'] ?? PktTime.formatDate(DateTime.now());
    final res = await ctx.inventory.getDailyRawMaterialReconciliation(
      businessDate: date,
      branchId: qInt(req, 'branch_id'),
    );
    return jsonOk(res);
  });

  r.post('/api/inventory/raw-requisitions', (Request req) async {
    final user = authenticate(req, ctx.security);
    final b = await readJsonBody(req);
    final row = await ctx.inventory.issueRawMaterial(
      branchId: asInt(b['branch_id'], user.branchId ?? 1),
      storageLocationId: b['storage_location_id'] == null ? null : asInt(b['storage_location_id']),
      ingredientId: asInt(b['ingredient_id']),
      quantity: asDouble(b['quantity']),
      unit: (b['unit'] as String? ?? 'g'),
      department: (b['department'] as String? ?? 'Kitchen'),
      notes: (b['notes'] as String? ?? ''),
      businessDate: b['business_date'] as String?,
      actor: user,
    );
    ctx.hub.broadcast('inventory.updated', {'requisition_id': row['id']});
    return jsonOk({'requisition': row}, statusCode: 201);
  });

  r.post('/api/inventory/raw-requisitions/<id>/close', (Request req, String id) async {
    final user = authenticate(req, ctx.security);
    final b = await readJsonBody(req);
    final row = await ctx.inventory.closeRawMaterialRequisition(
      requisitionId: int.parse(id),
      closingRemaining: asDouble(b['closing_remaining']),
      unit: (b['unit'] as String? ?? 'g'),
      notes: (b['notes'] as String? ?? ''),
      actor: user,
    );
    ctx.hub.broadcast('inventory.updated', {'requisition_id': row['id']});
    return jsonOk({'requisition': row});
  });

  r.get('/api/inventory/item-wise-forecast', (Request req) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.inventoryView);
    final res = await ctx.inventory.getItemWiseInventoryAndForecast(
      branchId: qInt(req, 'branch_id'),
      lookbackDays: qInt(req, 'lookback_days') ?? 14,
    );
    return jsonOk(res);
  });

  // ==================== POST-IMPORT / POST-CREATION EDITING (INVOICES, EXPENSES, ATTENDANCE) ====================

  r.put('/api/supplier-invoices/<id>', (Request req, String id) async {
    final user = authenticate(req, ctx.security);
    final b = await readJsonBody(req);
    final updated = await ctx.suppliers.updateSupplierInvoice(
      invoiceId: int.parse(id),
      invoiceNumber: b['invoice_number'] as String?,
      invoiceDate: b['invoice_date'] as String?,
      dueDate: b['due_date'] as String?,
      taxPaisa: b['tax_paisa'] == null ? null : asInt(b['tax_paisa']),
      notes: b['notes'] as String?,
      lines: b['lines'] is List ? (b['lines'] as List).cast<Map<String, dynamic>>() : null,
      editReason: (b['edit_reason'] as String? ?? b['reason'] as String? ?? 'Manual correction'),
      actor: user,
    );
    ctx.hub.broadcast('suppliers.updated', {'invoice_id': int.parse(id)});
    return jsonOk({'voucher': updated});
  });

  r.put('/api/accounting/expenses/<id>', (Request req, String id) async {
    final user = authenticate(req, ctx.security);
    final b = await readJsonBody(req);
    final updated = await ctx.accounting.updateExpense(
      expenseId: int.parse(id),
      expenseDate: (b['expense_date'] as String? ?? PktTime.formatDate(DateTime.now())),
      expenseAccountId: asInt(b['expense_account_id']),
      paymentAccountId: asInt(b['payment_account_id']),
      amountPaisa: asInt(b['amount_paisa']),
      payee: (b['payee'] as String? ?? ''),
      description: (b['description'] as String? ?? ''),
      editReason: (b['edit_reason'] as String? ?? b['reason'] as String? ?? 'Manual correction'),
      actor: user,
    );
    ctx.hub.broadcast('accounting.updated', {'expense_id': int.parse(id)});
    return jsonOk({'expense': updated});
  });

  r.put('/api/attendance/<id>', (Request req, String id) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.attendanceReports);
    final b = await readJsonBody(req);
    final reason = (b['edit_reason'] as String? ?? b['reason'] as String? ?? '').trim();
    if (reason.isEmpty) {
      throw const ApiException(400, 'An edit reason is required when modifying an attendance record.');
    }
    final recId = int.parse(id);
    final orig = await ctx.db.queryOne('SELECT * FROM staff_attendance WHERE id = @id', params: {'id': recId});
    if (orig == null) throw const ApiException(404, 'Attendance record not found');

    final clockIn = (b['clock_in_at'] as String?) ?? orig['clock_in_at'].toString();
    final clockOut = (b['clock_out_at'] as String? ?? '').trim();
    final notesStr = b.containsKey('notes') ? (b['notes']?.toString() ?? '') : null;
    final updated = await ctx.db.queryOne(
      '''
      UPDATE staff_attendance
      SET clock_in_at = CAST(@cin AS TIMESTAMPTZ),
          clock_out_at = CASE WHEN NULLIF(CAST(@cout AS TEXT), '') IS NOT NULL THEN CAST(@cout AS TIMESTAMPTZ) ELSE clock_out_at END,
          worked_minutes = CASE
            WHEN NULLIF(CAST(@cout AS TEXT), '') IS NOT NULL THEN GREATEST(1, ROUND(EXTRACT(EPOCH FROM (CAST(@cout AS TIMESTAMPTZ) - CAST(@cin AS TIMESTAMPTZ))) / 60.0)::INTEGER)
            WHEN clock_out_at IS NOT NULL THEN GREATEST(1, ROUND(EXTRACT(EPOCH FROM (clock_out_at - CAST(@cin AS TIMESTAMPTZ))) / 60.0)::INTEGER)
            ELSE worked_minutes
          END,
          status = CASE WHEN NULLIF(CAST(@cout AS TEXT), '') IS NOT NULL THEN 'clocked_out' ELSE status END,
          notes = CASE WHEN @has_notes THEN CAST(@notes AS TEXT) ELSE notes END,
          edited_by_user_id = @uid,
          edit_reason = @reason
      WHERE id = @id
      RETURNING *
      ''',
      params: {
        'id': recId,
        'cin': clockIn,
        'cout': clockOut,
        'has_notes': notesStr != null,
        'notes': notesStr ?? '',
        'uid': user.id,
        'reason': reason,
      },
    );
    await ctx.security.logAudit(
      db: ctx.db,
      branchId: asInt(orig['branch_id']),
      actorUserId: user.id,
      approvedByUserId: user.id,
      action: 'attendance.edit',
      entityType: 'staff_attendance',
      entityId: recId.toString(),
      reason: reason,
      before: {'clock_in_at': orig['clock_in_at']?.toString(), 'clock_out_at': orig['clock_out_at']?.toString()},
      after: {'clock_in_at': updated?['clock_in_at']?.toString(), 'clock_out_at': updated?['clock_out_at']?.toString()},
    );
    ctx.hub.broadcast('staff.updated', {'attendance_id': recId});
    return jsonOk({'attendance': updated});
  });

  // ==================== FINGERPRINT / BIOMETRIC ATTENDANCE ====================

  r.post('/api/attendance/fingerprint/enroll', (Request req) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.staffView);
    final b = await readJsonBody(req);
    final targetUserId = asInt(b['user_id'], user.id);
    final templateId = (b['fingerprint_template_id'] as String? ?? '').trim();
    final deviceUid = (b['biometric_device_uid'] as String? ?? '').trim();
    if (templateId.isEmpty && deviceUid.isEmpty) {
      throw const ApiException(400, 'Provide fingerprint_template_id or biometric_device_uid to enroll.');
    }

    final updated = await ctx.db.queryOne(
      '''
      UPDATE users
      SET fingerprint_template_id = COALESCE(NULLIF(@tid, ''), fingerprint_template_id),
          biometric_device_uid = COALESCE(NULLIF(@duid, ''), biometric_device_uid),
          fingerprint_enrolled_at = NOW(),
          updated_at = NOW()
      WHERE id = @uid
      RETURNING id, full_name, username, role, fingerprint_template_id, biometric_device_uid, fingerprint_enrolled_at
      ''',
      params: {'tid': templateId, 'duid': deviceUid, 'uid': targetUserId},
    );
    if (updated == null) throw const ApiException(404, 'Staff user not found');

    await ctx.security.logAudit(
      db: ctx.db,
      branchId: user.branchId,
      actorUserId: user.id,
      action: 'attendance.fingerprint_enroll',
      entityType: 'user',
      entityId: targetUserId.toString(),
      reason: 'Enrolled biometric fingerprint profile',
      after: {'fingerprint_template_id': updated['fingerprint_template_id'], 'biometric_device_uid': updated['biometric_device_uid']},
    );
    ctx.hub.broadcast('staff.updated', {'user_id': targetUserId});
    return jsonOk({'staff': updated});
  });

  Future<Map<String, dynamic>> handleBiometricPunch({
    required int userId,
    required int branchId,
    required String method,
    double confidence = 99.0,
    String deviceId = '',
    String notes = '',
  }) async {
    return ctx.db.runTx((tx) async {
      final open = await ctx.db.queryOne(
        "SELECT * FROM staff_attendance WHERE user_id = @uid AND status = 'clocked_in' FOR UPDATE",
        params: {'uid': userId},
        session: tx,
      );
      if (open != null) {
        final closed = await ctx.db.queryOne(
          '''
          UPDATE staff_attendance
          SET clock_out_at = NOW(),
              worked_minutes = GREATEST(1, ROUND(EXTRACT(EPOCH FROM (NOW() - clock_in_at)) / 60.0)::INTEGER),
              status = 'clocked_out',
              notes = CASE WHEN @notes <> '' THEN notes || ' | Out: ' || @notes ELSE notes END
          WHERE id = @id
          RETURNING *
          ''',
          params: {'id': asInt(open['id']), 'notes': notes},
          session: tx,
        );
        return {'action': 'clock_out', 'attendance': closed};
      } else {
        // Compute late minutes if user has a scheduled shift today
        final sched = await ctx.db.queryOne(
          '''
          SELECT start_time FROM staff_scheduled_shifts
          WHERE user_id = @uid AND shift_date = (NOW() AT TIME ZONE 'Asia/Karachi')::DATE
          ORDER BY id ASC LIMIT 1
          ''',
          params: {'uid': userId},
          session: tx,
        );
        final schedStart = (sched?['start_time'] as String?) ?? '';
        var lateMinutes = 0;
        if (schedStart.contains(':')) {
          final parts = schedStart.split(':');
          final nowPkt = PktTime.nowPktWall();
          final sh = int.tryParse(parts[0]) ?? 0;
          final sm = int.tryParse(parts[1]) ?? 0;
          final diffMins = (nowPkt.hour * 60 + nowPkt.minute) - (sh * 60 + sm);
          if (diffMins > 0) lateMinutes = diffMins;
        }
        final created = await ctx.db.queryOne(
          '''
          INSERT INTO staff_attendance (
            branch_id, user_id, business_date, verification_method, biometric_confidence,
            device_id, scheduled_start_time, late_minutes, notes
          ) VALUES (
            @bid, @uid, (NOW() AT TIME ZONE 'Asia/Karachi')::DATE, @vm, @conf,
            @dev, @sst, @late, @notes
          ) RETURNING *
          ''',
          params: {
            'bid': branchId,
            'uid': userId,
            'vm': method,
            'conf': confidence,
            'dev': deviceId,
            'sst': schedStart,
            'late': lateMinutes,
            'notes': notes,
          },
          session: tx,
        );
        return {'action': 'clock_in', 'attendance': created};
      }
    });
  }

  r.post('/api/attendance/fingerprint/punch', (Request req) async {
    final user = authenticate(req, ctx.security);
    final b = await readJsonBody(req);
    final templateId = (b['fingerprint_template_id'] as String? ?? '').trim();
    final deviceUid = (b['biometric_device_uid'] as String? ?? '').trim();

    Map<String, dynamic>? targetRow;
    if (templateId.isNotEmpty) {
      targetRow = await ctx.db.queryOne(
        'SELECT id, branch_id, full_name FROM users WHERE fingerprint_template_id = @tid',
        params: {'tid': templateId},
      );
    } else if (deviceUid.isNotEmpty) {
      targetRow = await ctx.db.queryOne(
        'SELECT id, branch_id, full_name FROM users WHERE biometric_device_uid = @duid',
        params: {'duid': deviceUid},
      );
    } else if (b['user_id'] != null) {
      targetRow = await ctx.db.queryOne(
        'SELECT id, branch_id, full_name FROM users WHERE id = @id',
        params: {'id': asInt(b['user_id'])},
      );
    } else {
      targetRow = {'id': user.id, 'branch_id': user.branchId ?? 1, 'full_name': user.fullName};
    }

    if (targetRow == null) {
      throw const ApiException(404, 'Fingerprint not recognized. Enroll this staff member first.');
    }

    final result = await handleBiometricPunch(
      userId: asInt(targetRow['id']),
      branchId: asInt(b['branch_id'], asInt(targetRow['branch_id'], user.branchId ?? 1)),
      method: (b['verification_method'] as String? ?? 'fingerprint'),
      confidence: asDouble(b['biometric_confidence'], 99.2),
      deviceId: (b['device_id'] as String? ?? 'viola-biometric-sensor'),
      notes: (b['notes'] as String? ?? 'Fingerprint verified punch'),
    );
    ctx.hub.broadcast('staff.updated', {'attendance_user_id': targetRow['id']});
    return jsonOk({...result, 'staff_name': targetRow['full_name']});
  });

  // USB / ZKTeco hardware biometric scanner bridge endpoint
  r.post('/api/attendance/biometric-device/webhook', (Request req) async {
    final user = authenticate(req, ctx.security);
    final b = await readJsonBody(req);
    final deviceUid = (b['biometric_device_uid'] ?? b['device_user_id'] ?? '').toString().trim();
    if (deviceUid.isEmpty) {
      throw const ApiException(400, 'biometric_device_uid is required.');
    }
    final staff = await ctx.db.queryOne(
      'SELECT id, branch_id, full_name FROM users WHERE biometric_device_uid = @duid',
      params: {'duid': deviceUid},
    );
    if (staff == null) throw ApiException(404, 'No staff mapped to biometric device UID "$deviceUid".');
    final result = await handleBiometricPunch(
      userId: asInt(staff['id']),
      branchId: asInt(staff['branch_id'], user.branchId ?? 1),
      method: 'biometric_device',
      confidence: asDouble(b['confidence'], 99.5),
      deviceId: (b['device_id'] ?? 'zkteco-terminal').toString(),
      notes: 'Hardware fingerprint terminal punch',
    );
    ctx.hub.broadcast('staff.updated', {'attendance_user_id': staff['id']});
    return jsonOk({...result, 'staff_name': staff['full_name']});
  });

  // ==================== COMPARISONS, DAILY SUMMARY, FORECASTING, KPRA BREAKDOWN, PEOPLE HISTORY ====================

  r.get('/api/reports/compare', (Request req) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.reportsSales);
    final today = PktTime.formatDate(DateTime.now());
    final nowPkt = PktTime.nowPktWall();
    final thisMonthStart = '${nowPkt.year}-${nowPkt.month.toString().padLeft(2, '0')}-01';
    final prevMonthEndDt = DateTime.utc(nowPkt.year, nowPkt.month, 0);
    final prevMonthStart = '${prevMonthEndDt.year}-${prevMonthEndDt.month.toString().padLeft(2, '0')}-01';
    final prevMonthEnd = '${prevMonthEndDt.year}-${prevMonthEndDt.month.toString().padLeft(2, '0')}-${prevMonthEndDt.day.toString().padLeft(2, '0')}';

    final aFrom = req.url.queryParameters['a_from'] ?? thisMonthStart;
    final aTo = req.url.queryParameters['a_to'] ?? today;
    final bFrom = req.url.queryParameters['b_from'] ?? prevMonthStart;
    final bTo = req.url.queryParameters['b_to'] ?? prevMonthEnd;

    final data = await ctx.reports.comparePeriods(
      periodAFrom: aFrom,
      periodATo: aTo,
      periodBFrom: bFrom,
      periodBTo: bTo,
      branchId: qInt(req, 'branch_id'),
    );
    return jsonOk(data);
  });

  r.get('/api/accounting/profit-loss/compare', (Request req) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.accountingView);
    final today = PktTime.formatDate(DateTime.now());
    final nowPkt = PktTime.nowPktWall();
    final thisMonthStart = '${nowPkt.year}-${nowPkt.month.toString().padLeft(2, '0')}-01';
    final prevMonthEndDt = DateTime.utc(nowPkt.year, nowPkt.month, 0);
    final prevMonthStart = '${prevMonthEndDt.year}-${prevMonthEndDt.month.toString().padLeft(2, '0')}-01';
    final prevMonthEnd = '${prevMonthEndDt.year}-${prevMonthEndDt.month.toString().padLeft(2, '0')}-${prevMonthEndDt.day.toString().padLeft(2, '0')}';

    final data = await ctx.accounting.compareProfitAndLoss(
      currentFrom: req.url.queryParameters['current_from'] ?? thisMonthStart,
      currentTo: req.url.queryParameters['current_to'] ?? today,
      previousFrom: req.url.queryParameters['previous_from'] ?? prevMonthStart,
      previousTo: req.url.queryParameters['previous_to'] ?? prevMonthEnd,
      branchId: qInt(req, 'branch_id'),
    );
    return jsonOk(data);
  });

  r.get('/api/accounting/profit-loss/export.xlsx', (Request req) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.accountingView);
    final q = req.url.queryParameters;
    final pnl = await ctx.accounting.getProfitAndLoss(
      fromDate: q['from_date'],
      toDate: q['to_date'],
      branchId: qInt(req, 'branch_id'),
    );
    final bytes = ctx.excel.exportProfitAndLossExcel(pnl);
    return Response.ok(
      bytes,
      headers: {
        'content-type': 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
        'content-disposition': 'attachment; filename="viola_cafe_auto_pnl.xlsx"',
      },
    );
  });

  r.get('/api/accounting/auto-ledger', (Request req) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.accountingView);
    final q = req.url.queryParameters;
    final data = await ctx.accounting.getAutoLedger(
      ledgerType: q['type'] ?? 'sjl',
      fromDate: q['from_date'],
      toDate: q['to_date'],
      branchId: qInt(req, 'branch_id'),
      accountId: qInt(req, 'account_id'),
      search: q['q'] ?? q['search'],
    );
    return jsonOk(data);
  });

  r.get('/api/accounting/auto-ledger/export.xlsx', (Request req) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.accountingView);
    final q = req.url.queryParameters;
    final type = q['type'] ?? 'sjl';
    final ledger = await ctx.accounting.getAutoLedger(
      ledgerType: type,
      fromDate: q['from_date'],
      toDate: q['to_date'],
      branchId: qInt(req, 'branch_id'),
      accountId: qInt(req, 'account_id'),
      search: q['q'] ?? q['search'],
    );
    final bytes = ctx.excel.exportAutoLedgerExcel(ledger);
    return Response.ok(
      bytes,
      headers: {
        'content-type': 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
        'content-disposition': 'attachment; filename="viola_cafe_auto_${type}_ledger.xlsx"',
      },
    );
  });

  r.get('/api/reports/item-wise', (Request req) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.reportsSales);
    final q = req.url.queryParameters;
    final today = PktTime.formatDate(DateTime.now());
    final data = await ctx.reports.getItemWiseSalesReport(
      fromDate: q['from_date'] ?? today,
      toDate: q['to_date'] ?? q['from_date'] ?? today,
      compareFrom: q['compare_from'],
      compareTo: q['compare_to'],
      branchId: qInt(req, 'branch_id'),
      search: q['q'] ?? q['search'],
      category: q['category'],
      sortBy: q['sort_by'] ?? 'net_sales',
    );
    return jsonOk(data);
  });

  r.get('/api/reports/item-wise/export.xlsx', (Request req) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.reportsSales);
    final q = req.url.queryParameters;
    final today = PktTime.formatDate(DateTime.now());
    final report = await ctx.reports.getItemWiseSalesReport(
      fromDate: q['from_date'] ?? today,
      toDate: q['to_date'] ?? q['from_date'] ?? today,
      compareFrom: q['compare_from'],
      compareTo: q['compare_to'],
      branchId: qInt(req, 'branch_id'),
      search: q['q'] ?? q['search'],
      category: q['category'],
      sortBy: q['sort_by'] ?? 'net_sales',
    );
    final bytes = ctx.excel.exportItemWiseSalesExcel(report);
    return Response.ok(
      bytes,
      headers: {
        'content-type': 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
        'content-disposition': 'attachment; filename="viola_cafe_item_wise_sales.xlsx"',
      },
    );
  });

  r.get('/api/accounting/channel-plus-minus', (Request req) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.accountingView);
    final data = await ctx.accounting.getPaymentChannelPlusMinus(
      fromDate: req.url.queryParameters['from_date'],
      toDate: req.url.queryParameters['to_date'],
      branchId: qInt(req, 'branch_id'),
    );
    return jsonOk(data);
  });

  r.get('/api/reports/daily-summary', (Request req) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.reportsSales);
    final today = PktTime.formatDate(DateTime.now());
    final d30 = DateTime.now().toUtc().add(PktTime.pktOffset).subtract(const Duration(days: 29));
    final defaultFrom = '${d30.year}-${d30.month.toString().padLeft(2, '0')}-${d30.day.toString().padLeft(2, '0')}';
    final data = await ctx.reports.getDailyTransactionAndAverageSummary(
      fromDate: req.url.queryParameters['from_date'] ?? defaultFrom,
      toDate: req.url.queryParameters['to_date'] ?? today,
      branchId: qInt(req, 'branch_id'),
    );
    return jsonOk(data);
  });

  r.get('/api/reports/table-server-summary', (Request req) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.reportsSales);
    final today = PktTime.formatDate(DateTime.now());
    final data = await ctx.reports.getTableServerGuestSummary(
      fromDate: req.url.queryParameters['from_date'] ?? today,
      toDate: req.url.queryParameters['to_date'] ?? today,
      branchId: qInt(req, 'branch_id'),
    );
    return jsonOk(data);
  });

  r.get('/api/reports/forecast', (Request req) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.reportsSales);
    final data = await ctx.reports.getSalesForecast(
      branchId: qInt(req, 'branch_id'),
      lookbackDays: qInt(req, 'lookback_days') ?? 30,
    );
    return jsonOk(data);
  });

  r.get('/api/kpra/summary', (Request req) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.kpraView);
    final data = await ctx.kpra.getKpraPaymentSummary(
      fromDate: req.url.queryParameters['from_date'],
      toDate: req.url.queryParameters['to_date'],
      branchId: qInt(req, 'branch_id'),
    );
    return jsonOk(data);
  });

  r.get('/api/customers/history', (Request req) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.customersManage);
    final qp = req.url.queryParameters;
    final data = await ctx.reports.getCustomerPeopleHistory(
      search: qp['search'] ?? qp['q'],
      dishFilter: qp['dish'],
      inactiveDays: qInt(req, 'inactive_days'),
      orderType: qp['order_type'],
      sortBy: qp['sort_by'] ?? 'total_spent',
      ascending: qp['asc'] == 'true' || (qp['sort_dir'] ?? '').toLowerCase() == 'asc',
      limit: qInt(req, 'limit') ?? 200,
    );
    return jsonOk(data);
  });

  /// Instant POS lookup by phone number: returns saved name, last visit days, favorite dish,
  /// and any active Win-Back Discount so the cashier can apply it in 1 tap!
  r.get('/api/customers/lookup', (Request req) async {
    authenticate(req, ctx.security);
    final rawPhone = (req.url.queryParameters['phone'] ?? '').trim();
    if (rawPhone.isEmpty) {
      return jsonOk({'customer': null});
    }
    final cust = await ctx.db.queryOne(
      '''
      SELECT c.*,
             MAX(o.completed_at) AS last_visit_at,
             COUNT(DISTINCT o.id) FILTER (WHERE o.status IN ('completed', 'partially_refunded'))::INTEGER AS order_count
      FROM customers c
      LEFT JOIN orders o ON o.customer_id = c.id OR (o.customer_id IS NULL AND o.customer_phone <> '' AND o.customer_phone = c.phone)
      WHERE c.phone = @ph
         OR (NULLIF(regexp_replace(c.phone, '[^0-9]', '', 'g'), '') IS NOT NULL
             AND regexp_replace(c.phone, '[^0-9]', '', 'g') = regexp_replace(@ph, '[^0-9]', '', 'g'))
      GROUP BY c.id
      LIMIT 1
      ''',
      params: {'ph': rawPhone},
    );
    if (cust == null) return jsonOk({'customer': null});

    final favRow = await ctx.db.queryOne(
      '''
      SELECT oi.item_name, SUM(oi.quantity)::INTEGER AS qty
      FROM order_items oi
      JOIN orders o ON o.id = oi.order_id
      WHERE (o.customer_id = @cid OR o.customer_phone = @ph)
        AND o.status IN ('completed', 'partially_refunded')
        AND COALESCE(oi.item_status, 'active') = 'active'
      GROUP BY oi.item_name
      ORDER BY qty DESC
      LIMIT 1
      ''',
      params: {'cid': asInt(cust['id']), 'ph': cust['phone']},
    );

    final nowUtc = DateTime.now().toUtc();
    DateTime? lastVisit;
    if (cust['last_visit_at'] is DateTime) {
      lastVisit = (cust['last_visit_at'] as DateTime).toUtc();
    } else if (cust['last_visit_at'] != null) {
      lastVisit = DateTime.tryParse(cust['last_visit_at'].toString())?.toUtc();
    }
    DateTime? expAt;
    if (cust['winback_discount_expires_at'] is DateTime) {
      expAt = (cust['winback_discount_expires_at'] as DateTime).toUtc();
    } else if (cust['winback_discount_expires_at'] != null) {
      expAt = DateTime.tryParse(cust['winback_discount_expires_at'].toString())?.toUtc();
    }
    final wbType = (cust['winback_discount_type'] as String? ?? '').trim();
    final wbVal = asInt(cust['winback_discount_value']);
    final hasActiveWinback = wbType.isNotEmpty && wbVal > 0 && (expAt == null || expAt.isAfter(nowUtc));

    return jsonOk({
      'customer': {
        ...cust,
        'days_since_last_order': lastVisit == null ? null : nowUtc.difference(lastVisit).inDays,
        'favorite_dish': favRow?['item_name'] ?? '—',
        'has_active_winback_discount': hasActiveWinback,
      },
    });
  });

  /// Assign or clear a Win-Back Discount (percent or fixed PKR) for an inactive customer!
  r.post('/api/customers/<id>/winback-discount', (Request req, String id) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.customersManage);
    final cid = int.parse(id);
    final b = await readJsonBody(req);
    final clear = b['clear'] == true;

    final existing = await ctx.db.queryOne('SELECT * FROM customers WHERE id = @id', params: {'id': cid});
    if (existing == null) throw const ApiException(404, 'Customer not found.');

    Map<String, dynamic>? updated;
    if (clear) {
      updated = await ctx.db.queryOne(
        '''
        UPDATE customers
        SET winback_discount_type = '',
            winback_discount_value = 0,
            winback_discount_reason = '',
            winback_discount_expires_at = NULL,
            updated_at = NOW()
        WHERE id = @id
        RETURNING *
        ''',
        params: {'id': cid},
      );
    } else {
      final dtype = (b['discount_type'] as String? ?? 'percent').trim().toLowerCase();
      if (dtype != 'percent' && dtype != 'fixed') {
        throw const ApiException(400, 'discount_type must be "percent" or "fixed".');
      }
      final dval = asInt(b['discount_value']);
      if (dval <= 0) throw const ApiException(400, 'Discount value must be greater than 0.');
      if (dtype == 'percent' && dval > 100) {
        throw const ApiException(400, 'Percent discount cannot exceed 100%.');
      }
      final validDays = asInt(b['valid_days'], 14).clamp(1, 365);
      final reason = (b['reason'] as String? ?? 'Win-back discount for returning customer').trim();
      final contactNote = (b['contact_note'] as String? ?? '').trim();
      final expiresIso = DateTime.now().toUtc().add(Duration(days: validDays)).toIso8601String();

      updated = await ctx.db.queryOne(
        '''
        UPDATE customers
        SET winback_discount_type = @dt,
            winback_discount_value = @dv,
            winback_discount_reason = @dr,
            winback_discount_expires_at = CAST(@exp AS TIMESTAMPTZ),
            winback_discount_assigned_at = NOW(),
            winback_discount_assigned_by = @uid,
            last_contacted_at = CASE WHEN @cn <> '' THEN NOW() ELSE last_contacted_at END,
            last_contact_note = CASE WHEN @cn <> '' THEN @cn ELSE last_contact_note END,
            updated_at = NOW()
        WHERE id = @id
        RETURNING *
        ''',
        params: {
          'id': cid,
          'dt': dtype,
          'dv': dval,
          'dr': reason,
          'exp': expiresIso,
          'uid': user.id,
          'cn': contactNote,
        },
      );
    }

    await ctx.security.logAudit(
      db: ctx.db,
      branchId: user.branchId,
      actorUserId: user.id,
      action: clear ? 'customer.winback_cleared' : 'customer.winback_assigned',
      entityType: 'customer',
      entityId: cid.toString(),
      reason: (b['reason'] as String? ?? 'Win-back retention offer'),
      after: {
        'discount_type': updated?['winback_discount_type'],
        'discount_value': updated?['winback_discount_value'],
      },
    );
    ctx.hub.broadcast('customers.updated', {'customer_id': cid});
    return jsonOk({'customer': updated});
  });

  /// Log outreach (WhatsApp / Call / SMS) to an inactive customer.
  r.post('/api/customers/<id>/contact-log', (Request req, String id) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.customersManage);
    final cid = int.parse(id);
    final b = await readJsonBody(req);
    final note = (b['note'] as String? ?? 'Contacted with win-back offer').trim();
    final updated = await ctx.db.queryOne(
      '''
      UPDATE customers
      SET last_contacted_at = NOW(), last_contact_note = @note, updated_at = NOW()
      WHERE id = @id
      RETURNING *
      ''',
      params: {'id': cid, 'note': note},
    );
    if (updated == null) throw const ApiException(404, 'Customer not found.');
    ctx.hub.broadcast('customers.updated', {'customer_id': cid});
    return jsonOk({'customer': updated});
  });

  // ==================== SMART ZERO-ERROR EXCEL AUTO-TEMPLATE AGENT ====================

  r.post('/api/smart-import/analyze', (Request req) async {
    authenticate(req, ctx.security);
    final b = await readJsonBody(req);
    final b64 = (b['file_base64'] as String? ?? '').trim();
    if (b64.isEmpty) throw const ApiException(400, 'file_base64 is required.');
    final bytes = Uint8List.fromList(base64Decode(b64));
    final colMap = b['column_map'] is Map
        ? (b['column_map'] as Map).map((k, v) => MapEntry(k.toString(), v.toString()))
        : null;
    final res = await ctx.smartImport.analyzeFile(
      bytes: bytes,
      fileName: b['file_name'] as String?,
      requestedType: b['import_type'] as String?,
      columnMap: colMap,
      defaultSupplierId: b['default_supplier_id'] == null ? null : asInt(b['default_supplier_id']),
    );
    return jsonOk(res);
  });

  r.post('/api/smart-import/commit', (Request req) async {
    final user = authenticate(req, ctx.security);
    final b = await readJsonBody(req);
    final importType = (b['import_type'] as String? ?? '').trim();
    final rows = (b['rows'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();
    final res = await ctx.smartImport.commitConfirmedRows(
      importType: importType,
      rows: rows,
      branchId: asInt(b['branch_id'], user.branchId ?? 1),
      storageLocationId: b['storage_location_id'] == null ? null : asInt(b['storage_location_id']),
      receiveStockNow: b['receive_stock_now'] == true,
      actor: user,
    );
    ctx.hub.broadcast('inventory.updated', {'smart_import': importType});
    ctx.hub.broadcast('menu.updated', {'smart_import': importType});
    ctx.hub.broadcast('suppliers.updated', {'smart_import': importType});
    return jsonOk(res, statusCode: 201);
  });

  r.post('/api/smart-import/export.xlsx', (Request req) async {
    authenticate(req, ctx.security);
    final b = await readJsonBody(req);
    final importType = (b['import_type'] as String? ?? 'supplier_invoice').trim();
    final rows = (b['rows'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();
    final bytes = ctx.smartImport.exportNormalizedExcel(importType, rows);
    return Response.ok(
      bytes,
      headers: {
        'content-type': 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
        'content-disposition': 'attachment; filename="viola_converted_$importType.xlsx"',
      },
    );
  });
}
