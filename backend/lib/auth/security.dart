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

  /// Custom permission list the Owner assigned to this Manager (null = role default).
  final List<String>? assignedPermissions;

  const AuthUser({
    required this.id,
    required this.businessId,
    required this.branchId,
    required this.username,
    required this.fullName,
    required this.role,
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

  SecurityService({required this.jwtSecret, required this.jwtTtlHours});

  /// Salted iterated HMAC-SHA256 password/PIN hash (`v1$<salt>$<digest>`).
  String hashSecret(String secret) {
    final saltBytes = List<int>.generate(16, (_) => _rng.nextInt(256));
    final salt = base64UrlEncode(saltBytes);
    final digest = _stretch(secret, salt);
    return 'v1\$$salt\$$digest';
  }

  bool verifySecret(String secret, String? storedHash) {
    if (storedHash == null || storedHash.isEmpty) return false;
    final parts = storedHash.split('\$');
    if (parts.length != 3 || parts[0] != 'v1') return false;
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
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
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
  Future<int> requireManagerApproval({
    required Database db,
    required AuthUser actor,
    String? managerUsername,
    String? managerPin,
    Session? session,
  }) async {
    if (actor.has(Permissions.managerApprove)) {
      return actor.id;
    }
    // (A Manager whose approval right was switched off falls through to a PIN check.)
    if (managerPin == null || managerPin.trim().isEmpty) {
      throw const ApiException(
        403,
        'Manager approval required. Provide manager credentials or have a manager approve this action.',
      );
    }
    final rows = managerUsername != null && managerUsername.trim().isNotEmpty
        ? await db.queryMaps(
            "SELECT id, business_id, branch_id, username, full_name, permissions, role, approval_pin_hash, password_hash FROM users WHERE (username = @u OR email = @u) AND is_active = TRUE",
            params: {'u': managerUsername.trim()},
            session: session,
          )
        : await db.queryMaps(
            "SELECT id, business_id, branch_id, username, full_name, permissions, role, approval_pin_hash, password_hash FROM users WHERE role IN ('owner', 'manager') AND is_active = TRUE",
            session: session,
          );

    for (final r in rows) {
      final role = StaffRole.fromCode(r['role'] as String);
      if (!role.isActiveRole) continue;
      final approver = userFromRow(r);
      if (approver == null || !approver.has(Permissions.managerApprove)) continue;
      if (verifySecret(managerPin.trim(), r['approval_pin_hash'] as String?) ||
          verifySecret(managerPin.trim(), r['password_hash'] as String?)) {
        return asInt(r['id']);
      }
    }
    throw const ApiException(403, 'Invalid manager approval PIN or credentials.');
  }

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
    await db.execute(
      '''
      INSERT INTO audit_logs (
        branch_id, actor_user_id, approved_by_user_id, action,
        entity_type, entity_id, reason, before_json, after_json
      ) VALUES (
        @branch_id, @actor_user_id, @approved_by_user_id, @action,
        @entity_type, @entity_id, @reason, CAST(@before_json AS JSONB), CAST(@after_json AS JSONB)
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
        'before_json': before == null ? null : jsonEncode(before),
        'after_json': after == null ? null : jsonEncode(after),
      },
      session: session,
    );
  }

  String _b64Json(Map<String, dynamic> map) =>
      base64UrlEncode(utf8.encode(jsonEncode(map))).replaceAll('=', '');

  String _sign(String data) {
    final digest = Hmac(sha256, utf8.encode(jwtSecret)).convert(utf8.encode(data));
    return base64UrlEncode(digest.bytes).replaceAll('=', '');
  }
}
