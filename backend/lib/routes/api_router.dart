import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:shelf/shelf.dart';
import 'package:shelf_cors_headers/shelf_cors_headers.dart';
import 'package:shelf_router/shelf_router.dart';
import 'package:shelf_static/shelf_static.dart';
import 'package:shelf_web_socket/shelf_web_socket.dart';
import 'package:viola_shared/viola_shared.dart';
import '../auth/security.dart';
import '../db/database.dart';
import '../services/accounting_service.dart';
import '../services/report_service.dart';
import 'app_context.dart';
import 'enterprise_routes.dart';

Handler buildApiHandler(AppContext ctx) {
  final r = Router();

  // ==================== HEALTH & REALTIME ====================
  r.get('/health', (Request req) async {
    await ctx.db.execute('SELECT 1');
    return jsonOk({
      'status': 'ok',
      'service': 'viola_cafe_backend',
      'time_pkt': PktTime.formatReceipt(DateTime.now()),
      'ws_clients': ctx.hub.connectedCount,
    });
  });

  r.get('/ws', webSocketHandler((webSocket, _) {
    ctx.hub.register(webSocket);
  }));

  // Mount enterprise routes before parameterized <id> routes so static paths like
  // /api/customers/history and /api/orders/preview-recipe always match first.
  registerEnterpriseRoutes(r, ctx);

  // ==================== CUSTOMER QR MENU & PUBLIC ORDERING: TURNED OFF ====================
  // Customer-facing menus and self-ordering are disabled for this deployment.
  // Old table-tent links and bookmarks get a clear 410 Gone and can never create an order.
  Response gone(Request req) => Response(
        410,
        body: jsonEncode({
          'error': 'Customer ordering is turned off at this café. Please order at the counter.',
          'code': 'public_ordering_disabled',
        }),
        headers: {'content-type': 'application/json; charset=utf-8'},
      );
  r.all('/qr', (Request req) => gone(req));
  r.all('/qr/<rest|.*>', (Request req, String rest) => gone(req));
  r.all('/api/public/<rest|.*>', (Request req, String rest) => gone(req));

  // ==================== AUTH ====================
  r.post('/api/auth/login', (Request req) async {
    final body = await readJsonBody(req);
    final login = (body['username'] ?? body['email'] ?? '').toString().trim();
    final password = (body['password'] ?? '').toString();
    final deviceInfo = (body['device_info'] ?? req.headers['user-agent'] ?? '').toString();
    final ipAddr = req.headers['x-forwarded-for'] ?? req.headers['x-real-ip'] ?? 'local';
    if (login.isEmpty || password.isEmpty) {
      throw const ApiException(400, 'Username/email and password are required.');
    }
    final userRow = await ctx.db.queryOne(
      'SELECT * FROM users WHERE (LOWER(username) = LOWER(@l) OR LOWER(email) = LOWER(@l))',
      params: {'l': login},
    );

    // Always run verifySecret (even if userRow is null) to prevent password timing side-channels!
    final validSecret = ctx.security.verifySecret(password, userRow?['password_hash'] as String?);
    if (userRow == null || !validSecret) {
      await ctx.security.recordLoginEvent(
        db: ctx.db,
        businessId: userRow == null ? null : asInt(userRow['business_id']),
        branchId: userRow?['branch_id'] == null ? null : asInt(userRow!['branch_id']),
        userId: userRow == null ? null : asInt(userRow['id']),
        usernameAttempted: login,
        eventType: 'login_failed',
        ipAddress: ipAddr,
        deviceInfo: deviceInfo,
      );
      throw const ApiException(401, 'Invalid username or password.');
    }
    final loginRole = StaffRole.fromCode(userRow['role'] as String);
    if (userRow['is_active'] != true || !loginRole.isActiveRole) {
      throw const ApiException(
        403,
        'This account is inactive. Only the Owner and Manager can sign in. Ask the Owner for access.',
      );
    }
    final authUser = ctx.security.userFromRow(userRow)!;
    final logEv = await ctx.security.recordLoginEvent(
      db: ctx.db,
      businessId: authUser.businessId,
      branchId: authUser.branchId,
      userId: authUser.id,
      usernameAttempted: authUser.username,
      eventType: 'login_success',
      ipAddress: ipAddr,
      deviceInfo: deviceInfo,
    );
    if (logEv['is_suspicious'] == true) {
      ctx.hub.broadcast('security.incident', {
        'severity': 'high',
        'title': 'Frequent Repeated Logins (${authUser.username})',
        'actor_username': authUser.username,
      });
    }

    final token = ctx.security.issueToken(authUser);
    final branchesFuture = ctx.db.queryMaps(
      'SELECT id, code, name, city, tax_rate, kpra_enabled, kpra_route_mode, kpra_pos_id, kpra_ntn, is_active FROM branches WHERE business_id = @bid ORDER BY id',
      params: {'bid': authUser.businessId},
    );
    final registersFuture = ctx.db.queryMaps('SELECT * FROM registers WHERE is_active = TRUE ORDER BY id');
    return jsonOk({
      'token': token,
      'user': authUser.toJson(),
      'branches': await branchesFuture,
      'registers': await registersFuture,
      'login_suspicious': logEv['is_suspicious'] == true,
    });
  });

  r.get('/api/auth/me', (Request req) async {
    final user = authenticate(req, ctx.security);
    final branches = await ctx.db.queryMaps(
      'SELECT id, code, name, city, tax_rate, kpra_enabled, kpra_route_mode, kpra_pos_id, kpra_ntn, is_active FROM branches WHERE business_id = @bid ORDER BY id',
      params: {'bid': user.businessId},
    );
    final registers = await ctx.db.queryMaps('SELECT * FROM registers WHERE is_active = TRUE ORDER BY id');
    return jsonOk({'user': user.toJson(), 'branches': branches, 'registers': registers});
  });

  // ==================== SETTINGS, BRANCHES & PRINTERS ====================
  r.get('/api/settings/business', (Request req) async {
    final user = authenticate(req, ctx.security);
    final biz = await ctx.db.queryOne(
      '''
      SELECT id, name, legal_name, ntn, strn, phone, email, currency_code, timezone,
             default_tax_rate, loyalty_earn_pkr_per_point, loyalty_redeem_pkr_per_point,
             receipt_header, receipt_footer, high_value_bill_threshold_paisa,
             (sensitive_access_pin_hash IS NOT NULL AND sensitive_access_pin_hash <> '') AS sensitive_pin_configured,
             max_logins_per_hour_alert, auto_screenshot_on_suspicious, created_at, updated_at
      FROM businesses WHERE id = @id
      ''',
      params: {'id': user.businessId},
    );
    final branches = await ctx.db.queryMaps(
      '''
      SELECT id, business_id, code, name, address, city, phone, tax_rate,
             kpra_enabled, kpra_route_mode, kpra_ntn, kpra_pos_id,
             (kpra_api_key != '') AS kpra_key_configured,
             kpra_utility_url, kpra_direct_url, kpra_credit_note_url, is_active
      FROM branches WHERE business_id = @bid ORDER BY id
      ''',
      params: {'bid': user.businessId},
    );
    final registers = await ctx.db.queryMaps('SELECT * FROM registers ORDER BY id');
    return jsonOk({'business': biz, 'branches': branches, 'registers': registers});
  });

  r.put('/api/settings/business', (Request req) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.settingsManage);
    final body = await readJsonBody(req);
    final rawSensitivePin = (body['sensitive_access_pin'] as String? ?? '').trim();
    final sensitivePinHash = rawSensitivePin.isNotEmpty ? ctx.security.hashSecret(rawSensitivePin) : null;
    final updated = await ctx.db.queryOne(
      '''
      UPDATE businesses
      SET name = COALESCE(@name, name),
          legal_name = COALESCE(@lname, legal_name),
          ntn = COALESCE(@ntn, ntn),
          strn = COALESCE(@strn, strn),
          phone = COALESCE(@phone, phone),
          email = COALESCE(@email, email),
          default_tax_rate = COALESCE(@trate, default_tax_rate),
          loyalty_earn_pkr_per_point = COALESCE(@learn, loyalty_earn_pkr_per_point),
          loyalty_redeem_pkr_per_point = COALESCE(@lredeem, loyalty_redeem_pkr_per_point),
          receipt_header = COALESCE(@rh, receipt_header),
          receipt_footer = COALESCE(@rf, receipt_footer),
          high_value_bill_threshold_paisa = COALESCE(@hv, high_value_bill_threshold_paisa),
          sensitive_access_pin_hash = COALESCE(@spin, sensitive_access_pin_hash),
          max_logins_per_hour_alert = COALESCE(@maxl, max_logins_per_hour_alert),
          auto_screenshot_on_suspicious = COALESCE(@autoshot, auto_screenshot_on_suspicious),
          updated_at = NOW()
      WHERE id = @id
      RETURNING id, name, legal_name, ntn, strn, phone, email, currency_code, timezone,
                default_tax_rate, loyalty_earn_pkr_per_point, loyalty_redeem_pkr_per_point,
                receipt_header, receipt_footer, high_value_bill_threshold_paisa,
                (sensitive_access_pin_hash IS NOT NULL AND sensitive_access_pin_hash <> '') AS sensitive_pin_configured,
                max_logins_per_hour_alert, auto_screenshot_on_suspicious
      ''',
      params: {
        'id': user.businessId,
        'name': body['name'],
        'lname': body['legal_name'],
        'ntn': body['ntn'],
        'strn': body['strn'],
        'phone': body['phone'],
        'email': body['email'],
        'trate': body['default_tax_rate'],
        'learn': body['loyalty_earn_pkr_per_point'],
        'lredeem': body['loyalty_redeem_pkr_per_point'],
        'rh': body['receipt_header'],
        'rf': body['receipt_footer'],
        'hv': body['high_value_bill_threshold_paisa'],
        'spin': sensitivePinHash,
        'maxl': body['max_logins_per_hour_alert'],
        'autoshot': body['auto_screenshot_on_suspicious'],
      },
    );
    ctx.hub.broadcast('settings.updated', {'type': 'business'});
    return jsonOk({'business': updated});
  });

  r.post('/api/branches', (Request req) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.settingsManage);
    final b = await readJsonBody(req);
    final row = await ctx.db.queryOne(
      '''
      INSERT INTO branches (
        business_id, code, name, address, city, phone, tax_rate,
        kpra_enabled, kpra_route_mode, kpra_ntn, kpra_pos_id, kpra_api_key
      ) VALUES (
        @bid, @code, @name, @addr, @city, @phone, @trate,
        @ke, @kmode, @kntn, @kpos, @kkey
      ) RETURNING id, code, name, address, city, phone, tax_rate, kpra_enabled, kpra_route_mode, kpra_ntn, kpra_pos_id
      ''',
      params: {
        'bid': user.businessId,
        'code': (b['code'] as String).trim().toUpperCase(),
        'name': (b['name'] as String).trim(),
        'addr': b['address'] ?? '',
        'city': b['city'] ?? 'Peshawar',
        'phone': b['phone'] ?? '',
        'trate': asDouble(b['tax_rate'], 16.0),
        'ke': b['kpra_enabled'] ?? true,
        'kmode': b['kpra_route_mode'] ?? 'windows_utility',
        'kntn': b['kpra_ntn'] ?? '',
        'kpos': b['kpra_pos_id'] ?? '',
        'kkey': b['kpra_api_key'] ?? '',
      },
    );
    // Create default storage location & register for new branch
    await ctx.db.execute(
      "INSERT INTO storage_locations (branch_id, code, name, is_default) VALUES (@bid, 'MAIN-STORE', 'Main Store', TRUE)",
      params: {'bid': asInt(row!['id'])},
    );
    await ctx.db.execute(
      "INSERT INTO registers (branch_id, code, name) VALUES (@bid, 'POS-1', 'Counter Till 1')",
      params: {'bid': asInt(row['id'])},
    );
    ctx.hub.broadcast('settings.updated', {'type': 'branch', 'branch_id': row['id']});
    return jsonOk({'branch': row}, statusCode: 201);
  });

  r.put('/api/branches/<id>', (Request req, String id) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.kpraManage);
    final b = await readJsonBody(req);
    final updated = await ctx.db.queryOne(
      '''
      UPDATE branches
      SET name = COALESCE(@name, name),
          address = COALESCE(@addr, address),
          phone = COALESCE(@phone, phone),
          tax_rate = COALESCE(@trate, tax_rate),
          kpra_enabled = COALESCE(@ke, kpra_enabled),
          kpra_route_mode = COALESCE(@kmode, kpra_route_mode),
          kpra_ntn = COALESCE(@kntn, kpra_ntn),
          kpra_pos_id = COALESCE(@kpos, kpra_pos_id),
          kpra_api_key = CASE WHEN @kkey IS NOT NULL AND @kkey != '' THEN @kkey ELSE kpra_api_key END,
          kpra_utility_url = COALESCE(@kutil, kpra_utility_url),
          kpra_direct_url = COALESCE(@kdir, kpra_direct_url),
          kpra_credit_note_url = COALESCE(@kcn, kpra_credit_note_url),
          updated_at = NOW()
      WHERE id = @id
      RETURNING id, code, name, address, city, phone, tax_rate, kpra_enabled, kpra_route_mode, kpra_ntn, kpra_pos_id, (kpra_api_key != '') AS kpra_key_configured, kpra_utility_url, kpra_direct_url
      ''',
      params: {
        'id': int.parse(id),
        'name': b['name'],
        'addr': b['address'],
        'phone': b['phone'],
        'trate': b['tax_rate'],
        'ke': b['kpra_enabled'],
        'kmode': b['kpra_route_mode'],
        'kntn': b['kpra_ntn'],
        'kpos': b['kpra_pos_id'],
        'kkey': b['kpra_api_key'],
        'kutil': b['kpra_utility_url'],
        'kdir': b['kpra_direct_url'],
        'kcn': b['kpra_credit_note_url'],
      },
    );
    if (updated != null) {
      ctx.hub.broadcast('settings.updated', {'type': 'branch', 'branch_id': int.parse(id)});
    }
    return jsonOk({'branch': updated});
  });

  r.get('/api/printers', (Request req) async {
    authenticate(req, ctx.security);
    final bid = req.url.queryParameters['branch_id'];
    final rows = bid != null
        ? await ctx.db.queryMaps('SELECT * FROM printers WHERE branch_id = @bid ORDER BY id', params: {'bid': int.parse(bid)})
        : await ctx.db.queryMaps('SELECT * FROM printers ORDER BY id');
    return jsonOk({'printers': rows});
  });

  r.post('/api/printers', (Request req) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.posPrinterManage);
    final b = await readJsonBody(req);
    final row = await ctx.db.queryOne(
      '''
      INSERT INTO printers (branch_id, name, role, station, paper_width_mm, connection_type, host, port, device_name, is_default)
      VALUES (@bid, @name, @role, @station, @width, @ctype, @host, @port, @dev, @def)
      RETURNING *
      ''',
      params: {
        'bid': asInt(b['branch_id'], user.branchId ?? 1),
        'name': b['name'],
        'role': b['role'] ?? 'receipt',
        'station': b['station'] ?? 'all',
        'width': asInt(b['paper_width_mm'], 80),
        'ctype': b['connection_type'] ?? 'simulated',
        'host': b['host'] ?? '127.0.0.1',
        'port': asInt(b['port'], 9100),
        'dev': b['device_name'] ?? '',
        'def': b['is_default'] ?? false,
      },
    );
    ctx.hub.broadcast('settings.updated', {'type': 'printer', 'printer_id': row?['id']});
    return jsonOk({'printer': row}, statusCode: 201);
  });

  r.put('/api/printers/<id>', (Request req, String id) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.posPrinterManage);
    final b = await readJsonBody(req);
    final pid = int.parse(id);
    final updated = await ctx.db.queryOne(
      '''
      UPDATE printers
      SET name = COALESCE(@name, name),
          role = COALESCE(@role, role),
          station = COALESCE(@station, station),
          paper_width_mm = COALESCE(@width, paper_width_mm),
          connection_type = COALESCE(@ctype, connection_type),
          host = COALESCE(@host, host),
          port = COALESCE(@port, port),
          device_name = COALESCE(@dev, device_name),
          is_default = COALESCE(@def, is_default),
          is_active = COALESCE(@act, is_active)
      WHERE id = @id RETURNING *
      ''',
      params: {
        'id': pid,
        'name': b['name'],
        'role': b['role'],
        'station': b['station'],
        'width': b['paper_width_mm'],
        'ctype': b['connection_type'],
        'host': b['host'],
        'port': b['port'],
        'dev': b['device_name'],
        'def': b['is_default'],
        'act': b['is_active'],
      },
    );
    if (updated == null) throw const ApiException(404, 'Printer not found.');
    ctx.hub.broadcast('settings.updated', {'type': 'printer', 'printer_id': pid});
    return jsonOk({'printer': updated});
  });

  r.delete('/api/printers/<id>', (Request req, String id) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.posPrinterManage);
    final pid = int.parse(id);
    await ctx.db.execute('UPDATE registers SET receipt_printer_id = NULL WHERE receipt_printer_id = @id',
        params: {'id': pid});
    await ctx.db.execute('DELETE FROM print_jobs WHERE printer_id = @id', params: {'id': pid});
    final res = await ctx.db.execute('DELETE FROM printers WHERE id = @id', params: {'id': pid});
    if (res.affectedRows == 0) throw const ApiException(404, 'Printer not found.');
    ctx.hub.broadcast('settings.updated', {'type': 'printer', 'deleted_printer_id': pid});
    return jsonOk({'ok': true});
  });

  r.post('/api/printers/<id>/test', (Request req, String id) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.posPrinterManage);
    final job = await ctx.printer.testPrinter(int.parse(id));
    return jsonOk({'print_job': job});
  });

  r.get('/api/print-jobs', (Request req) async {
    authenticate(req, ctx.security);
    final rows = await ctx.db.queryMaps('SELECT * FROM print_jobs ORDER BY id DESC LIMIT 50');
    return jsonOk({'print_jobs': rows});
  });

  r.post('/api/print-jobs/<id>/retry', (Request req, String id) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.posOperate);
    final job = await ctx.printer.retryPrintJob(int.parse(id));
    return jsonOk({'print_job': job});
  });

  // ==================== MENU MANAGEMENT ====================
  r.get('/api/menu', (Request req) async {
    final user = authenticate(req, ctx.security);
    final menu = await _loadFullMenu(ctx.db, user.businessId, onlyActive: false);
    return jsonOk({...menu, 'synced_at': DateTime.now().toUtc().toIso8601String()});
  });

  r.post('/api/menu/categories', (Request req) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.menuManage);
    final b = await readJsonBody(req);
    final row = await ctx.db.queryOne(
      'INSERT INTO menu_categories (business_id, name, sort_order, kitchen_station) VALUES (@bid, @name, @so, @ks) RETURNING *',
      params: {
        'bid': user.businessId,
        'name': (b['name'] as String).trim(),
        'so': asInt(b['sort_order']),
        'ks': b['kitchen_station'] ?? 'espresso_bar',
      },
    );
    ctx.hub.broadcast('menu.updated', {'category_id': row?['id']});
    return jsonOk({'category': row}, statusCode: 201);
  });

  r.put('/api/menu/categories/<id>', (Request req, String id) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.menuManage);
    final b = await readJsonBody(req);
    final cid = int.parse(id);
    final updated = await ctx.db.queryOne(
      '''
      UPDATE menu_categories
      SET name = COALESCE(@name, name),
          sort_order = COALESCE(@so, sort_order),
          kitchen_station = COALESCE(@ks, kitchen_station),
          is_active = COALESCE(@act, is_active)
      WHERE id = @id RETURNING *
      ''',
      params: {
        'id': cid,
        'name': b['name'],
        'so': b['sort_order'],
        'ks': b['kitchen_station'],
        'act': b['is_active'],
      },
    );
    if (updated == null) throw const ApiException(404, 'Category not found.');
    ctx.hub.broadcast('menu.updated', {'category_id': cid});
    return jsonOk({'category': updated});
  });

  r.delete('/api/menu/categories/<id>', (Request req, String id) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.menuManage);
    final cid = int.parse(id);
    final hasItems = await ctx.db.queryOne(
      'SELECT COUNT(*)::INT AS n FROM menu_items WHERE category_id = @id',
      params: {'id': cid},
    );
    if (asInt(hasItems?['n']) > 0) {
      throw const ApiException(400, 'Move or delete items in this category before deleting it.');
    }
    final res = await ctx.db.execute('DELETE FROM menu_categories WHERE id = @id', params: {'id': cid});
    if (res.affectedRows == 0) throw const ApiException(404, 'Category not found.');
    ctx.hub.broadcast('menu.updated', {'deleted_category_id': cid});
    return jsonOk({'ok': true});
  });

  r.post('/api/menu/items', (Request req) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.menuManage);
    final b = await readJsonBody(req);
    final item = await ctx.db.runTx((tx) async {
      final created = await ctx.db.queryOne(
        '''
        INSERT INTO menu_items (business_id, category_id, sku, name, description, base_price_paisa, kitchen_station, is_combo)
        VALUES (@bid, @cid, @sku, @name, @desc, @price, @ks, @combo)
        RETURNING *
        ''',
        params: {
          'bid': user.businessId,
          'cid': asInt(b['category_id']),
          'sku': (b['sku'] as String).trim().toUpperCase(),
          'name': (b['name'] as String).trim(),
          'desc': b['description'] ?? '',
          'price': asInt(b['base_price_paisa']),
          'ks': b['kitchen_station'] ?? 'espresso_bar',
          'combo': b['is_combo'] ?? false,
        },
        session: tx,
      );
      final itemId = asInt(created!['id']);
      for (final v in (b['variants'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>()) {
        await ctx.db.execute(
          'INSERT INTO menu_variants (menu_item_id, name, price_delta_paisa, is_default) VALUES (@mid, @name, @pd, @def)',
          params: {
            'mid': itemId,
            'name': v['name'],
            'pd': asInt(v['price_delta_paisa']),
            'def': v['is_default'] ?? false,
          },
          session: tx,
        );
      }
      await ctx.security.logAudit(
        db: ctx.db,
        branchId: user.branchId,
        actorUserId: user.id,
        action: 'menu.item_create',
        entityType: 'menu_item',
        entityId: itemId.toString(),
        after: created,
        session: tx,
      );
      return created;
    });
    ctx.hub.broadcast('menu.updated', {'item_id': item['id']});
    return jsonOk({'item': item}, statusCode: 201);
  });

  r.put('/api/menu/items/<id>', (Request req, String id) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.menuManage);
    final b = await readJsonBody(req);
    final itemId = int.parse(id);
    final before = await ctx.db.queryOne('SELECT * FROM menu_items WHERE id = @id', params: {'id': itemId});
    if (before == null) throw const ApiException(404, 'Menu item not found');

    final updated = await ctx.db.queryOne(
      '''
      UPDATE menu_items
      SET category_id = COALESCE(@cid, category_id),
          sku = COALESCE(@sku, sku),
          name = COALESCE(@name, name),
          description = COALESCE(@desc, description),
          base_price_paisa = COALESCE(@price, base_price_paisa),
          kitchen_station = COALESCE(@ks, kitchen_station),
          is_combo = COALESCE(@combo, is_combo),
          is_sold_out = COALESCE(@so, is_sold_out),
          is_active = COALESCE(@act, is_active),
          updated_at = NOW()
      WHERE id = @id RETURNING *
      ''',
      params: {
        'id': itemId,
        'cid': b['category_id'],
        'sku': b['sku'] == null ? null : b['sku'].toString().trim().toUpperCase(),
        'name': b['name'],
        'desc': b['description'],
        'price': b['base_price_paisa'],
        'ks': b['kitchen_station'],
        'combo': b['is_combo'],
        'so': b['is_sold_out'],
        'act': b['is_active'],
      },
    );
    if (b['modifier_ids'] is List) {
      await ctx.db.execute('DELETE FROM menu_item_modifiers WHERE menu_item_id = @id', params: {'id': itemId});
      for (final mid in (b['modifier_ids'] as List)) {
        await ctx.db.execute(
          'INSERT INTO menu_item_modifiers (menu_item_id, modifier_id) VALUES (@iid, @mid) ON CONFLICT DO NOTHING',
          params: {'iid': itemId, 'mid': asInt(mid)},
        );
      }
    }
    await ctx.security.logAudit(
      db: ctx.db,
      branchId: user.branchId,
      actorUserId: user.id,
      action: 'menu.price_or_item_update',
      entityType: 'menu_item',
      entityId: id,
      before: {'base_price_paisa': before['base_price_paisa'], 'is_sold_out': before['is_sold_out']},
      after: {'base_price_paisa': updated?['base_price_paisa'], 'is_sold_out': updated?['is_sold_out']},
    );
    ctx.hub.broadcast('menu.updated', {'item_id': itemId});
    return jsonOk({'item': updated});
  });

  r.delete('/api/menu/items/<id>', (Request req, String id) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.menuManage);
    final itemId = int.parse(id);
    final used = await ctx.db.queryOne(
      'SELECT COUNT(*)::INT AS n FROM order_items WHERE menu_item_id = @id',
      params: {'id': itemId},
    );
    if (asInt(used?['n']) > 0) {
      throw const ApiException(
        400,
        'This item already appears on past bills and cannot be deleted. Turn off "Shown on the till" instead.',
      );
    }
    await ctx.db.execute('DELETE FROM recipes WHERE menu_item_id = @id', params: {'id': itemId});
    await ctx.db.execute('DELETE FROM combo_components WHERE combo_item_id = @id OR component_item_id = @id',
        params: {'id': itemId});
    final res = await ctx.db.execute('DELETE FROM menu_items WHERE id = @id', params: {'id': itemId});
    if (res.affectedRows == 0) throw const ApiException(404, 'Menu item not found.');
    ctx.hub.broadcast('menu.updated', {'deleted_item_id': itemId});
    return jsonOk({'ok': true});
  });

  r.post('/api/menu/items/<id>/variants', (Request req, String id) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.menuManage);
    final itemId = int.parse(id);
    final b = await readJsonBody(req);
    final isDef = b['is_default'] == true;
    if (isDef) {
      await ctx.db.execute('UPDATE menu_variants SET is_default = FALSE WHERE menu_item_id = @id',
          params: {'id': itemId});
    }
    final row = await ctx.db.queryOne(
      'INSERT INTO menu_variants (menu_item_id, name, price_delta_paisa, is_default) VALUES (@mid, @name, @pd, @def) RETURNING *',
      params: {
        'mid': itemId,
        'name': (b['name'] as String).trim(),
        'pd': asInt(b['price_delta_paisa']),
        'def': isDef,
      },
    );
    ctx.hub.broadcast('menu.updated', {'item_id': itemId});
    return jsonOk({'variant': row}, statusCode: 201);
  });

  r.put('/api/menu/variants/<id>', (Request req, String id) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.menuManage);
    final vid = int.parse(id);
    final b = await readJsonBody(req);
    final existing = await ctx.db.queryOne('SELECT * FROM menu_variants WHERE id = @id', params: {'id': vid});
    if (existing == null) throw const ApiException(404, 'Variant not found.');
    if (b['is_default'] == true) {
      await ctx.db.execute('UPDATE menu_variants SET is_default = FALSE WHERE menu_item_id = @mid',
          params: {'mid': existing['menu_item_id']});
    }
    final updated = await ctx.db.queryOne(
      '''
      UPDATE menu_variants
      SET name = COALESCE(@name, name),
          price_delta_paisa = COALESCE(@pd, price_delta_paisa),
          is_default = COALESCE(@def, is_default),
          is_sold_out = COALESCE(@so, is_sold_out)
      WHERE id = @id RETURNING *
      ''',
      params: {
        'id': vid,
        'name': b['name'],
        'pd': b['price_delta_paisa'],
        'def': b['is_default'],
        'so': b['is_sold_out'],
      },
    );
    ctx.hub.broadcast('menu.updated', {'item_id': existing['menu_item_id']});
    return jsonOk({'variant': updated});
  });

  r.delete('/api/menu/variants/<id>', (Request req, String id) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.menuManage);
    final vid = int.parse(id);
    final used = await ctx.db.queryOne('SELECT COUNT(*)::INT AS n FROM order_items WHERE variant_id = @id',
        params: {'id': vid});
    if (asInt(used?['n']) > 0) {
      throw const ApiException(400, 'This option is used on past bills and cannot be deleted.');
    }
    await ctx.db.execute('DELETE FROM recipes WHERE variant_id = @id', params: {'id': vid});
    final res = await ctx.db.execute('DELETE FROM menu_variants WHERE id = @id', params: {'id': vid});
    if (res.affectedRows == 0) throw const ApiException(404, 'Variant not found.');
    ctx.hub.broadcast('menu.updated', {'deleted_variant_id': vid});
    return jsonOk({'ok': true});
  });

  r.post('/api/menu/modifiers', (Request req) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.menuManage);
    final b = await readJsonBody(req);
    final row = await ctx.db.queryOne(
      '''
      INSERT INTO menu_modifiers (business_id, group_name, name, price_paisa)
      VALUES (@bid, @grp, @name, @price) RETURNING *
      ''',
      params: {
        'bid': user.businessId,
        'grp': (b['group_name'] as String? ?? 'Extras').trim(),
        'name': (b['name'] as String).trim(),
        'price': asInt(b['price_paisa']),
      },
    );
    ctx.hub.broadcast('menu.updated', {'modifier_id': row?['id']});
    return jsonOk({'modifier': row}, statusCode: 201);
  });

  r.put('/api/menu/modifiers/<id>', (Request req, String id) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.menuManage);
    final mid = int.parse(id);
    final b = await readJsonBody(req);
    final updated = await ctx.db.queryOne(
      '''
      UPDATE menu_modifiers
      SET group_name = COALESCE(@grp, group_name),
          name = COALESCE(@name, name),
          price_paisa = COALESCE(@price, price_paisa),
          is_active = COALESCE(@act, is_active)
      WHERE id = @id RETURNING *
      ''',
      params: {
        'id': mid,
        'grp': b['group_name'],
        'name': b['name'],
        'price': b['price_paisa'],
        'act': b['is_active'],
      },
    );
    if (updated == null) throw const ApiException(404, 'Extra not found.');
    ctx.hub.broadcast('menu.updated', {'modifier_id': mid});
    return jsonOk({'modifier': updated});
  });

  r.delete('/api/menu/modifiers/<id>', (Request req, String id) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.menuManage);
    final mid = int.parse(id);
    final res = await ctx.db.execute('DELETE FROM menu_modifiers WHERE id = @id', params: {'id': mid});
    if (res.affectedRows == 0) throw const ApiException(404, 'Extra not found.');
    ctx.hub.broadcast('menu.updated', {'deleted_modifier_id': mid});
    return jsonOk({'ok': true});
  });

  r.patch('/api/menu/items/<id>/sold-out', (Request req, String id) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.menuToggleAvailability);
    final b = await readJsonBody(req);
    final soldOut = b['is_sold_out'] == true;
    final updated = await ctx.db.queryOne(
      'UPDATE menu_items SET is_sold_out = @so, updated_at = NOW() WHERE id = @id RETURNING *',
      params: {'so': soldOut, 'id': int.parse(id)},
    );
    if (updated == null) throw const ApiException(404, 'Menu item not found');
    ctx.hub.broadcast('menu.updated', {'item_id': int.parse(id), 'is_sold_out': soldOut});
    return jsonOk({'item': updated});
  });

  r.post('/api/menu/promotions', (Request req) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.menuManage);
    final b = await readJsonBody(req);
    final promo = await ctx.db.queryOne(
      '''
      INSERT INTO promotions (business_id, code, name, discount_type, discount_value, min_order_paisa)
      VALUES (@bid, @code, @name, @dtype, @dval, @min) RETURNING *
      ''',
      params: {
        'bid': user.businessId,
        'code': (b['code'] as String).trim().toUpperCase(),
        'name': b['name'],
        'dtype': b['discount_type'] ?? 'percent',
        'dval': asInt(b['discount_value']),
        'min': asInt(b['min_order_paisa']),
      },
    );
    ctx.hub.broadcast('menu.updated', {'promotion_id': promo?['id']});
    return jsonOk({'promotion': promo}, statusCode: 201);
  });

  r.put('/api/menu/promotions/<id>', (Request req, String id) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.menuManage);
    final pid = int.parse(id);
    final b = await readJsonBody(req);
    final updated = await ctx.db.queryOne(
      '''
      UPDATE promotions
      SET code = COALESCE(@code, code),
          name = COALESCE(@name, name),
          discount_type = COALESCE(@dtype, discount_type),
          discount_value = COALESCE(@dval, discount_value),
          min_order_paisa = COALESCE(@min, min_order_paisa),
          is_active = COALESCE(@act, is_active)
      WHERE id = @id RETURNING *
      ''',
      params: {
        'id': pid,
        'code': b['code'] == null ? null : b['code'].toString().trim().toUpperCase(),
        'name': b['name'],
        'dtype': b['discount_type'],
        'dval': b['discount_value'],
        'min': b['min_order_paisa'],
        'act': b['is_active'],
      },
    );
    if (updated == null) throw const ApiException(404, 'Promotion not found.');
    ctx.hub.broadcast('menu.updated', {'promotion_id': pid});
    return jsonOk({'promotion': updated});
  });

  r.delete('/api/menu/promotions/<id>', (Request req, String id) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.menuManage);
    final pid = int.parse(id);
    final res = await ctx.db.execute('DELETE FROM promotions WHERE id = @id', params: {'id': pid});
    if (res.affectedRows == 0) throw const ApiException(404, 'Promotion not found.');
    ctx.hub.broadcast('menu.updated', {'deleted_promotion_id': pid});
    return jsonOk({'ok': true});
  });

  // ==================== ORDERS, POS & SHIFTS ====================
  r.get('/api/orders', (Request req) async {
    authenticate(req, ctx.security);
    final status = req.url.queryParameters['status'];
    final date = req.url.queryParameters['date'];
    final where = <String>[];
    final params = <String, dynamic>{};
    if (status != null && status.isNotEmpty) {
      where.add('o.status = @st');
      params['st'] = status;
    }
    if (date != null && date.isNotEmpty) {
      where.add('o.business_date = CAST(@dt AS DATE)');
      params['dt'] = date;
    }
    final w = where.isEmpty ? '' : 'WHERE ${where.join(' AND ')}';
    final rows = await ctx.db.queryMaps(
      '''
      SELECT o.*, dt.table_number, u1.full_name AS waiter_name, u2.full_name AS cashier_name,
             ki.status AS kpra_status, ki.qr_verification_url AS kpra_qr_url
      FROM orders o
      LEFT JOIN dining_tables dt ON dt.id = o.table_id
      LEFT JOIN users u1 ON u1.id = o.waiter_user_id
      LEFT JOIN users u2 ON u2.id = o.cashier_user_id
      LEFT JOIN kpra_invoices ki ON ki.order_id = o.id
      $w
      ORDER BY o.created_at DESC
      LIMIT 100
      ''',
      params: params,
    );
    return jsonOk({'orders': rows});
  });

  r.post('/api/orders', (Request req) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.posOperate);
    final b = await readJsonBody(req);
    final order = await ctx.pos.createOrder(
      branchId: asInt(b['branch_id'], user.branchId ?? 1),
      registerId: b['register_id'] == null ? null : asInt(b['register_id']),
      orderType: b['order_type'] as String? ?? 'dine_in',
      orderSource: b['order_source'] as String? ?? (user.role == StaffRole.waiter ? 'waiter_app' : 'counter'),
      tableId: b['table_id'] == null ? null : asInt(b['table_id']),
      guestCount: asInt(b['guest_count'], 1),
      waiterUserId: b['waiter_user_id'] == null ? null : asInt(b['waiter_user_id']),
      serverNo: b['server_no'] as String? ?? '',
      customerId: b['customer_id'] == null ? null : asInt(b['customer_id']),
      customerName: b['customer_name'] as String? ?? '',
      customerPhone: b['customer_phone'] as String? ?? '',
      deliveryAddress: b['delivery_address'] as String? ?? '',
      notes: b['notes'] as String? ?? '',
      punchComment: b['punch_comment'] as String? ?? '',
      items: (b['items'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>(),
      promoCode: b['promo_code'] as String?,
      discountPaisa: asInt(b['discount_paisa']),
      discountReason: b['discount_reason'] as String? ?? '',
      idempotencyKey: b['idempotency_key'] as String?,
      customCreatedAtIso: b['created_at'] as String?,
      actor: user,
    );
    return jsonOk({'order': order}, statusCode: 201);
  });

  r.get('/api/orders/<id>', (Request req, String id) async {
    authenticate(req, ctx.security);
    final order = await ctx.pos.getOrderById(int.parse(id));
    return jsonOk({'order': order});
  });

  r.post('/api/orders/<id>/items', (Request req, String id) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.posOperate);
    final b = await readJsonBody(req);
    final order = await ctx.pos.addItemsToOrder(
      orderId: int.parse(id),
      items: (b['items'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>(),
      punchComment: b['punch_comment'] as String? ?? '',
      actor: user,
    );
    return jsonOk({'order': order});
  });

  r.post('/api/orders/<id>/hold', (Request req, String id) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.posOperate);
    await ctx.db.execute("UPDATE orders SET status = 'held', updated_at = NOW() WHERE id = @id AND status = 'open'",
        params: {'id': int.parse(id)});
    ctx.hub.broadcast('order.updated', {'order_id': int.parse(id), 'status': 'held'});
    return jsonOk({'order': await ctx.pos.getOrderById(int.parse(id))});
  });

  r.post('/api/orders/<id>/resume', (Request req, String id) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.posOperate);
    await ctx.db.execute("UPDATE orders SET status = 'open', updated_at = NOW() WHERE id = @id AND status = 'held'",
        params: {'id': int.parse(id)});
    ctx.hub.broadcast('order.updated', {'order_id': int.parse(id), 'status': 'open'});
    return jsonOk({'order': await ctx.pos.getOrderById(int.parse(id))});
  });

  r.post('/api/orders/<id>/accept-qr', (Request req, String id) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.tablesOperate);
    final oid = int.parse(id);
    final ord = await ctx.db.queryOne('SELECT * FROM orders WHERE id = @id', params: {'id': oid});
    if (ord == null) throw const ApiException(404, 'Order not found');
    await ctx.db.execute("UPDATE orders SET status = 'open', waiter_user_id = @uid, updated_at = NOW() WHERE id = @id",
        params: {'uid': user.id, 'id': oid});
    if (ord['table_id'] != null) {
      await ctx.db.execute("UPDATE dining_tables SET status = 'occupied', current_order_id = @oid WHERE id = @tid",
          params: {'oid': oid, 'tid': asInt(ord['table_id'])});
    }
    final full = await ctx.pos.getOrderById(oid);
    ctx.hub.broadcast('qr_order.accepted', full);
    return jsonOk({'order': full});
  });

  r.post('/api/orders/<id>/reject-qr', (Request req, String id) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.tablesOperate);
    await ctx.db.execute("UPDATE orders SET status = 'voided', updated_at = NOW() WHERE id = @id AND status = 'pending_review'",
        params: {'id': int.parse(id)});
    ctx.hub.broadcast('order.updated', {'order_id': int.parse(id), 'status': 'voided'});
    return jsonOk({'order': await ctx.pos.getOrderById(int.parse(id))});
  });

  r.post('/api/orders/<id>/split-preview', (Request req, String id) async {
    authenticate(req, ctx.security);
    final b = await readJsonBody(req);
    final preview = await ctx.pos.previewSplitBill(
      orderId: int.parse(id),
      mode: b['mode'] as String? ?? 'by_guest_even',
      guestCount: asInt(b['guest_count'], 2),
      itemGroups: (b['item_groups'] as List<dynamic>?)
          ?.map((g) => (g as List<dynamic>).map((x) => asInt(x)).toList())
          .toList(),
    );
    return jsonOk(preview);
  });

  r.post('/api/orders/<id>/checkout', (Request req, String id) async {
    final user = authenticate(req, ctx.security);
    final b = await readJsonBody(req);
    final result = await ctx.pos.checkoutOrder(
      orderId: int.parse(id),
      payments: (b['payments'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>(),
      registerId: b['register_id'] == null ? null : asInt(b['register_id']),
      discountPaisa: asInt(b['discount_paisa']),
      discountReason: b['discount_reason'] as String? ?? '',
      redeemLoyaltyPoints: asInt(b['redeem_loyalty_points']),
      customerId: b['customer_id'] == null ? null : asInt(b['customer_id']),
      printReceipt: b['print_receipt'] != false,
      receiptPrinterId: b['receipt_printer_id'] == null ? null : asInt(b['receipt_printer_id']),
      customCompletedAtIso: b['completed_at'] as String?,
      actor: user,
    );
    return jsonOk(result);
  });

  r.post('/api/orders/<id>/reprint', (Request req, String id) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.posOperate);
    final b = await readJsonBody(req);
    final job = await ctx.pos.printOrderReceipt(
      orderId: int.parse(id),
      printerId: b['printer_id'] == null ? null : asInt(b['printer_id']),
      paperWidthMm: b['paper_width_mm'] == null ? null : asInt(b['paper_width_mm']),
      isReprint: true,
    );
    return jsonOk({'print_job': job});
  });

  r.post('/api/orders/<id>/refund', (Request req, String id) async {
    final user = authenticate(req, ctx.security);
    final b = await readJsonBody(req);
    final res = await ctx.pos.refundOrVoidOrder(
      orderId: int.parse(id),
      refundType: b['refund_type'] as String? ?? 'full',
      reason: b['reason'] as String? ?? '',
      actor: user,
      managerUsername: b['manager_username'] as String?,
      managerPin: b['manager_pin'] as String?,
      paymentMethod: b['payment_method'] as String? ?? 'cash',
      restockInventory: b['restock_inventory'] == true,
      partialItems: (b['items'] as List<dynamic>?)?.cast<Map<String, dynamic>>(),
      customAmountPaisa: b['amount_paisa'] == null ? null : asInt(b['amount_paisa']),
    );
    return jsonOk(res);
  });

  r.post('/api/sync/offline-sale', (Request req) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.posOperate);
    final b = await readJsonBody(req);
    final res = await ctx.pos.syncOfflineSale(payload: b, actor: user);
    return jsonOk(res, statusCode: res['deduplicated'] == true ? 200 : 201);
  });

  r.get('/api/sync/conflicts', (Request req) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.managerApprove);
    final rows = await ctx.db.queryMaps('SELECT * FROM offline_sync_conflicts ORDER BY created_at DESC LIMIT 50');
    return jsonOk({'conflicts': rows});
  });

  r.post('/api/sync/conflicts/<id>/resolve', (Request req, String id) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.managerApprove);
    final b = await readJsonBody(req);
    final updated = await ctx.db.queryOne(
      "UPDATE offline_sync_conflicts SET status = 'resolved', resolved_by_user_id = @uid, resolution_note = @note, resolved_at = NOW() WHERE id = @id RETURNING *",
      params: {'uid': user.id, 'note': b['resolution_note'] ?? 'Reviewed by manager', 'id': int.parse(id)},
    );
    return jsonOk({'conflict': updated});
  });

  // Cashier Shifts
  r.get('/api/shifts', (Request req) async {
    authenticate(req, ctx.security);
    final rows = await ctx.db.queryMaps('''
      SELECT cs.*, r.name AS register_name, u1.full_name AS opened_by_name, u2.full_name AS closed_by_name
      FROM cashier_shifts cs
      JOIN registers r ON r.id = cs.register_id
      JOIN users u1 ON u1.id = cs.opened_by_user_id
      LEFT JOIN users u2 ON u2.id = cs.closed_by_user_id
      ORDER BY cs.id DESC LIMIT 30
    ''');
    return jsonOk({'shifts': rows});
  });

  r.post('/api/shifts/open', (Request req) async {
    final user = authenticate(req, ctx.security);
    final b = await readJsonBody(req);
    final s = await ctx.pos.openShift(
      branchId: asInt(b['branch_id'], user.branchId ?? 1),
      registerId: asInt(b['register_id'], 1),
      openingCashPaisa: asInt(b['opening_cash_paisa']),
      notes: b['notes'] as String? ?? '',
      actor: user,
    );
    ctx.hub.broadcast('shift.updated', {'shift_id': s['id'], 'action': 'open'});
    return jsonOk({'shift': s}, statusCode: 201);
  });

  r.get('/api/shifts/<id>', (Request req, String id) async {
    authenticate(req, ctx.security);
    return jsonOk({'shift': await ctx.pos.getShiftSummary(int.parse(id))});
  });

  r.post('/api/shifts/<id>/cash-movement', (Request req, String id) async {
    final user = authenticate(req, ctx.security);
    final b = await readJsonBody(req);
    final s = await ctx.pos.recordShiftCashMovement(
      shiftId: int.parse(id),
      movementType: b['movement_type'] as String? ?? 'cash_out',
      amountPaisa: asInt(b['amount_paisa']),
      reason: b['reason'] as String? ?? 'Cash drawer adjustment',
      actor: user,
    );
    ctx.hub.broadcast('shift.updated', {'shift_id': int.parse(id), 'action': 'cash_movement'});
    return jsonOk({'shift': s});
  });

  r.post('/api/shifts/<id>/close', (Request req, String id) async {
    final user = authenticate(req, ctx.security);
    final b = await readJsonBody(req);
    final s = await ctx.pos.closeShift(
      shiftId: int.parse(id),
      countedCashPaisa: asInt(b['counted_cash_paisa']),
      notes: b['notes'] as String? ?? '',
      actor: user,
    );
    ctx.hub.broadcast('shift.updated', {'shift_id': int.parse(id), 'action': 'close'});
    return jsonOk({'shift': s});
  });

  // ==================== KITCHEN DISPLAY SYSTEM (KDS) ====================
  r.get('/api/kitchen/tickets', (Request req) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.kitchenView);
    final station = req.url.queryParameters['station'];
    final includeServed = req.url.queryParameters['include_served'] == 'true';

    final where = <String>["o.status IN ('open', 'held', 'completed')"];
    final params = <String, dynamic>{};
    if (!includeServed) {
      where.add("oi.kitchen_status != 'served'");
    }
    if (station != null && station.isNotEmpty && station != 'all') {
      where.add('oi.kitchen_station = @st');
      params['st'] = station;
    }

    final rows = await ctx.db.queryMaps(
      '''
      SELECT oi.*, o.order_number, o.order_type, o.order_source, o.guest_count,
             dt.table_number,
             EXTRACT(EPOCH FROM (NOW() - oi.sent_to_kitchen_at))::INTEGER AS wait_seconds
      FROM order_items oi
      JOIN orders o ON o.id = oi.order_id
      LEFT JOIN dining_tables dt ON dt.id = o.table_id
      WHERE ${where.join(' AND ')}
      ORDER BY oi.sent_to_kitchen_at ASC, oi.id ASC
      ''',
      params: params,
    );
    return jsonOk({'tickets': rows});
  });

  r.patch('/api/kitchen/items/<id>/status', (Request req, String id) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.kitchenUpdateStatus);
    final b = await readJsonBody(req);
    final status = b['kitchen_status'] as String? ?? 'preparing';
    if (!['new', 'preparing', 'ready', 'served'].contains(status)) {
      throw const ApiException(400, 'Invalid kitchen status.');
    }
    final updated = await ctx.db.queryOne(
      'UPDATE order_items SET kitchen_status = @st, kitchen_updated_at = NOW() WHERE id = @id RETURNING *',
      params: {'st': status, 'id': int.parse(id)},
    );
    if (updated == null) throw const ApiException(404, 'Order item not found');
    ctx.hub.broadcast('kitchen.status_changed', updated);
    return jsonOk({'item': updated});
  });

  // ==================== TABLES, RESERVATIONS & WAITLIST ====================
  r.get('/api/tables', (Request req) async {
    authenticate(req, ctx.security);
    final rows = await ctx.db.queryMaps('''
      SELECT dt.*, o.order_number, o.total_paisa, o.guest_count, o.status AS order_status
      FROM dining_tables dt
      LEFT JOIN orders o ON o.id = dt.current_order_id
      ORDER BY dt.floor_area, dt.table_number
    ''');
    return jsonOk({'tables': rows});
  });

  r.post('/api/tables', (Request req) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.tablesOperate);
    final b = await readJsonBody(req);
    final branchId = asInt(b['branch_id'], user.branchId ?? 1);
    final tableNumber = (b['table_number'] ?? '').toString().trim();
    final floorArea = (b['floor_area'] ?? 'Main Hall').toString().trim();
    final capacity = asInt(b['capacity'], 4);
    if (tableNumber.isEmpty) {
      throw const ApiException(400, 'Table name/number is required.');
    }
    if (capacity < 1 || capacity > 50) {
      throw const ApiException(400, 'Capacity must be between 1 and 50.');
    }
    final dup = await ctx.db.queryOne(
      'SELECT id FROM dining_tables WHERE branch_id = @bid AND LOWER(table_number) = LOWER(@num)',
      params: {'bid': branchId, 'num': tableNumber},
    );
    if (dup != null) {
      throw ApiException(409, 'Table "$tableNumber" already exists in this branch.');
    }
    final created = await ctx.db.queryOne(
      '''
      INSERT INTO dining_tables (branch_id, table_number, floor_area, capacity)
      VALUES (@bid, @num, @area, @cap)
      RETURNING *
      ''',
      params: {
        'bid': branchId,
        'num': tableNumber,
        'area': floorArea.isEmpty ? 'Main Hall' : floorArea,
        'cap': capacity,
      },
    );
    ctx.hub.broadcast('tables.updated', {'table_id': created?['id']});
    return jsonOk({'table': created}, statusCode: 201);
  });

  r.put('/api/tables/<id>', (Request req, String id) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.tablesOperate);
    final tid = int.parse(id);
    final b = await readJsonBody(req);
    final existing = await ctx.db.queryOne('SELECT * FROM dining_tables WHERE id = @id', params: {'id': tid});
    if (existing == null) throw const ApiException(404, 'Table not found.');
    final tableNumber = (b['table_number'] ?? existing['table_number']).toString().trim();
    final floorArea = (b['floor_area'] ?? existing['floor_area']).toString().trim();
    final capacity = asInt(b['capacity'], asInt(existing['capacity'], 4));
    if (tableNumber.isEmpty) {
      throw const ApiException(400, 'Table name/number is required.');
    }
    if (capacity < 1 || capacity > 50) {
      throw const ApiException(400, 'Capacity must be between 1 and 50.');
    }
    final updated = await ctx.db.queryOne(
      '''
      UPDATE dining_tables
      SET table_number = @num,
          floor_area = @area,
          capacity = @cap
      WHERE id = @id
      RETURNING *
      ''',
      params: {
        'id': tid,
        'num': tableNumber,
        'area': floorArea.isEmpty ? 'Main Hall' : floorArea,
        'cap': capacity,
      },
    );
    ctx.hub.broadcast('tables.updated', {'table_id': tid});
    return jsonOk({'table': updated});
  });

  r.delete('/api/tables/<id>', (Request req, String id) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.tablesOperate);
    final tid = int.parse(id);
    final t = await ctx.db.queryOne('SELECT * FROM dining_tables WHERE id = @id', params: {'id': tid});
    if (t == null) throw const ApiException(404, 'Table not found.');
    if (t['current_order_id'] != null || t['status'] == 'occupied') {
      throw const ApiException(400, 'Clear or pay the open order on this table before deleting it.');
    }
    if (t['status'] == 'joined') {
      throw const ApiException(400, 'Separate this joined table before deleting it.');
    }
    await ctx.db.runTx((tx) async {
      await ctx.db.execute(
        "UPDATE dining_tables SET status = 'available', joined_with_table_id = NULL WHERE joined_with_table_id = @id",
        params: {'id': tid},
        session: tx,
      );
      await ctx.db.execute('UPDATE reservations SET table_id = NULL WHERE table_id = @id',
          params: {'id': tid}, session: tx);
      await ctx.db.execute('UPDATE waitlist_entries SET seated_table_id = NULL WHERE seated_table_id = @id',
          params: {'id': tid}, session: tx);
      await ctx.db.execute('UPDATE orders SET table_id = NULL WHERE table_id = @id',
          params: {'id': tid}, session: tx);
      await ctx.db.execute('DELETE FROM dining_tables WHERE id = @id', params: {'id': tid}, session: tx);
    });
    ctx.hub.broadcast('tables.updated', {'deleted_table_id': tid});
    return jsonOk({'ok': true});
  });

  r.post('/api/tables/<id>/move-order', (Request req, String id) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.tablesOperate);
    final b = await readJsonBody(req);
    final fromTableId = int.parse(id);
    final toTableId = asInt(b['to_table_id']);
    await ctx.db.runTx((tx) async {
      final fromT = await ctx.db.queryOne('SELECT * FROM dining_tables WHERE id = @id FOR UPDATE',
          params: {'id': fromTableId}, session: tx);
      if (fromT == null || fromT['current_order_id'] == null) {
        throw const ApiException(400, 'Source table has no active order.');
      }
      final orderId = asInt(fromT['current_order_id']);
      await ctx.db.execute("UPDATE dining_tables SET status = 'available', current_order_id = NULL WHERE id = @id",
          params: {'id': fromTableId}, session: tx);
      await ctx.db.execute("UPDATE dining_tables SET status = 'occupied', current_order_id = @oid WHERE id = @id",
          params: {'oid': orderId, 'id': toTableId}, session: tx);
      await ctx.db.execute('UPDATE orders SET table_id = @tid WHERE id = @oid',
          params: {'tid': toTableId, 'oid': orderId}, session: tx);
    });
    ctx.hub.broadcast('tables.updated', {'from_table_id': fromTableId, 'to_table_id': toTableId});
    return jsonOk({'ok': true});
  });

  r.post('/api/tables/join', (Request req) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.tablesOperate);
    final b = await readJsonBody(req);
    final primaryId = asInt(b['primary_table_id']);
    final secondaryIds = (b['secondary_table_ids'] as List<dynamic>? ?? []).map((e) => asInt(e)).toList();
    for (final sid in secondaryIds) {
      await ctx.db.execute(
        "UPDATE dining_tables SET status = 'joined', joined_with_table_id = @pid WHERE id = @sid",
        params: {'pid': primaryId, 'sid': sid},
      );
    }
    ctx.hub.broadcast('tables.updated', {'primary_table_id': primaryId, 'joined': secondaryIds});
    return jsonOk({'ok': true});
  });

  r.post('/api/tables/<id>/unjoin', (Request req, String id) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.tablesOperate);
    final tid = int.parse(id);
    await ctx.db.execute(
      "UPDATE dining_tables SET status = 'available', joined_with_table_id = NULL WHERE id = @id OR joined_with_table_id = @id",
      params: {'id': tid},
    );
    ctx.hub.broadcast('tables.updated', {'unjoined_table_id': tid});
    return jsonOk({'ok': true});
  });

  r.get('/api/reservations', (Request req) async {
    authenticate(req, ctx.security);
    final rows = await ctx.db.queryMaps('''
      SELECT r.*, dt.table_number
      FROM reservations r
      LEFT JOIN dining_tables dt ON dt.id = r.table_id
      ORDER BY r.reserved_for ASC
    ''');
    return jsonOk({'reservations': rows});
  });

  r.post('/api/reservations', (Request req) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.reservationsManage);
    final b = await readJsonBody(req);
    final row = await ctx.db.queryOne(
      '''
      INSERT INTO reservations (branch_id, table_id, customer_name, customer_phone, party_size, reserved_for, notes, created_by_user_id)
      VALUES (@bid, @tid, @name, @phone, @ps, CAST(@rf AS TIMESTAMPTZ), @notes, @uid)
      RETURNING *
      ''',
      params: {
        'bid': asInt(b['branch_id'], user.branchId ?? 1),
        'tid': b['table_id'] == null ? null : asInt(b['table_id']),
        'name': b['customer_name'],
        'phone': b['customer_phone'] ?? '',
        'ps': asInt(b['party_size'], 2),
        'rf': b['reserved_for'],
        'notes': b['notes'] ?? '',
        'uid': user.id,
      },
    );
    if (b['table_id'] != null) {
      await ctx.db.execute(
        "UPDATE dining_tables SET status = 'reserved' WHERE id = @tid AND status = 'available'",
        params: {'tid': asInt(b['table_id'])},
      );
    }
    ctx.hub.broadcast('tables.updated', {'reservation_id': row?['id'], 'table_id': b['table_id']});
    return jsonOk({'reservation': row}, statusCode: 201);
  });

  r.post('/api/reservations/<id>/seat', (Request req, String id) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.reservationsManage);
    final b = await readJsonBody(req);
    final rid = int.parse(id);
    final res = await ctx.db.queryOne('SELECT * FROM reservations WHERE id = @id', params: {'id': rid});
    if (res == null) throw const ApiException(404, 'Reservation not found');
    final tableId = b['table_id'] != null ? asInt(b['table_id']) : (res['table_id'] == null ? null : asInt(res['table_id']));
    if (tableId == null) throw const ApiException(400, 'Select a table to seat the reservation.');

    final updated = await ctx.db.queryOne(
      "UPDATE reservations SET status = 'seated', table_id = @tid WHERE id = @id RETURNING *",
      params: {'tid': tableId, 'id': rid},
    );
    await ctx.db.execute("UPDATE dining_tables SET status = 'occupied' WHERE id = @tid",
        params: {'tid': tableId});
    ctx.hub.broadcast('tables.updated', {'table_id': tableId, 'reservation_id': rid});
    return jsonOk({'reservation': updated});
  });

  r.get('/api/waitlist', (Request req) async {
    authenticate(req, ctx.security);
    final rows = await ctx.db.queryMaps('SELECT * FROM waitlist_entries ORDER BY created_at ASC');
    return jsonOk({'waitlist': rows});
  });

  r.post('/api/waitlist', (Request req) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.reservationsManage);
    final b = await readJsonBody(req);
    final row = await ctx.db.queryOne(
      '''
      INSERT INTO waitlist_entries (branch_id, customer_name, customer_phone, party_size, notes)
      VALUES (@bid, @name, @phone, @ps, @notes) RETURNING *
      ''',
      params: {
        'bid': asInt(b['branch_id'], user.branchId ?? 1),
        'name': b['customer_name'],
        'phone': b['customer_phone'] ?? '',
        'ps': asInt(b['party_size'], 2),
        'notes': b['notes'] ?? '',
      },
    );
    ctx.hub.broadcast('tables.updated', {'waitlist_id': row?['id']});
    return jsonOk({'entry': row}, statusCode: 201);
  });

  r.post('/api/waitlist/<id>/seat', (Request req, String id) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.reservationsManage);
    final b = await readJsonBody(req);
    final tableId = asInt(b['table_id']);
    final updated = await ctx.db.queryOne(
      "UPDATE waitlist_entries SET status = 'seated', seated_table_id = @tid, seated_at = NOW() WHERE id = @id RETURNING *",
      params: {'tid': tableId, 'id': int.parse(id)},
    );
    await ctx.db.execute("UPDATE dining_tables SET status = 'occupied' WHERE id = @tid",
        params: {'tid': tableId});
    ctx.hub.broadcast('tables.updated', {'waitlist_id': int.parse(id), 'table_id': tableId});
    return jsonOk({'entry': updated});
  });

  // ==================== INVENTORY & RECIPES ====================
  r.get('/api/inventory/overview', (Request req) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.inventoryView);
    final bid = req.url.queryParameters['branch_id'];
    final data = await ctx.inventory.getStockOverview(branchId: bid == null ? null : int.parse(bid));
    return jsonOk(data);
  });

  r.get('/api/ingredients', (Request req) async {
    authenticate(req, ctx.security);
    final rows = await ctx.db.queryMaps('SELECT * FROM ingredients ORDER BY name');
    return jsonOk({'ingredients': rows});
  });

  r.post('/api/ingredients', (Request req) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.inventoryAdjust);
    final b = await readJsonBody(req);
    final unit = UnitConverter.parse(b['display_unit'] as String? ?? 'g');
    final baseUnit = UnitConverter.baseUnitFor(unit.canonicalCode);
    final reorderEntered = asDouble(b['reorder_level']);
    final reorderBase = UnitConverter.convert(reorderEntered, unit.canonicalCode, baseUnit);
    final row = await ctx.db.queryOne(
      '''
      INSERT INTO ingredients (business_id, sku, name, base_unit, display_unit, reorder_level_base, avg_cost_per_base_paisa)
      VALUES (@bid, @sku, @name, @bu, @du, @rl, @cost) RETURNING *
      ''',
      params: {
        'bid': user.businessId,
        'sku': (b['sku'] as String).trim().toUpperCase(),
        'name': (b['name'] as String).trim(),
        'bu': baseUnit,
        'du': unit.canonicalCode,
        'rl': reorderBase,
        'cost': asDouble(b['avg_cost_per_base_paisa']),
      },
    );
    ctx.hub.broadcast('inventory.updated', {'ingredient_id': row?['id']});
    return jsonOk({'ingredient': row}, statusCode: 201);
  });

  r.put('/api/ingredients/<id>', (Request req, String id) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.inventoryAdjust);
    final iid = int.parse(id);
    final b = await readJsonBody(req);
    final existing = await ctx.db.queryOne('SELECT * FROM ingredients WHERE id = @id', params: {'id': iid});
    if (existing == null) throw const ApiException(404, 'Ingredient not found.');
    final displayUnit = b['display_unit'] != null
        ? UnitConverter.parse(b['display_unit'].toString()).canonicalCode
        : existing['display_unit'] as String;
    final baseUnit = existing['base_unit'] as String;
    final reorderBase = b.containsKey('reorder_level')
        ? UnitConverter.convert(asDouble(b['reorder_level']), displayUnit, baseUnit)
        : asDouble(existing['reorder_level_base']);
    final updated = await ctx.db.queryOne(
      '''
      UPDATE ingredients
      SET sku = COALESCE(@sku, sku),
          name = COALESCE(@name, name),
          display_unit = @du,
          reorder_level_base = @rl,
          avg_cost_per_base_paisa = COALESCE(@cost, avg_cost_per_base_paisa)
      WHERE id = @id RETURNING *
      ''',
      params: {
        'id': iid,
        'sku': b['sku'] == null ? null : b['sku'].toString().trim().toUpperCase(),
        'name': b['name'] == null ? null : b['name'].toString().trim(),
        'du': displayUnit,
        'rl': reorderBase,
        'cost': b['avg_cost_per_base_paisa'],
      },
    );
    ctx.hub.broadcast('inventory.updated', {'ingredient_id': iid});
    return jsonOk({'ingredient': updated});
  });

  r.delete('/api/ingredients/<id>', (Request req, String id) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.inventoryAdjust);
    final iid = int.parse(id);
    final refs = await ctx.db.queryOne(
      '''
      SELECT
        (SELECT COUNT(*)::INT FROM recipe_ingredients WHERE ingredient_id = @id) +
        (SELECT COUNT(*)::INT FROM stock_movements WHERE ingredient_id = @id) +
        (SELECT COUNT(*)::INT FROM supplier_invoice_lines WHERE ingredient_id = @id) AS cnt
      ''',
      params: {'id': iid},
    );
    if (asInt(refs?['cnt']) > 0) {
      throw const ApiException(400, 'This ingredient is used in recipes, stock history, or invoices and cannot be deleted.');
    }
    await ctx.db.execute('DELETE FROM stock_balances WHERE ingredient_id = @id', params: {'id': iid});
    final res = await ctx.db.execute('DELETE FROM ingredients WHERE id = @id', params: {'id': iid});
    if (res.affectedRows == 0) throw const ApiException(404, 'Ingredient not found.');
    ctx.hub.broadcast('inventory.updated', {'deleted_ingredient_id': iid});
    return jsonOk({'ok': true});
  });

  r.get('/api/storage-locations', (Request req) async {
    authenticate(req, ctx.security);
    final rows = await ctx.db.queryMaps('SELECT * FROM storage_locations ORDER BY branch_id, id');
    return jsonOk({'storage_locations': rows});
  });

  r.post('/api/storage-locations', (Request req) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.inventoryAdjust);
    final b = await readJsonBody(req);
    final bid = asInt(b['branch_id'], user.branchId ?? 1);
    final code = (b['code'] ?? '').toString().trim().toUpperCase();
    final name = (b['name'] ?? '').toString().trim();
    if (code.isEmpty || name.isEmpty) throw const ApiException(400, 'Code and name are required.');
    final row = await ctx.db.queryOne(
      '''
      INSERT INTO storage_locations (branch_id, code, name, is_default)
      VALUES (@bid, @code, @name, @def) RETURNING *
      ''',
      params: {'bid': bid, 'code': code, 'name': name, 'def': b['is_default'] == true},
    );
    ctx.hub.broadcast('inventory.updated', {'storage_location_id': row?['id']});
    return jsonOk({'storage_location': row}, statusCode: 201);
  });

  r.delete('/api/storage-locations/<id>', (Request req, String id) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.inventoryAdjust);
    final slid = int.parse(id);
    final refs = await ctx.db.queryOne(
      'SELECT COUNT(*)::INT AS cnt FROM stock_movements WHERE storage_location_id = @id',
      params: {'id': slid},
    );
    if (asInt(refs?['cnt']) > 0) {
      throw const ApiException(400, 'This storage location has stock history and cannot be deleted.');
    }
    await ctx.db.execute('DELETE FROM stock_balances WHERE storage_location_id = @id', params: {'id': slid});
    final res = await ctx.db.execute('DELETE FROM storage_locations WHERE id = @id', params: {'id': slid});
    if (res.affectedRows == 0) throw const ApiException(404, 'Storage location not found.');
    ctx.hub.broadcast('inventory.updated', {'deleted_storage_location_id': slid});
    return jsonOk({'ok': true});
  });

  r.get('/api/stock-movements', (Request req) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.inventoryView);
    final rows = await ctx.db.queryMaps('''
      SELECT sm.*, i.sku AS ingredient_sku, i.name AS ingredient_name, i.base_unit,
             sl.name AS storage_location_name, u.full_name AS actor_name
      FROM stock_movements sm
      JOIN ingredients i ON i.id = sm.ingredient_id
      JOIN storage_locations sl ON sl.id = sm.storage_location_id
      LEFT JOIN users u ON u.id = sm.actor_user_id
      ORDER BY sm.created_at DESC LIMIT 150
    ''');
    return jsonOk({'movements': rows});
  });

  r.post('/api/inventory/movement', (Request req) async {
    final user = authenticate(req, ctx.security);
    final b = await readJsonBody(req);
    final bid = asInt(b['branch_id'], user.branchId ?? 1);
    final slId = b['storage_location_id'] != null
        ? asInt(b['storage_location_id'])
        : await ctx.inventory.getDefaultStorageLocationId(bid);
    final mv = await ctx.inventory.recordOperationalMovement(
      branchId: bid,
      storageLocationId: slId,
      ingredientId: asInt(b['ingredient_id']),
      movementType: b['movement_type'] as String? ?? 'adjustment',
      quantity: asDouble(b['quantity']),
      unit: b['unit'] as String? ?? 'g',
      isInbound: b['is_inbound'] == true,
      department: b['department'] as String? ?? '',
      notes: b['notes'] as String? ?? '',
      wasteSource: b['waste_source'] as String? ?? '',
      supplierId: b['supplier_id'] == null ? null : asInt(b['supplier_id']),
      rawQuantity: b['raw_quantity'] == null ? null : asDouble(b['raw_quantity']),
      readyQuantity: b['ready_quantity'] == null ? null : asDouble(b['ready_quantity']),
      actor: user,
    );
    ctx.hub.broadcast('inventory.updated', {'ingredient_id': asInt(b['ingredient_id'])});
    return jsonOk({'movement': mv}, statusCode: 201);
  });

  r.post('/api/inventory/transfer', (Request req) async {
    final user = authenticate(req, ctx.security);
    final b = await readJsonBody(req);
    final res = await ctx.inventory.transferStock(
      fromBranchId: asInt(b['from_branch_id'], user.branchId ?? 1),
      fromLocationId: asInt(b['from_location_id']),
      toBranchId: asInt(b['to_branch_id'], user.branchId ?? 1),
      toLocationId: asInt(b['to_location_id']),
      ingredientId: asInt(b['ingredient_id']),
      quantity: asDouble(b['quantity']),
      unit: b['unit'] as String? ?? 'g',
      notes: b['notes'] as String? ?? '',
      actor: user,
    );
    ctx.hub.broadcast('inventory.updated', {'ingredient_id': asInt(b['ingredient_id']), 'transfer': true});
    return jsonOk(res, statusCode: 201);
  });

  r.get('/api/recipes', (Request req) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.inventoryView);
    final recipes = await ctx.db.queryMaps('''
      SELECT r.*, mi.sku AS menu_item_sku, mi.name AS menu_item_name, mv.name AS variant_name
      FROM recipes r
      JOIN menu_items mi ON mi.id = r.menu_item_id
      LEFT JOIN menu_variants mv ON mv.id = r.variant_id
      ORDER BY mi.name, mv.name NULLS FIRST
    ''');
    final ings = await ctx.db.queryMaps('''
      SELECT ri.*, i.sku AS ingredient_sku, i.name AS ingredient_name, i.base_unit, i.avg_cost_per_base_paisa
      FROM recipe_ingredients ri
      JOIN ingredients i ON i.id = ri.ingredient_id
      ORDER BY ri.id
    ''');
    final byRecipe = <int, List<Map<String, dynamic>>>{};
    for (final i in ings) {
      byRecipe.putIfAbsent(asInt(i['recipe_id']), () => []).add(i);
    }
    return jsonOk({
      'recipes': recipes.map((rec) {
        final list = byRecipe[asInt(rec['id'])] ?? [];
        final costPaisa = list.fold<int>(
          0,
          (s, e) => s + (asDouble(e['quantity_base']) * asDouble(e['avg_cost_per_base_paisa'])).round(),
        );
        return {...rec, 'ingredients': list, 'estimated_cost_paisa': costPaisa};
      }).toList(),
    });
  });

  r.post('/api/recipes', (Request req) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.recipeManage);
    final b = await readJsonBody(req);
    final saved = await ctx.inventory.saveRecipe(
      menuItemId: asInt(b['menu_item_id']),
      variantId: b['variant_id'] == null ? null : asInt(b['variant_id']),
      ingredients: (b['ingredients'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>(),
      notes: b['notes'] as String? ?? '',
    );
    ctx.hub.broadcast('inventory.updated', {'recipe_id': saved['id']});
    return jsonOk({'recipe': saved}, statusCode: 201);
  });

  r.delete('/api/recipes/<id>', (Request req, String id) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.recipeManage);
    final rid = int.parse(id);
    final res = await ctx.db.execute('DELETE FROM recipes WHERE id = @id', params: {'id': rid});
    if (res.affectedRows == 0) throw const ApiException(404, 'Recipe not found.');
    ctx.hub.broadcast('inventory.updated', {'deleted_recipe_id': rid});
    return jsonOk({'ok': true});
  });

  // Excel Templates & Imports
  r.get('/api/templates/<type>', (Request req, String type) async {
    final bytes = ctx.excel.generateTemplate(type);
    return Response.ok(
      bytes,
      headers: {
        'content-type': 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
        'content-disposition': 'attachment; filename="viola_cafe_${type}_template.xlsx"',
      },
    );
  });

  r.post('/api/recipes/import/preview', (Request req) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.recipeManage);
    final bytes = await _extractExcelBytes(req);
    final preview = await ctx.excel.previewRecipesExcel(bytes);
    return jsonOk(preview);
  });

  r.post('/api/recipes/import/commit', (Request req) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.recipeManage);
    final bytes = await _extractExcelBytes(req);
    final res = await ctx.excel.commitRecipesExcel(bytes: bytes, actor: user);
    ctx.hub.broadcast('inventory.updated', {'recipes_imported': true});
    return jsonOk(res, statusCode: 201);
  });

  // ==================== SUPPLIERS, PURCHASES & LEDGER ====================
  r.get('/api/suppliers', (Request req) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.suppliersView);
    final rows = await ctx.db.queryMaps('''
      SELECT s.*,
             s.opening_balance_paisa + COALESCE(SUM(si.total_paisa - si.paid_paisa), 0) AS balance_owed_paisa,
             COUNT(si.id) AS invoice_count
      FROM suppliers s
      LEFT JOIN supplier_invoices si ON si.supplier_id = s.id AND si.status IN ('posted', 'partially_paid', 'paid')
      GROUP BY s.id
      ORDER BY s.name
    ''');
    return jsonOk({'suppliers': rows});
  });

  r.post('/api/suppliers', (Request req) async {
    final user = authenticate(req, ctx.security);
    final b = await readJsonBody(req);
    final s = await ctx.suppliers.createSupplier(
      businessId: user.businessId,
      code: b['code'] as String,
      name: b['name'] as String,
      contactPerson: b['contact_person'] as String? ?? '',
      phone: b['phone'] as String? ?? '',
      email: b['email'] as String? ?? '',
      address: b['address'] as String? ?? '',
      ntn: b['ntn'] as String? ?? '',
      paymentTermsDays: asInt(b['payment_terms_days'], 15),
      openingBalancePaisa: asInt(b['opening_balance_paisa']),
      actor: user,
    );
    ctx.hub.broadcast('suppliers.updated', {'supplier_id': s['id']});
    return jsonOk({'supplier': s}, statusCode: 201);
  });

  r.put('/api/suppliers/<id>', (Request req, String id) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.suppliersManage);
    final sid = int.parse(id);
    final b = await readJsonBody(req);
    final updated = await ctx.db.queryOne(
      '''
      UPDATE suppliers
      SET name = COALESCE(@name, name),
          contact_person = COALESCE(@cp, contact_person),
          phone = COALESCE(@phone, phone),
          email = COALESCE(@email, email),
          address = COALESCE(@addr, address),
          ntn = COALESCE(@ntn, ntn),
          payment_terms_days = COALESCE(@terms, payment_terms_days),
          is_active = COALESCE(@act, is_active)
      WHERE id = @id RETURNING *
      ''',
      params: {
        'id': sid,
        'name': b['name'],
        'cp': b['contact_person'],
        'phone': b['phone'],
        'email': b['email'],
        'addr': b['address'],
        'ntn': b['ntn'],
        'terms': b['payment_terms_days'],
        'act': b['is_active'],
      },
    );
    if (updated == null) throw const ApiException(404, 'Supplier not found.');
    ctx.hub.broadcast('suppliers.updated', {'supplier_id': sid});
    return jsonOk({'supplier': updated});
  });

  r.delete('/api/suppliers/<id>', (Request req, String id) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.suppliersManage);
    final sid = int.parse(id);
    final refs = await ctx.db.queryOne(
      '''
      SELECT
        (SELECT COUNT(*)::INT FROM supplier_invoices WHERE supplier_id = @id) +
        (SELECT COUNT(*)::INT FROM supplier_payments WHERE supplier_id = @id) +
        (SELECT COUNT(*)::INT FROM purchase_orders WHERE supplier_id = @id) AS cnt
      ''',
      params: {'id': sid},
    );
    if (asInt(refs?['cnt']) > 0) {
      throw const ApiException(400, 'This supplier has invoices, payments, or POs and cannot be deleted.');
    }
    final res = await ctx.db.execute('DELETE FROM suppliers WHERE id = @id', params: {'id': sid});
    if (res.affectedRows == 0) throw const ApiException(404, 'Supplier not found.');
    ctx.hub.broadcast('suppliers.updated', {'deleted_supplier_id': sid});
    return jsonOk({'ok': true});
  });

  r.get('/api/suppliers/<id>/ledger', (Request req, String id) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.suppliersView);
    return jsonOk(await ctx.suppliers.getSupplierLedger(int.parse(id)));
  });

  r.get('/api/purchase-orders', (Request req) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.suppliersView);
    final rows = await ctx.db.queryMaps('''
      SELECT po.*, s.name AS supplier_name
      FROM purchase_orders po
      JOIN suppliers s ON s.id = po.supplier_id
      ORDER BY po.id DESC
    ''');
    return jsonOk({'purchase_orders': rows});
  });

  r.post('/api/purchase-orders', (Request req) async {
    final user = authenticate(req, ctx.security);
    final b = await readJsonBody(req);
    final po = await ctx.suppliers.createPurchaseOrder(
      branchId: asInt(b['branch_id'], user.branchId ?? 1),
      supplierId: asInt(b['supplier_id']),
      expectedDate: b['expected_date'] as String?,
      notes: b['notes'] as String? ?? '',
      lines: (b['lines'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>(),
      actor: user,
    );
    ctx.hub.broadcast('suppliers.updated', {'purchase_order_id': po['id']});
    return jsonOk({'purchase_order': po}, statusCode: 201);
  });

  r.get('/api/supplier-invoices', (Request req) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.suppliersView);
    final rows = await ctx.db.queryMaps('''
      SELECT si.*, s.name AS supplier_name, s.code AS supplier_code,
             (si.total_paisa - si.paid_paisa) AS balance_paisa
      FROM supplier_invoices si
      JOIN suppliers s ON s.id = si.supplier_id
      ORDER BY si.invoice_date DESC, si.id DESC
    ''');
    return jsonOk({'invoices': rows});
  });

  r.post('/api/supplier-invoices', (Request req) async {
    final user = authenticate(req, ctx.security);
    final b = await readJsonBody(req);
    final v = await ctx.suppliers.postSupplierInvoice(
      branchId: asInt(b['branch_id'], user.branchId ?? 1),
      supplierId: asInt(b['supplier_id']),
      purchaseOrderId: b['purchase_order_id'] == null ? null : asInt(b['purchase_order_id']),
      storageLocationId: b['storage_location_id'] == null ? null : asInt(b['storage_location_id']),
      invoiceNumber: b['invoice_number'] as String,
      invoiceDate: b['invoice_date'] as String? ?? PktTime.formatDate(DateTime.now()),
      dueDate: b['due_date'] as String?,
      taxPaisa: asInt(b['tax_paisa']),
      receiveStockNow: b['receive_stock_now'] == true,
      notes: b['notes'] as String? ?? '',
      lines: (b['lines'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>(),
      actor: user,
    );
    ctx.hub.broadcast('suppliers.updated', {'source': 'supplier_invoice'});
    ctx.hub.broadcast('inventory.updated', {'source': 'supplier_invoice'});
    ctx.hub.broadcast('accounting.updated', {'source': 'supplier_invoice'});
    return jsonOk({'voucher': v}, statusCode: 201);
  });

  r.get('/api/supplier-invoices/<id>/voucher', (Request req, String id) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.suppliersView);
    return jsonOk({'voucher': await ctx.suppliers.getPurchaseVoucher(int.parse(id))});
  });

  r.post('/api/supplier-invoices/<id>/receive', (Request req, String id) async {
    final user = authenticate(req, ctx.security);
    final v = await ctx.suppliers.receiveStockForInvoice(
      supplierInvoiceId: int.parse(id),
      actor: user,
    );
    ctx.hub.broadcast('suppliers.updated', {'supplier_invoice_id': int.parse(id)});
    ctx.hub.broadcast('inventory.updated', {'source': 'supplier_receive'});
    return jsonOk({'voucher': v});
  });

  r.post('/api/supplier-invoices/import/preview', (Request req) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.purchasesPost);
    final body = await readJsonBody(req);
    final bytes = base64Decode(body['file_base64'] as String);
    final colMap = (body['column_map'] as Map<String, dynamic>?)
        ?.map((k, v) => MapEntry(k, v.toString()));
    final preview = await ctx.excel.previewSupplierInvoiceExcel(
      bytes: Uint8List.fromList(bytes),
      columnMap: colMap,
      defaultSupplierId: body['default_supplier_id'] == null ? null : asInt(body['default_supplier_id']),
    );
    return jsonOk(preview);
  });

  r.post('/api/supplier-invoices/import/commit', (Request req) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.purchasesPost);
    final body = await readJsonBody(req);
    final bytes = base64Decode(body['file_base64'] as String);
    final colMap = (body['column_map'] as Map<String, dynamic>?)
        ?.map((k, v) => MapEntry(k, v.toString()));
    final res = await ctx.excel.commitSupplierInvoiceExcel(
      bytes: Uint8List.fromList(bytes),
      branchId: asInt(body['branch_id'], user.branchId ?? 1),
      storageLocationId: body['storage_location_id'] == null ? null : asInt(body['storage_location_id']),
      defaultSupplierId: body['default_supplier_id'] == null ? null : asInt(body['default_supplier_id']),
      columnMap: colMap,
      receiveStockNow: body['receive_stock_now'] == true,
      actor: user,
    );
    ctx.hub.broadcast('suppliers.updated', {'imported': true});
    ctx.hub.broadcast('inventory.updated', {'source': 'supplier_import'});
    ctx.hub.broadcast('accounting.updated', {'source': 'supplier_import'});
    return jsonOk(res, statusCode: 201);
  });

  r.post('/api/purchase-returns', (Request req) async {
    final user = authenticate(req, ctx.security);
    final b = await readJsonBody(req);
    final ret = await ctx.suppliers.recordPurchaseReturn(
      branchId: asInt(b['branch_id'], user.branchId ?? 1),
      supplierId: asInt(b['supplier_id']),
      supplierInvoiceId: b['supplier_invoice_id'] == null ? null : asInt(b['supplier_invoice_id']),
      ingredientId: asInt(b['ingredient_id']),
      quantity: asDouble(b['quantity']),
      unit: b['unit'] as String? ?? 'g',
      totalPaisa: asInt(b['total_paisa']),
      reason: b['reason'] as String? ?? 'Damaged / rejected stock',
      actor: user,
    );
    ctx.hub.broadcast('suppliers.updated', {'purchase_return': true});
    ctx.hub.broadcast('inventory.updated', {'source': 'purchase_return'});
    ctx.hub.broadcast('accounting.updated', {'source': 'purchase_return'});
    return jsonOk({'purchase_return': ret}, statusCode: 201);
  });

  r.post('/api/supplier-payments', (Request req) async {
    final user = authenticate(req, ctx.security);
    final b = await readJsonBody(req);
    final voucher = await ctx.suppliers.recordSupplierPayment(
      branchId: asInt(b['branch_id'], user.branchId ?? 1),
      supplierId: asInt(b['supplier_id']),
      paymentDate: b['payment_date'] as String? ?? PktTime.formatDate(DateTime.now()),
      paymentAccountId: asInt(b['payment_account_id']),
      paymentMethod: b['payment_method'] as String? ?? 'bank_transfer',
      referenceNo: b['reference_no'] as String? ?? '',
      notes: b['notes'] as String? ?? '',
      allocations: (b['allocations'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>(),
      idempotencyKey: b['idempotency_key'] as String?,
      actor: user,
    );
    ctx.hub.broadcast('suppliers.updated', {'payment': true});
    ctx.hub.broadcast('accounting.updated', {'source': 'supplier_payment'});
    return jsonOk({'voucher': voucher}, statusCode: 201);
  });

  r.get('/api/supplier-payments/<id>/voucher', (Request req, String id) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.suppliersView);
    return jsonOk({'voucher': await ctx.suppliers.getPaymentVoucher(int.parse(id))});
  });

  // ==================== ACCOUNTING ====================
  r.get('/api/accounting/accounts', (Request req) async {
    final user = authenticate(req, ctx.security);
    if (!user.has(Permissions.accountingView) &&
        !user.has(Permissions.supplierPay) &&
        !user.has(Permissions.accountingPost)) {
      throw const ApiException(403, 'Accounting or supplier payment permission required.');
    }
    return jsonOk({'accounts': await ctx.accounting.listAccounts()});
  });

  r.get('/api/accounting/journals', (Request req) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.accountingView);
    final entries = await ctx.db.queryMaps('SELECT * FROM journal_entries ORDER BY id DESC LIMIT 100');
    final lines = await ctx.db.queryMaps('''
      SELECT jl.*, a.code AS account_code, a.name AS account_name
      FROM journal_lines jl
      JOIN accounts a ON a.id = jl.account_id
      ORDER BY jl.id ASC
    ''');
    final byEntry = <int, List<Map<String, dynamic>>>{};
    for (final l in lines) {
      byEntry.putIfAbsent(asInt(l['journal_entry_id']), () => []).add(l);
    }
    return jsonOk({
      'journals': entries.map((e) => {...e, 'lines': byEntry[asInt(e['id'])] ?? []}).toList(),
    });
  });

  r.post('/api/accounting/journals', (Request req) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.accountingPost);
    final b = await readJsonBody(req);
    final rawLines = (b['lines'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();
    if (rawLines.length < 2) {
      throw const ApiException(400, 'A manual journal entry requires at least two lines.');
    }
    final lines = rawLines
        .map((l) => JournalLineInput(
              accountCode: l['account_code'].toString(),
              debitPaisa: asInt(l['debit_paisa']),
              creditPaisa: asInt(l['credit_paisa']),
              description: l['description']?.toString() ?? '',
            ))
        .toList();
    final entry = await ctx.accounting.postJournal(
      branchId: asInt(b['branch_id'], user.branchId ?? 1),
      voucherType: 'manual',
      voucherPrefix: 'JV',
      entryDate: b['entry_date'] as String? ?? PktTime.formatDate(DateTime.now()),
      description: b['description'] as String? ?? 'Manual journal entry',
      referenceType: 'manual',
      referenceId: '',
      lines: lines,
      createdByUserId: user.id,
    );
    ctx.hub.broadcast('accounting.updated', {'journal_id': entry['id']});
    return jsonOk({'journal': entry}, statusCode: 201);
  });

  r.post('/api/accounting/journals/<id>/reverse', (Request req, String id) async {
    final user = authenticate(req, ctx.security);
    final b = await readJsonBody(req);
    final rev = await ctx.accounting.reverseJournalEntry(
      entryId: int.parse(id),
      reason: b['reason'] as String? ?? 'Accounting correction',
      actor: user,
    );
    ctx.hub.broadcast('accounting.updated', {'reversed_journal_id': int.parse(id)});
    return jsonOk({'reversal': rev}, statusCode: 201);
  });

  r.get('/api/accounting/expenses', (Request req) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.accountingView);
    final rows = await ctx.db.queryMaps('''
      SELECT e.*, ea.name AS expense_account_name, pa.name AS payment_account_name
      FROM expenses e
      JOIN accounts ea ON ea.id = e.expense_account_id
      JOIN accounts pa ON pa.id = e.payment_account_id
      ORDER BY e.expense_date DESC, e.id DESC
    ''');
    return jsonOk({'expenses': rows});
  });

  r.post('/api/accounting/expenses', (Request req) async {
    final user = authenticate(req, ctx.security);
    final b = await readJsonBody(req);
    final exp = await ctx.accounting.recordExpense(
      branchId: asInt(b['branch_id'], user.branchId ?? 1),
      expenseDate: b['expense_date'] as String? ?? PktTime.formatDate(DateTime.now()),
      expenseAccountId: asInt(b['expense_account_id']),
      paymentAccountId: asInt(b['payment_account_id']),
      amountPaisa: asInt(b['amount_paisa']),
      payee: b['payee'] as String? ?? '',
      description: b['description'] as String? ?? '',
      actor: user,
    );
    ctx.hub.broadcast('accounting.updated', {'expense_id': exp['id']});
    return jsonOk({'expense': exp}, statusCode: 201);
  });

  r.delete('/api/accounting/expenses/<id>', (Request req, String id) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.accountingReverse);
    final eid = int.parse(id);
    final exp = await ctx.db.queryOne('SELECT * FROM expenses WHERE id = @id', params: {'id': eid});
    if (exp == null) throw const ApiException(404, 'Expense not found.');
    final jeId = exp['journal_entry_id'] == null ? null : asInt(exp['journal_entry_id']);
    if (jeId != null) {
      final je = await ctx.db.queryOne('SELECT status FROM journal_entries WHERE id = @id', params: {'id': jeId});
      if (je != null && je['status'] != 'reversed') {
        await ctx.accounting.reverseJournalEntry(
          entryId: jeId,
          reason: 'Deleted expense ${exp['voucher_number']}',
          actor: user,
        );
      }
    }
    await ctx.db.execute('DELETE FROM expenses WHERE id = @id', params: {'id': eid});
    ctx.hub.broadcast('accounting.updated', {'deleted_expense_id': eid});
    return jsonOk({'ok': true});
  });

  r.get('/api/accounting/cashbook', (Request req) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.accountingView);
    final q = req.url.queryParameters;
    return jsonOk(await ctx.accounting.getCashbook(
      fromDate: q['from_date'],
      toDate: q['to_date'],
      accountId: q['account_id'] == null ? null : int.tryParse(q['account_id']!),
      branchId: q['branch_id'] == null ? null : int.tryParse(q['branch_id']!),
    ));
  });

  r.get('/api/accounting/payables-aging', (Request req) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.accountingView);
    return jsonOk(await ctx.accounting.getPayablesAging());
  });

  r.get('/api/accounting/trial-balance', (Request req) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.accountingView);
    final q = req.url.queryParameters;
    return jsonOk(await ctx.accounting.getTrialBalance(
      asOfDate: q['as_of_date'],
      branchId: q['branch_id'] == null ? null : int.tryParse(q['branch_id']!),
    ));
  });

  r.get('/api/accounting/profit-loss', (Request req) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.accountingView);
    final q = req.url.queryParameters;
    return jsonOk(await ctx.accounting.getProfitAndLoss(
      fromDate: q['from_date'],
      toDate: q['to_date'],
      branchId: q['branch_id'] == null ? null : int.tryParse(q['branch_id']!),
    ));
  });

  // ==================== STAFF, ATTENDANCE, AUDIT & LOYALTY ====================
  r.get('/api/staff', (Request req) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.staffView);
    final rows = await ctx.db.queryMaps(
      'SELECT id, business_id, branch_id, username, email, full_name, phone, role, hourly_rate_paisa, is_active, created_at FROM users ORDER BY id',
    );
    return jsonOk({'staff': rows});
  });

  r.post('/api/staff', (Request req) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.staffManage);
    final b = await readJsonBody(req);
    final role = StaffRole.fromCode((b['role'] as String? ?? 'manager'));
    if (!role.isActiveRole) {
      throw const ApiException(400, 'Only Owner and Manager accounts can be created on this deployment.');
    }
    final row = await ctx.db.queryOne(
      '''
      INSERT INTO users (business_id, branch_id, username, email, full_name, phone, role, password_hash, approval_pin_hash, hourly_rate_paisa)
      VALUES (@bid, @brid, @usr, @email, @fn, @phone, @role, @ph, @pinh, @hr)
      RETURNING id, username, email, full_name, phone, role, is_active
      ''',
      params: {
        'bid': user.businessId,
        'brid': b['branch_id'] == null ? user.branchId : asInt(b['branch_id']),
        'usr': (b['username'] as String).trim().toLowerCase(),
        'email': (b['email'] as String? ?? '').trim().toLowerCase(),
        'fn': (b['full_name'] as String).trim(),
        'phone': b['phone'] ?? '',
        'role': role.code,
        'ph': ctx.security.hashSecret(b['password'] as String),
        'pinh': (b['approval_pin'] as String? ?? '').isNotEmpty
            ? ctx.security.hashSecret(b['approval_pin'] as String)
            : null,
        'hr': asInt(b['hourly_rate_paisa']),
      },
    );
    ctx.hub.broadcast('staff.updated', {'staff_id': row?['id']});
    return jsonOk({'staff': row}, statusCode: 201);
  });

  r.put('/api/staff/<id>', (Request req, String id) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.staffManage);
    final uid = int.parse(id);
    final b = await readJsonBody(req);
    final existing = await ctx.db.queryOne('SELECT * FROM users WHERE id = @id', params: {'id': uid});
    if (existing == null) throw const ApiException(404, 'Staff member not found.');

    final newPw = (b['password'] as String?)?.trim() ?? '';
    final newPin = (b['approval_pin'] as String?)?.trim() ?? '';
    final updated = await ctx.db.queryOne(
      '''
      UPDATE users
      SET full_name = COALESCE(@fn, full_name),
          email = COALESCE(@email, email),
          phone = COALESCE(@phone, phone),
          branch_id = COALESCE(@brid, branch_id),
          hourly_rate_paisa = COALESCE(@hr, hourly_rate_paisa),
          is_active = COALESCE(@act, is_active),
          password_hash = CASE WHEN @pw_set THEN @ph ELSE password_hash END,
          approval_pin_hash = CASE WHEN @pin_set THEN @pinh ELSE approval_pin_hash END,
          updated_at = NOW()
      WHERE id = @id
      RETURNING id, business_id, branch_id, username, email, full_name, phone, role, hourly_rate_paisa, is_active
      ''',
      params: {
        'id': uid,
        'fn': b['full_name'] == null ? null : b['full_name'].toString().trim(),
        'email': b['email'] == null ? null : b['email'].toString().trim().toLowerCase(),
        'phone': b['phone'],
        'brid': b['branch_id'],
        'hr': b['hourly_rate_paisa'],
        'act': b['is_active'],
        'pw_set': newPw.isNotEmpty,
        'ph': newPw.isNotEmpty ? ctx.security.hashSecret(newPw) : '',
        'pin_set': newPin.isNotEmpty,
        'pinh': newPin.isNotEmpty ? ctx.security.hashSecret(newPin) : '',
      },
    );
    ctx.hub.broadcast('staff.updated', {'staff_id': uid});
    return jsonOk({'staff': updated});
  });

  r.delete('/api/staff/<id>', (Request req, String id) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.staffManage);
    final uid = int.parse(id);
    if (uid == user.id) {
      throw const ApiException(400, 'You cannot deactivate or delete your own account.');
    }
    final target = await ctx.db.queryOne('SELECT role FROM users WHERE id = @id', params: {'id': uid});
    if (target == null) throw const ApiException(404, 'Staff member not found.');
    if (target['role'] == 'owner') {
      final owners = await ctx.db.queryOne("SELECT COUNT(*)::INT AS n FROM users WHERE role = 'owner' AND is_active = TRUE");
      if (asInt(owners?['n']) <= 1) {
        throw const ApiException(400, 'At least one active Owner account must remain.');
      }
    }
    await ctx.db.execute('UPDATE users SET is_active = FALSE, updated_at = NOW() WHERE id = @id',
        params: {'id': uid});
    ctx.hub.broadcast('staff.updated', {'deactivated_staff_id': uid});
    return jsonOk({'ok': true});
  });

  // ---- Access (Owner only): who can sign in, and what each Manager may do ----
  Map<String, dynamic> accessRow(Map<String, dynamic> u) {
    final role = StaffRole.fromCode(u['role'] as String);
    final au = ctx.security.userFromRow(u)!;
    return {
      'id': u['id'],
      'username': u['username'],
      'full_name': u['full_name'],
      'email': u['email'],
      'phone': u['phone'],
      'role': role.code,
      'role_label': role.label,
      'is_active': u['is_active'] == true && role.isActiveRole,
      'role_active': role.isActiveRole,
      'permissions_customized': role == StaffRole.manager && au.assignedPermissions != null,
      'permissions': au.permissions.toList()..sort(),
    };
  }

  r.get('/api/access/users', (Request req) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.accessManage);
    final rows = await ctx.db.queryMaps(
      'SELECT id, business_id, branch_id, username, email, full_name, phone, role, permissions, is_active FROM users ORDER BY (role = \'owner\') DESC, (role = \'manager\') DESC, id',
    );
    return jsonOk({
      'users': rows.map(accessRow).toList(),
      'catalog': Permissions.managerAssignable.map((g) => g.toJson()).toList(),
      'always_on': Permissions.alwaysOn.toList()..sort(),
    });
  });

  r.put('/api/access/users/<id>', (Request req, String id) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.accessManage);
    final uid = int.parse(id);
    final b = await readJsonBody(req);
    final target = await ctx.db.queryOne('SELECT * FROM users WHERE id = @id', params: {'id': uid});
    if (target == null) throw const ApiException(404, 'User not found.');
    final targetRole = StaffRole.fromCode(target['role'] as String);
    if (targetRole != StaffRole.manager) {
      throw const ApiException(400, 'Only Manager accounts can be changed here. The Owner always has full access.');
    }
    List<String>? newPerms;
    var resetToDefault = false;
    if (b.containsKey('permissions')) {
      if (b['permissions'] == null) {
        resetToDefault = true;
      } else {
        final allowed = Permissions.managerAssignableKeys;
        final asked = (b['permissions'] as List<dynamic>)
            .map((e) => e.toString())
            .where((k) => !Permissions.alwaysOn.contains(k))
            .toSet()
            .toList();
        final unknown = asked.where((k) => !allowed.contains(k)).toList();
        if (unknown.isNotEmpty) {
          throw ApiException(400, 'Unknown or Owner-only permission: ${unknown.join(', ')}');
        }
        newPerms = asked;
      }
    }
    final active = b.containsKey('is_active') ? (b['is_active'] == true) : null;
    final updated = await ctx.db.queryOne(
      '''
      UPDATE users
      SET permissions = CASE WHEN @reset THEN NULL WHEN @has_perms THEN CAST(@perms AS JSONB) ELSE permissions END,
          is_active = COALESCE(@active, is_active),
          updated_at = NOW()
      WHERE id = @id
      RETURNING id, business_id, branch_id, username, email, full_name, phone, role, permissions, is_active
      ''',
      params: {
        'id': uid,
        'reset': resetToDefault,
        'has_perms': newPerms != null,
        'perms': jsonEncode(newPerms ?? <String>[]),
        'active': active,
      },
    );
    await ctx.security.logAudit(
      db: ctx.db,
      branchId: user.branchId,
      actorUserId: user.id,
      action: 'access.update',
      entityType: 'user',
      entityId: '$uid',
      reason: 'Owner changed Manager access',
      before: {'permissions': target['permissions'], 'is_active': target['is_active']},
      after: {
        'permissions': resetToDefault ? 'default' : (newPerms ?? target['permissions']),
        'is_active': updated!['is_active'],
      },
    );
    ctx.hub.broadcast('staff.updated', {'access_user_id': uid});
    ctx.hub.broadcast('settings.updated', {'type': 'access', 'user_id': uid});
    return jsonOk({'user': accessRow(updated)});
  });

  r.get('/api/audit-logs', (Request req) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.auditView);
    final rows = await ctx.db.queryMaps('''
      SELECT al.*, u1.full_name AS actor_name, u2.full_name AS approved_by_name
      FROM audit_logs al
      LEFT JOIN users u1 ON u1.id = al.actor_user_id
      LEFT JOIN users u2 ON u2.id = al.approved_by_user_id
      ORDER BY al.created_at DESC LIMIT 100
    ''');
    return jsonOk({'audit_logs': rows});
  });

  r.post('/api/attendance/clock-in', (Request req) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.attendanceSelf);
    final b = await readJsonBody(req);
    final row = await ctx.db.runTx((tx) async {
      final existing = await ctx.db.queryOne(
        "SELECT * FROM staff_attendance WHERE user_id = @uid AND status = 'clocked_in' FOR UPDATE",
        params: {'uid': user.id},
        session: tx,
      );
      if (existing != null) return existing;

      final sched = await ctx.db.queryOne(
        "SELECT start_time FROM staff_scheduled_shifts WHERE user_id = @uid AND shift_date = (NOW() AT TIME ZONE 'Asia/Karachi')::DATE ORDER BY id ASC LIMIT 1",
        params: {'uid': user.id},
        session: tx,
      );
      final schedStart = (sched?['start_time'] as String?) ?? '';
      var lateMinutes = 0;
      if (schedStart.contains(':')) {
        final parts = schedStart.split(':');
        final nowPkt = PktTime.nowPktWall();
        final diff = (nowPkt.hour * 60 + nowPkt.minute) - ((int.tryParse(parts[0]) ?? 0) * 60 + (int.tryParse(parts[1]) ?? 0));
        if (diff > 0) lateMinutes = diff;
      }

      return ctx.db.queryOne(
        '''
        INSERT INTO staff_attendance (
          branch_id, user_id, business_date, verification_method, scheduled_start_time, late_minutes, notes
        ) VALUES (
          @bid, @uid, (NOW() AT TIME ZONE 'Asia/Karachi')::DATE, @vm, @sst, @late, @notes
        ) RETURNING *
        ''',
        params: {
          'bid': asInt(b['branch_id'], user.branchId ?? 1),
          'uid': user.id,
          'vm': (b['verification_method'] as String? ?? 'pin'),
          'sst': schedStart,
          'late': lateMinutes,
          'notes': b['notes'] ?? '',
        },
        session: tx,
      );
    });
    ctx.hub.broadcast('staff.updated', {'attendance_user_id': user.id});
    return jsonOk({'attendance': row}, statusCode: 201);
  });

  r.post('/api/attendance/clock-out', (Request req) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.attendanceSelf);
    final updated = await ctx.db.runTx((tx) async {
      final open = await ctx.db.queryOne(
        "SELECT * FROM staff_attendance WHERE user_id = @uid AND status = 'clocked_in' FOR UPDATE",
        params: {'uid': user.id},
        session: tx,
      );
      if (open == null) throw const ApiException(400, 'You are not currently clocked in.');
      return ctx.db.queryOne(
        '''
        UPDATE staff_attendance
        SET clock_out_at = NOW(),
            worked_minutes = GREATEST(1, ROUND(EXTRACT(EPOCH FROM (NOW() - clock_in_at)) / 60.0)::INTEGER),
            status = 'clocked_out'
        WHERE id = @id AND status = 'clocked_in' RETURNING *
        ''',
        params: {'id': asInt(open['id'])},
        session: tx,
      );
    });
    ctx.hub.broadcast('staff.updated', {'attendance_user_id': user.id});
    return jsonOk({'attendance': updated});
  });

  r.get('/api/attendance/report', (Request req) async {
    final user = authenticate(req, ctx.security);
    final canViewAll = user.has(Permissions.attendanceReports);
    final rows = await ctx.db.queryMaps(
      '''
      SELECT sa.*, u.full_name, u.role
      FROM staff_attendance sa
      JOIN users u ON u.id = sa.user_id
      ${canViewAll ? '' : 'WHERE sa.user_id = @uid'}
      ORDER BY sa.clock_in_at DESC LIMIT 100
      ''',
      params: canViewAll ? null : {'uid': user.id},
    );
    final summary = await ctx.db.queryMaps(
      '''
      SELECT u.id AS user_id, u.full_name, u.role,
             COUNT(sa.id) AS shift_count,
             COALESCE(SUM(sa.worked_minutes), 0) AS total_minutes,
             ROUND(COALESCE(SUM(sa.worked_minutes), 0) / 60.0, 2) AS total_hours
      FROM users u
      LEFT JOIN staff_attendance sa ON sa.user_id = u.id
      ${canViewAll ? '' : 'WHERE u.id = @uid'}
      GROUP BY u.id
      ORDER BY total_minutes DESC
      ''',
      params: canViewAll ? null : {'uid': user.id},
    );
    final myOpenShiftFuture = ctx.db.queryOne(
      "SELECT * FROM staff_attendance WHERE user_id = @uid AND status = 'clocked_in' ORDER BY id DESC LIMIT 1",
      params: {'uid': user.id},
    );
    return jsonOk({'records': rows, 'summary': summary, 'my_open_shift': await myOpenShiftFuture});
  });

  r.get('/api/customers', (Request req) async {
    authenticate(req, ctx.security);
    final q = (req.url.queryParameters['q'] ?? '').trim();
    final rows = q.isEmpty
        ? await ctx.db.queryMaps('SELECT * FROM customers ORDER BY total_spent_paisa DESC, id DESC LIMIT 100')
        : await ctx.db.queryMaps(
            'SELECT * FROM customers WHERE LOWER(full_name) LIKE LOWER(@q) OR phone LIKE @q ORDER BY id DESC',
            params: {'q': '%$q%'},
          );
    return jsonOk({'customers': rows});
  });

  r.post('/api/customers', (Request req) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.customersManage);
    final b = await readJsonBody(req);
    final row = await ctx.db.queryOne(
      '''
      INSERT INTO customers (business_id, full_name, phone, email, loyalty_points, notes)
      VALUES (@bid, @fn, @phone, @email, @pts, @notes) RETURNING *
      ''',
      params: {
        'bid': user.businessId,
        'fn': b['full_name'],
        'phone': b['phone'],
        'email': b['email'] ?? '',
        'pts': asInt(b['loyalty_points']),
        'notes': b['notes'] ?? '',
      },
    );
    ctx.hub.broadcast('customers.updated', {'customer_id': row?['id']});
    return jsonOk({'customer': row}, statusCode: 201);
  });

  r.get('/api/customers/<id>', (Request req, String id) async {
    authenticate(req, ctx.security);
    final cid = int.parse(id);
    final cust = await ctx.db.queryOne('SELECT * FROM customers WHERE id = @id', params: {'id': cid});
    if (cust == null) throw const ApiException(404, 'Customer not found');
    final orders = await ctx.db.queryMaps(
      'SELECT id, order_number, invoice_number, total_paisa, loyalty_points_earned, loyalty_points_redeemed, status, created_at FROM orders WHERE customer_id = @cid ORDER BY created_at DESC LIMIT 30',
      params: {'cid': cid},
    );
    final loyaltyTx = await ctx.db.queryMaps(
      'SELECT * FROM loyalty_transactions WHERE customer_id = @cid ORDER BY created_at DESC LIMIT 50',
      params: {'cid': cid},
    );
    return jsonOk({'customer': cust, 'orders': orders, 'loyalty_transactions': loyaltyTx});
  });

  r.put('/api/customers/<id>', (Request req, String id) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.customersManage);
    final cid = int.parse(id);
    final b = await readJsonBody(req);
    final updated = await ctx.db.queryOne(
      '''
      UPDATE customers
      SET full_name = COALESCE(@fn, full_name),
          phone = COALESCE(@phone, phone),
          email = COALESCE(@email, email),
          notes = COALESCE(@notes, notes)
      WHERE id = @id RETURNING *
      ''',
      params: {
        'id': cid,
        'fn': b['full_name'] == null ? null : b['full_name'].toString().trim(),
        'phone': b['phone'] == null ? null : b['phone'].toString().trim(),
        'email': b['email'],
        'notes': b['notes'],
      },
    );
    if (updated == null) throw const ApiException(404, 'Customer not found.');
    ctx.hub.broadcast('customers.updated', {'customer_id': cid});
    return jsonOk({'customer': updated});
  });

  r.delete('/api/customers/<id>', (Request req, String id) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.customersManage);
    final cid = int.parse(id);
    await ctx.db.execute('UPDATE orders SET customer_id = NULL WHERE customer_id = @id', params: {'id': cid});
    await ctx.db.execute('DELETE FROM loyalty_transactions WHERE customer_id = @id', params: {'id': cid});
    final res = await ctx.db.execute('DELETE FROM customers WHERE id = @id', params: {'id': cid});
    if (res.affectedRows == 0) throw const ApiException(404, 'Customer not found.');
    ctx.hub.broadcast('customers.updated', {'deleted_customer_id': cid});
    return jsonOk({'ok': true});
  });

  r.post('/api/customers/<id>/loyalty', (Request req, String id) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.loyaltyManage);
    final cid = int.parse(id);
    final b = await readJsonBody(req);
    final delta = asInt(b['points_delta']);
    final reason = (b['reason'] ?? 'Manual adjustment').toString().trim();
    if (delta == 0) throw const ApiException(400, 'Points change cannot be zero.');
    final updated = await ctx.db.runTx((tx) async {
      final cust = await ctx.db.queryOne('SELECT * FROM customers WHERE id = @id FOR UPDATE',
          params: {'id': cid}, session: tx);
      if (cust == null) throw const ApiException(404, 'Customer not found.');
      final currentPts = asInt(cust['loyalty_points']);
      final nextPts = currentPts + delta;
      if (nextPts < 0) {
        throw ApiException(400, 'Customer only has $currentPts points.');
      }
      final row = await ctx.db.queryOne(
        'UPDATE customers SET loyalty_points = @pts WHERE id = @id RETURNING *',
        params: {'id': cid, 'pts': nextPts},
        session: tx,
      );
      await ctx.db.execute(
        '''
        INSERT INTO loyalty_transactions (customer_id, transaction_type, points_delta, balance_after, description, actor_user_id)
        VALUES (@cid, 'adjust', @delta, @bal, @desc, @uid)
        ''',
        params: {
          'cid': cid,
          'delta': delta,
          'bal': nextPts,
          'desc': reason.isEmpty ? 'Manual adjustment' : reason,
          'uid': user.id,
        },
        session: tx,
      );
      return row;
    });
    ctx.hub.broadcast('customers.updated', {'customer_id': cid});
    return jsonOk({'customer': updated});
  });

  r.get('/api/reports/loyalty', (Request req) async {
    authenticate(req, ctx.security);
    final repeat = await ctx.db.queryMaps(
      'SELECT * FROM customers WHERE total_visits >= 2 ORDER BY total_visits DESC, total_spent_paisa DESC',
    );
    final activity = await ctx.db.queryMaps('''
      SELECT lt.*, c.full_name AS customer_name, c.phone
      FROM loyalty_transactions lt
      JOIN customers c ON c.id = lt.customer_id
      ORDER BY lt.created_at DESC LIMIT 50
    ''');
    return jsonOk({'repeat_customers': repeat, 'recent_activity': activity});
  });

  // ==================== REPORTS & OWNER MOBILE DASHBOARD ====================
  r.get('/api/reports/owner-dashboard', (Request req) async {
    final user = authenticate(req, ctx.security);
    if (!user.has(Permissions.ownerDashboard) && !user.has(Permissions.reportsSales)) {
      throw const ApiException(403, 'Owner or manager access required for live dashboard.');
    }
    final bid = req.url.queryParameters['branch_id'];
    return jsonOk(await ctx.reports.getOwnerDashboard(branchId: bid == null ? null : int.parse(bid)));
  });

  r.get('/api/reports/overview', (Request req) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.reportsSales);
    final q = req.url.queryParameters;
    final today = PktTime.formatDate(DateTime.now());
    final from = q['from_date'] ?? today;
    final to = q['to_date'] ?? from;
    if (DateTime.parse(from).isAfter(DateTime.parse(to))) {
      throw const ApiException(400, 'The start date must be on or before the end date.');
    }
    if (DateTime.parse(to).difference(DateTime.parse(from)).inDays > 92) {
      throw const ApiException(400, 'Please choose a range of 93 days or fewer.');
    }
    return jsonOk(await ctx.reports.getOverview(
      fromDate: from,
      toDate: to,
      branchId: q['branch_id'] == null ? null : int.parse(q['branch_id']!),
      includeStock: user.has(Permissions.inventoryView),
      includeSuppliers: user.has(Permissions.suppliersView),
      includeKpra: user.has(Permissions.kpraView),
    ));
  });

  r.get('/api/reports/orders', (Request req) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.reportsSales);
    final q = req.url.queryParameters;
    final rows = await ctx.reports.listSalesOrders(
      fromDate: q['from_date'],
      toDate: q['to_date'],
      businessDate: q['business_date'],
      hour: q['hour'] == null ? null : int.parse(q['hour']!),
      menuItemId: q['menu_item_id'] == null ? null : int.parse(q['menu_item_id']!),
      paymentMethod: q['payment_method'],
      branchId: q['branch_id'] == null ? null : int.parse(q['branch_id']!),
      limit: 300,
    );
    return jsonOk({'orders': rows, 'definition': ReportService.salesDefinition});
  });

  r.get('/api/reports/sales', (Request req) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.reportsSales);
    final q = req.url.queryParameters;
    return jsonOk(await ctx.reports.getSalesReport(
      fromDate: q['from_date'],
      toDate: q['to_date'],
      branchId: q['branch_id'] == null ? null : int.parse(q['branch_id']!),
      cashierId: q['cashier_id'] == null ? null : int.parse(q['cashier_id']!),
      orderSource: q['order_source'],
      paymentMethod: q['payment_method'],
    ));
  });

  r.get('/api/reports/hourly', (Request req) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.reportsSales);
    final q = req.url.queryParameters;
    return jsonOk(await ctx.reports.getHourlySalesByDateAndHour(
      fromDate: q['from_date'],
      toDate: q['to_date'],
      branchId: q['branch_id'] == null ? null : int.parse(q['branch_id']!),
      cashierId: q['cashier_id'] == null ? null : int.parse(q['cashier_id']!),
      orderSource: q['order_source'],
    ));
  });

  r.get('/api/reports/hourly/transactions', (Request req) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.reportsSales);
    final q = req.url.queryParameters;
    final bdate = q['business_date'] ?? PktTime.formatDate(DateTime.now());
    final hr = int.parse(q['hour'] ?? '0');
    final txs = await ctx.reports.getHourlyTransactions(
      businessDate: bdate,
      hour: hr,
      branchId: q['branch_id'] == null ? null : int.parse(q['branch_id']!),
    );
    return jsonOk({'business_date': bdate, 'hour': hr, 'transactions': txs});
  });

  r.get('/api/reports/hourly/export.xlsx', (Request req) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.reportsSales);
    final q = req.url.queryParameters;
    final report = await ctx.reports.getHourlySalesByDateAndHour(
      fromDate: q['from_date'],
      toDate: q['to_date'],
      branchId: q['branch_id'] == null ? null : int.parse(q['branch_id']!),
    );
    final bytes = ctx.excel.exportHourlySalesExcel(report);
    return Response.ok(
      bytes,
      headers: {
        'content-type': 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
        'content-disposition': 'attachment; filename="viola_cafe_hourly_sales_by_date.xlsx"',
      },
    );
  });

  r.get('/api/reports/food-cost', (Request req) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.reportsInventory);
    final q = req.url.queryParameters;
    return jsonOk(await ctx.reports.getFoodCostAndWasteReport(
      fromDate: q['from_date'],
      toDate: q['to_date'],
      branchId: q['branch_id'] == null ? null : int.parse(q['branch_id']!),
    ));
  });

  // ==================== KPRA RIMS MONITORING ====================
  r.get('/api/kpra/invoices', (Request req) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.kpraView);
    final status = req.url.queryParameters['status'];
    final rows = status != null && status.isNotEmpty
        ? await ctx.db.queryMaps('SELECT * FROM kpra_invoices WHERE status = @st ORDER BY id DESC LIMIT 100',
            params: {'st': status})
        : await ctx.db.queryMaps('SELECT * FROM kpra_invoices ORDER BY id DESC LIMIT 100');
    return jsonOk({'invoices': rows});
  });

  r.post('/api/kpra/invoices/<id>/retry', (Request req, String id) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.kpraRetry);
    final updated = await ctx.kpra.submitInvoice(int.parse(id));
    ctx.hub.broadcast('kpra.updated', {'invoice_id': int.parse(id)});
    return jsonOk({'invoice': updated});
  });

  r.get('/api/kpra/credit-notes', (Request req) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.kpraView);
    final rows = await ctx.db.queryMaps('SELECT * FROM kpra_credit_notes ORDER BY id DESC LIMIT 100');
    return jsonOk({'credit_notes': rows});
  });

  r.post('/api/kpra/credit-notes/<id>/retry', (Request req, String id) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.kpraRetry);
    final updated = await ctx.kpra.submitCreditNote(int.parse(id));
    ctx.hub.broadcast('kpra.updated', {'credit_note_id': int.parse(id)});
    return jsonOk({'credit_note': updated});
  });

  r.post('/api/kpra/retry-all', (Request req) async {
    final user = authenticate(req, ctx.security);
    ctx.security.requirePermission(user, Permissions.kpraRetry);
    final res = await ctx.kpra.processPendingRetries(includeFailed: true, ignoreBackoff: true);
    ctx.hub.broadcast('kpra.updated', {'retry_all': true});
    return jsonOk(res);
  });

  final webDir = Directory('public').existsSync()
      ? 'public'
      : (Directory('backend/public').existsSync() ? 'backend/public' : null);
  final Handler? staticHandler = webDir != null
      ? createStaticHandler(webDir, defaultDocument: 'index.html')
      : null;

  Future<Response> rootHandler(Request req) async {
    final path = req.url.path;
    final isBackendRoute = path == 'health' ||
        path == 'ws' ||
        path == 'api' ||
        path.startsWith('api/') ||
        path == 'qr' ||
        path.startsWith('qr/');
    if (isBackendRoute || staticHandler == null || (req.method != 'GET' && req.method != 'HEAD')) {
      return r.call(req);
    }

    final res = await staticHandler(req);
    if (res.statusCode != 404) {
      if (path.isEmpty ||
          path == 'index.html' ||
          path == 'flutter_bootstrap.js' ||
          path == 'flutter_service_worker.js') {
        return res.change(headers: {'cache-control': 'no-cache, must-revalidate'});
      }
      return res;
    }

    if (!path.contains('.')) {
      final indexFile = File('$webDir/index.html');
      if (indexFile.existsSync()) {
        return Response.ok(
          indexFile.openRead(),
          headers: {
            'content-type': 'text/html; charset=utf-8',
            'cache-control': 'no-cache, must-revalidate',
          },
        );
      }
    }
    return res;
  }

  // Global error handling & CORS middleware
  final pipeline = const Pipeline()
      .addMiddleware(corsHeaders())
      .addMiddleware(_errorMiddleware())
      .addMiddleware(_authMiddleware(ctx))
      .addHandler(rootHandler);

  return pipeline;
}

