import 'dart:convert';
import 'dart:math';
import 'package:crypto/crypto.dart';
import 'package:postgres/postgres.dart';
import 'package:viola_shared/viola_shared.dart';
import '../db/database.dart';

class AuthUser {
  final int id;
  final int businessId;
  final int? branchId;
  final String username;
  final String fullName;
  final StaffRole role;
  final String serverCode;

  /// Custom permission list the Owner assigned to this Manager (null = role default).
  final List<String>? assignedPermissions;

  const AuthUser({
    required this.id,
    required this.businessId,
    required this.branchId,
    required this.username,
    required this.fullName,
    required this.role,
    this.serverCode = '',
    this.assignedPermissions,
  });

  Set<String> get permissions => Permissions.effective(role, assignedPermissions);

  bool has(String permission) => permissions.contains(permission);

  Map<String, dynamic> toJson() => {
        'id': id,
        'business_id': businessId,
        'branch_id': branchId,
        'username': username,
        'full_name': fullName,
        'role': role.code,
        'role_label': role.label,
        'server_code': serverCode,
        'permissions': permissions.toList()..sort(),
        'permissions_customized': role == StaffRole.manager && assignedPermissions != null,
      };
}

class ApiException implements Exception {
  final int statusCode;
  final String message;
  final Map<String, dynamic>? details;

  const ApiException(this.statusCode, this.message, {this.details});

  @override
  String toString() => 'ApiException($statusCode): $message';
}

class SecurityService {
  final String jwtSecret;
  final int jwtTtlHours;
  static final Random _rng = Random.secure();
  // Fixed dummy salt used to equalize password verification timing for nonexistent users.
  static const String _dummySalt = 'VmlvbGFEdW1teVNhbHQxMjM0NTY=';

  SecurityService({required this.jwtSecret, required this.jwtTtlHours});

  /// Salted iterated HMAC-SHA256 password/PIN hash (`v1$<salt>$<digest>`).
  String hashSecret(String secret) {
    final saltBytes = List<int>.generate(16, (_) => _rng.nextInt(256));
    final salt = base64UrlEncode(saltBytes);
    final digest = _stretch(secret, salt);
    return 'v1\$$salt\$$digest';
  }

  /// Constant-time secret check; always executes the stretch function even when
  /// [storedHash] is null/malformed to prevent timing side-channels.
  bool verifySecret(String secret, String? storedHash) {
    if (storedHash == null || storedHash.isEmpty) {
      _stretch(secret, _dummySalt);
      return false;
    }
    final parts = storedHash.split('\$');
    if (parts.length != 3 || parts[0] != 'v1') {
      _stretch(secret, _dummySalt);
      return false;
    }
    final expected = _stretch(secret, parts[1]);
    return _constantTimeEq(expected, parts[2]);
  }

  String _stretch(String secret, String salt) {
    List<int> bytes = utf8.encode('$salt:$secret');
    final key = utf8.encode(salt);
    for (var i = 0; i < 4000; i++) {
      bytes = Hmac(sha256, key).convert(bytes).bytes;
    }
    return base64UrlEncode(bytes);
  }

  bool _constantTimeEq(String a, String b) {
    final maxLen = a.length > b.length ? a.length : b.length;
    var diff = a.length ^ b.length;
    for (var i = 0; i < maxLen; i++) {
      final ca = i < a.length ? a.codeUnitAt(i) : 0;
      final cb = i < b.length ? b.codeUnitAt(i) : 0;
      diff |= ca ^ cb;
    }
    return diff == 0;
  }

  String issueToken(AuthUser user) {
    final header = _b64Json({'alg': 'HS256', 'typ': 'JWT'});
    final now = DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000;
    final payload = _b64Json({
      'sub': user.id,
      'bid': user.businessId,
      'brid': user.branchId,
      'usr': user.username,
      'name': user.fullName,
      'role': user.role.code,
      'iat': now,
      'exp': now + jwtTtlHours * 3600,
    });
    final sig = _sign('$header.$payload');
    return '$header.$payload.$sig';
  }