/// Checks every signed-in request against the live `users` row, so a deactivated
/// account, a changed role, or new Manager permissions apply immediately, not at
/// the next sign-in. Public routes (login, health) have no token and pass through.
Middleware _authMiddleware(AppContext ctx) {
  return (Handler inner) {
    return (Request req) async {
      final header = req.headers['authorization'] ?? '';
      if (header.startsWith('Bearer ') && req.url.path != 'api/auth/login') {
        final tokenUser = ctx.security.verifyToken(header.substring(7).trim());
        final row = await ctx.db.queryOne(
          'SELECT id, business_id, branch_id, username, full_name, server_code, role, permissions, is_active FROM users WHERE id = @id',
          params: {'id': tokenUser.id},
        );
        if (row == null || row['is_active'] != true || !StaffRole.fromCode(row['role'] as String).isActiveRole) {
          throw const ApiException(401, 'This account is inactive. Please sign in again or ask the Owner for access.');
        }
        final current = ctx.security.userFromRow(row)!;
        return inner(req.change(context: {'authUser': current}));
      }
      return inner(req);
    };
  };
}

Middleware _errorMiddleware() {
  return (Handler inner) {
    return (Request req) async {
      try {
        return await inner(req);
      } on HijackException {
        rethrow; // WebSocket upgrades take over the socket on purpose.
      } on ApiException catch (e) {
        return jsonError(e.statusCode, e.message, details: e.details);
      } on FormatException catch (e) {
        return jsonError(400, e.message);
      } on ArgumentError catch (e) {
        return jsonError(400, e.message.toString());
      } catch (e, st) {
        stderr.writeln('Unhandled error on ${req.method} ${req.requestedUri}: $e\n$st');
        return jsonError(500, 'Internal server error: $e');
      }
    };
  };
}

Future<Uint8List> _extractExcelBytes(Request req) async {
  final ct = (req.headers['content-type'] ?? '').toLowerCase();
  if (ct.contains('application/json')) {
    final body = await readJsonBody(req);
    final b64 = body['file_base64'] as String? ?? '';
    if (b64.isEmpty) throw const ApiException(400, 'Missing file_base64 payload.');
    return Uint8List.fromList(base64Decode(b64));
  }
  final chunks = await req.read().toList();
  final builder = BytesBuilder();
  for (final c in chunks) {
    builder.add(c);
  }
  final bytes = builder.takeBytes();
  if (bytes.isEmpty) throw const ApiException(400, 'Empty Excel upload.');
  return bytes;
}

Future<Map<String, dynamic>> _loadFullMenu(Database db, int businessId, {required bool onlyActive}) async {
  final activeFilter = onlyActive ? 'AND is_active = TRUE' : '';
  final catFuture = db.queryMaps(
    'SELECT * FROM menu_categories WHERE business_id = @bid $activeFilter ORDER BY sort_order, name',
    params: {'bid': businessId},
  );
  final itemFuture = db.queryMaps(
    'SELECT * FROM menu_items WHERE business_id = @bid $activeFilter ORDER BY name',
    params: {'bid': businessId},
  );
  final varFuture = db.queryMaps('SELECT * FROM menu_variants ORDER BY id');
  final modFuture = db.queryMaps(
    'SELECT * FROM menu_modifiers WHERE business_id = @bid AND is_active = TRUE ORDER BY group_name, name',
    params: {'bid': businessId},
  );
  final itemModFuture = db.queryMaps('SELECT * FROM menu_item_modifiers');
  final promoFuture = db.queryMaps(
    'SELECT * FROM promotions WHERE business_id = @bid AND is_active = TRUE ORDER BY code',
    params: {'bid': businessId},
  );

  final categories = await catFuture;
  final items = await itemFuture;
  final variants = await varFuture;
  final modifiers = await modFuture;
  final itemMods = await itemModFuture;
  final promos = await promoFuture;

  final varByItem = <int, List<Map<String, dynamic>>>{};
  for (final v in variants) {
    varByItem.putIfAbsent(asInt(v['menu_item_id']), () => []).add(v);
  }
  final modById = {for (final m in modifiers) asInt(m['id']): m};
  final modsByItem = <int, List<Map<String, dynamic>>>{};
  for (final im in itemMods) {
    final m = modById[asInt(im['modifier_id'])];
    if (m != null) {
      modsByItem.putIfAbsent(asInt(im['menu_item_id']), () => []).add(m);
    }
  }

  return {
    'categories': categories,
    'items': items
        .map((it) => {
              ...it,
              'variants': varByItem[asInt(it['id'])] ?? [],
              'modifiers': modsByItem[asInt(it['id'])] ?? [],
            })
        .toList(),
    'modifiers': modifiers,
    'promotions': promos,
  };
}