  AuthUser verifyToken(String token) {
    final parts = token.split('.');
    if (parts.length != 3) {
      throw const ApiException(401, 'Invalid authentication token');
    }
    final expectedSig = _sign('${parts[0]}.${parts[1]}');
    if (!_constantTimeEq(expectedSig, parts[2])) {
      throw const ApiException(401, 'Invalid token signature');
    }
    final decoded = jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(parts[1]))))
        as Map<String, dynamic>;
    final exp = asInt(decoded['exp']);
    final now = DateTime.now().toUtc().millisecondsSinceEpoch ~/ 1000;
    if (exp < now) {
      throw const ApiException(401, 'Session expired. Please sign in again.');
    }
    return AuthUser(
      id: asInt(decoded['sub']),
      businessId: asInt(decoded['bid']),
      branchId: decoded['brid'] == null ? null : asInt(decoded['brid']),
      username: decoded['usr'] as String,
      fullName: decoded['name'] as String,
      role: StaffRole.fromCode(decoded['role'] as String),
    );
  }

  /// Builds the current [AuthUser] from a `users` row (used by login and by the
  /// per-request check, so deactivated accounts and permission changes apply at once).
  AuthUser? userFromRow(Map<String, dynamic> row) {
    final role = StaffRole.fromCode(row['role'] as String);
    final raw = row['permissions'];
    List<String>? assigned;
    if (raw is List) {
      assigned = raw.map((e) => e.toString()).toList();
    } else if (raw is String && raw.isNotEmpty) {
      final decoded = jsonDecode(raw);
      if (decoded is List) assigned = decoded.map((e) => e.toString()).toList();
    }
    return AuthUser(
      id: asInt(row['id']),
      businessId: asInt(row['business_id']),
      branchId: row['branch_id'] == null ? null : asInt(row['branch_id']),
      username: row['username'] as String,
      fullName: row['full_name'] as String,
      role: role,
      serverCode: (row['server_code'] as String?) ?? '',
      assignedPermissions: assigned,
    );
  }

  void requirePermission(AuthUser user, String permission) {
    if (!user.has(permission)) {
      throw ApiException(
        403,
        'Permission denied: ${user.role.label} cannot perform "$permission".',
      );
    }
  }

  /// Resolves manager/owner approval either because the caller already has
  /// `manager.approve` OR by verifying `manager_username` + `manager_pin`/`manager_password`.
  /// Scoped to the actor's business_id to prevent cross-business checks and minimize timing work.
  Future<int> requireManagerApproval({
    required Database db,
    required AuthUser actor,
    String? managerUsername,
    String? managerPin,
    bool requireExplicitPin = false,
    Session? session,
  }) async {
    if (!requireExplicitPin && actor.has(Permissions.managerApprove)) {
      return actor.id;
    }
    if (managerPin == null || managerPin.trim().isEmpty) {
      throw const ApiException(
        403,
        'Manager approval PIN required. Provide manager credentials or have a manager approve this action.',
      );
    }
    final pin = managerPin.trim();
    final rows = managerUsername != null && managerUsername.trim().isNotEmpty
        ? await db.queryMaps(
            "SELECT id, business_id, branch_id, username, full_name, server_code, permissions, role, approval_pin_hash, password_hash FROM users WHERE business_id = @bid AND (username = @u OR email = @u) AND is_active = TRUE",
            params: {'bid': actor.businessId, 'u': managerUsername.trim()},
            session: session,
          )
        : await db.queryMaps(
            "SELECT id, business_id, branch_id, username, full_name, server_code, permissions, role, approval_pin_hash, password_hash FROM users WHERE business_id = @bid AND role IN ('owner', 'manager') AND is_active = TRUE",
            params: {'bid': actor.businessId},
            session: session,
          );

    for (final r in rows) {
      final role = StaffRole.fromCode(r['role'] as String);
      if (!role.isActiveRole) continue;
      final approver = userFromRow(r);
      if (approver == null || !approver.has(Permissions.managerApprove)) continue;
      final pinHash = r['approval_pin_hash'] as String?;
      final pwHash = r['password_hash'] as String?;
      if ((pinHash != null && pinHash.isNotEmpty && verifySecret(pin, pinHash)) ||
          (pwHash != null && pwHash.isNotEmpty && verifySecret(pin, pwHash))) {
        await recordLoginEvent(
          db: db,
          businessId: actor.businessId,
          branchId: actor.branchId,
          userId: asInt(r['id']),
          usernameAttempted: r['username'] as String,
          eventType: 'pin_verify_success',
          deviceInfo: 'approval_by_${actor.username}',
          session: session,
        );
        return asInt(r['id']);
      }
    }

    await recordLoginEvent(
      db: db,
      businessId: actor.businessId,
      branchId: actor.branchId,
      userId: actor.id,
      usernameAttempted: managerUsername ?? actor.username,
      eventType: 'pin_verify_failed',
      isSuspicious: true,
      suspiciousReason: 'Invalid manager approval PIN attempted by ${actor.username}',
      session: session,
    );
    throw const ApiException(403, 'Invalid manager approval PIN or credentials.');
  }

  /// Verifies the dedicated high-value bill / sensitive access PIN (falls back to Owner PIN/password).
  Future<int> verifyHighValueAccessPin({
    required Database db,
    required AuthUser actor,
    required String pin,
    String entityType = 'order',
    String entityId = '',
    int amountPaisa = 0,
    Session? session,
  }) async {
    final trimmed = pin.trim();
    if (trimmed.isEmpty) {
      throw const ApiException(403, 'High-value security PIN is required.');
    }
    final biz = await db.queryOne(
      'SELECT sensitive_access_pin_hash FROM businesses WHERE id = @bid',
      params: {'bid': actor.businessId},
      session: session,
    );
    final bizPinHash = biz?['sensitive_access_pin_hash'] as String?;
    if (bizPinHash != null && bizPinHash.isNotEmpty && verifySecret(trimmed, bizPinHash)) {
      await recordLoginEvent(
        db: db,
        businessId: actor.businessId,
        branchId: actor.branchId,
        userId: actor.id,
        usernameAttempted: actor.username,
        eventType: 'high_value_access',
        deviceInfo: '$entityType:$entityId (${Money(amountPaisa)})',
        session: session,
      );
      return actor.id;
    }
    // Fallback to Owner/Manager approval PIN
    try {
      final approverId = await requireManagerApproval(
        db: db,
        actor: actor,
        managerPin: trimmed,
        requireExplicitPin: true,
        session: session,
      );
      await recordLoginEvent(
        db: db,
        businessId: actor.businessId,
        branchId: actor.branchId,
        userId: approverId,
        usernameAttempted: actor.username,
        eventType: 'high_value_access',
        deviceInfo: '$entityType:$entityId (${Money(amountPaisa)})',
        session: session,
      );
      return approverId;
    } catch (_) {
      await recordSecurityIncident(
        db: db,
        branchId: actor.branchId,
        actorUserId: actor.id,
        actorUsername: actor.username,
        incidentType: 'high_value_bill_access',
        severity: 'high',
        title: 'Failed High-Value PIN Access Attempt',
        description: '${actor.fullName} entered an invalid PIN trying to access high-value $entityType #$entityId (${Money(amountPaisa)}).',
        entityType: entityType,
        entityId: entityId,
        amountPaisa: amountPaisa,
        session: session,
      );
      throw const ApiException(403, 'Invalid security PIN for high-value access.');
    }
  }

  /// Logs every authentication & PIN event and detects repeated logins or failed bursts.
  Future<Map<String, dynamic>> recordLoginEvent({
    required Database db,
    int? businessId,
    int? branchId,
    int? userId,
    required String usernameAttempted,
    required String eventType,
    String ipAddress = '',
    String deviceInfo = '',
    bool isSuspicious = false,
    String suspiciousReason = '',
    Session? session,
  }) async {
    var flagged = isSuspicious;
    var reason = suspiciousReason;

    if (eventType == 'login_success' && userId != null) {
      final recentRow = await db.queryOne(
        '''
        SELECT COUNT(*)::INTEGER AS cnt
        FROM user_login_logs
        WHERE user_id = @uid AND event_type = 'login_success'
          AND created_at >= NOW() - INTERVAL '1 hour'
        ''',
        params: {'uid': userId},
        session: session,
      );
      final bizRow = businessId != null
          ? await db.queryOne(
              'SELECT max_logins_per_hour_alert FROM businesses WHERE id = @bid',
              params: {'bid': businessId},
              session: session,
            )
          : null;
      final threshold = asInt(bizRow?['max_logins_per_hour_alert'], 5);
      final countLastHour = asInt(recentRow?['cnt']) + 1;
      if (countLastHour >= threshold) {
        flagged = true;
        reason = 'Repeated logins detected: $countLastHour logins within 1 hour (threshold: $threshold).';
      }
    } else if (eventType == 'login_failed') {
      final failRow = await db.queryOne(
        '''
        SELECT COUNT(*)::INTEGER AS cnt
        FROM user_login_logs
        WHERE LOWER(username_attempted) = LOWER(@u) AND event_type = 'login_failed'
          AND created_at >= NOW() - INTERVAL '15 minutes'
        ''',
        params: {'u': usernameAttempted},
        session: session,
      );
      final fails = asInt(failRow?['cnt']) + 1;
      if (fails >= 3) {
        flagged = true;
        reason = 'Failed login burst: $fails failed attempts for "$usernameAttempted" in 15 minutes.';
      }
    }

    final row = await db.queryOne(
      '''
      INSERT INTO user_login_logs (
        business_id, branch_id, user_id, username_attempted, event_type,
        ip_address, device_info, is_suspicious, suspicious_reason
      ) VALUES (
        @bid, @brid, @uid, @uname, @etype,
        @ip, @dev, @susp, @sreason
      ) RETURNING *
      ''',
      params: {
        'bid': businessId,
        'brid': branchId,
        'uid': userId,
        'uname': usernameAttempted,
        'etype': eventType,
        'ip': ipAddress,
        'dev': deviceInfo,
        'susp': flagged,
        'sreason': reason,
      },
      session: session,
    );

    if (flagged && (eventType == 'login_success' || eventType == 'login_failed')) {
      await recordSecurityIncident(
        db: db,
        branchId: branchId,
        actorUserId: userId,
        actorUsername: usernameAttempted,
        incidentType: eventType == 'login_failed' ? 'failed_login_burst' : 'repeated_login',
        severity: eventType == 'login_failed' ? 'critical' : 'high',
        title: eventType == 'login_failed'
            ? 'Repeated Failed Login Attempts ($usernameAttempted)'
            : 'Frequent Repeated Logins ($usernameAttempted)',
        description: reason,
        entityType: 'user',
        entityId: (userId ?? 0).toString(),
        metadata: {'ip_address': ipAddress, 'device_info': deviceInfo, 'event_type': eventType},
        session: session,
      );
    }

    return row ?? {};
  }

  /// Records a tamper-evident hash-chained security incident (optionally with an auto-captured PNG screenshot).
  Future<Map<String, dynamic>> recordSecurityIncident({
    required Database db,
    int? branchId,
    int? actorUserId,
    String actorUsername = '',
    required String incidentType,
    String severity = 'high',
    required String title,
    String description = '',
    String routeName = '',
    String entityType = '',
    String entityId = '',
    int amountPaisa = 0,
    Map<String, dynamic>? metadata,
    String? screenshotBase64,
    Session? session,
  }) async {
    final prev = await db.queryOne(
      'SELECT entry_hash FROM security_incidents ORDER BY id DESC LIMIT 1',
      session: session,
    );
    final prevHash = (prev?['entry_hash'] as String?) ?? 'GENESIS';
    final payloadForHash = '$prevHash|$incidentType|$severity|$actorUserId|$actorUsername|$title|$entityType|$entityId|$amountPaisa';
    final entryHash = sha256.convert(utf8.encode(payloadForHash)).toString();

    final row = await db.queryOne(
      '''
      INSERT INTO security_incidents (
        branch_id, actor_user_id, actor_username, incident_type, severity,
        title, description, route_name, entity_type, entity_id, amount_paisa,
        metadata_json, screenshot_base64, prev_hash, entry_hash
      ) VALUES (
        @bid, @uid, @uname, @itype, @sev,
        @title, @desc, @route, @etype, @eid, @amt,
        CAST(@meta AS JSONB), @shot, @phash, @ehash
      ) RETURNING *
      ''',
      params: {
        'bid': branchId,
        'uid': actorUserId,
        'uname': actorUsername,
        'itype': incidentType,
        'sev': severity,
        'title': title,
        'desc': description,
        'route': routeName,
        'etype': entityType,
        'eid': entityId,
        'amt': amountPaisa,
        'meta': jsonEncode(metadata ?? {}),
        'shot': screenshotBase64,
        'phash': prevHash,
        'ehash': entryHash,
      },
      session: session,
    );
    return row ?? {};
  }

  /// Tamper-evident hash-chained audit log writer.
  Future<void> logAudit({
    required Database db,
    int? branchId,
    int? actorUserId,
    int? approvedByUserId,
    required String action,
    required String entityType,
    required String entityId,
    String reason = '',
    Map<String, dynamic>? before,
    Map<String, dynamic>? after,
    Session? session,
  }) async {
    final prev = await db.queryOne(
      'SELECT entry_hash FROM audit_logs ORDER BY id DESC LIMIT 1',
      session: session,
    );
    final prevHash = (prev?['entry_hash'] as String?) ?? 'GENESIS';
    final beforeJson = before == null ? null : jsonEncode(before);
    final afterJson = after == null ? null : jsonEncode(after);
    final hashInput = '$prevHash|$branchId|$actorUserId|$approvedByUserId|$action|$entityType|$entityId|$reason|${beforeJson ?? ''}|${afterJson ?? ''}';
    final entryHash = sha256.convert(utf8.encode(hashInput)).toString();

    await db.execute(
      '''
      INSERT INTO audit_logs (
        branch_id, actor_user_id, approved_by_user_id, action,
        entity_type, entity_id, reason, before_json, after_json,
        prev_hash, entry_hash
      ) VALUES (
        @branch_id, @actor_user_id, @approved_by_user_id, @action,
        @entity_type, @entity_id, @reason, CAST(@before_json AS JSONB), CAST(@after_json AS JSONB),
        @prev_hash, @entry_hash
      )
      ''',
      params: {
        'branch_id': branchId,
        'actor_user_id': actorUserId,
        'approved_by_user_id': approvedByUserId,
        'action': action,
        'entity_type': entityType,
        'entity_id': entityId,
        'reason': reason,
        'before_json': beforeJson,
        'after_json': afterJson,
        'prev_hash': prevHash,
        'entry_hash': entryHash,
      },
      session: session,
    );
  }

  /// Verifies tamper-evident hash chain integrity on `security_incidents`.
  Future<Map<String, dynamic>> verifyIntegrityChain(Database db) async {
    final rows = await db.queryMaps(
      'SELECT id, incident_type, severity, actor_user_id, actor_username, title, entity_type, entity_id, amount_paisa, prev_hash, entry_hash FROM security_incidents ORDER BY id ASC',
    );
    var expectedPrev = 'GENESIS';
    var brokenIds = <int>[];
    for (final r in rows) {
      final ph = (r['prev_hash'] as String?) ?? '';
      final eh = (r['entry_hash'] as String?) ?? '';
      final expectedHash = sha256
          .convert(utf8.encode(
            '$expectedPrev|${r['incident_type']}|${r['severity']}|${r['actor_user_id']}|${r['actor_username']}|${r['title']}|${r['entity_type']}|${r['entity_id']}|${asInt(r['amount_paisa'])}',
          ))
          .toString();
      if (ph != expectedPrev || eh != expectedHash) {
        brokenIds.add(asInt(r['id']));
      }
      expectedPrev = eh.isEmpty ? expectedPrev : eh;
    }
    return {
      'checked_incidents': rows.length,
      'is_intact': brokenIds.isEmpty,
      'broken_ids': brokenIds,
    };
  }

  String _b64Json(Map<String, dynamic> map) =>
      base64UrlEncode(utf8.encode(jsonEncode(map))).replaceAll('=', '');

  String _sign(String data) {
    final digest = Hmac(sha256, utf8.encode(jwtSecret)).convert(utf8.encode(data));
    return base64UrlEncode(digest.bytes).replaceAll('=', '');
  }
}
