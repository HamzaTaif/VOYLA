import 'dart:io';
import 'package:postgres/postgres.dart';
import '../config/app_config.dart';

class Database {
  final Pool pool;

  Database._(this.pool);

  static Future<Database> connect(AppConfig config) async {
    final endpoint = Endpoint(
      host: config.pgHost,
      port: config.pgPort,
      database: config.pgDatabase,
      username: config.pgUser,
      password: config.pgPassword,
    );
    final pool = Pool.withEndpoints(
      [endpoint],
      settings: PoolSettings(
        maxConnectionCount: 16,
        sslMode: config.pgSsl ? SslMode.require : SslMode.disable,
      ),
    );
    // Verify connection
    await pool.execute('SELECT 1');
    return Database._(pool);
  }

  Future<void> close() => pool.close();

  Future<Result> execute(
    String sql, {
    Map<String, dynamic>? params,
    Session? session,
  }) async {
    final target = session ?? pool;
    if (params == null || params.isEmpty) {
      return target.execute(sql);
    }
    return target.execute(Sql.named(sql), parameters: params);
  }

  Future<List<Map<String, dynamic>>> queryMaps(
    String sql, {
    Map<String, dynamic>? params,
    Session? session,
  }) async {
    final result = await execute(sql, params: params, session: session);
    return result.map((row) => _normalizeRow(row.toColumnMap())).toList();
  }

  Future<Map<String, dynamic>?> queryOne(
    String sql, {
    Map<String, dynamic>? params,
    Session? session,
  }) async {
    final rows = await queryMaps(sql, params: params, session: session);
    return rows.isEmpty ? null : rows.first;
  }

  Future<T> runTx<T>(Future<T> Function(TxSession tx) fn) {
    return pool.runTx(fn);
  }

  /// Runs all SQL migration files in `migrationsDir` in lexicographical order.
  Future<List<String>> runMigrations(String migrationsDir) async {
    await execute('''
      CREATE TABLE IF NOT EXISTS schema_migrations (
        version TEXT PRIMARY KEY,
        applied_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
      )
    ''');
    final appliedRows = await queryMaps('SELECT version FROM schema_migrations');
    final applied = appliedRows.map((r) => r['version'] as String).toSet();

    final dir = Directory(migrationsDir);
    if (!dir.existsSync()) {
      throw StateError('Migrations directory not found: $migrationsDir');
    }
    final files = dir
        .listSync()
        .whereType<File>()
        .where((f) => f.path.endsWith('.sql'))
        .toList()
      ..sort((a, b) => a.path.compareTo(b.path));

    final newlyApplied = <String>[];
    for (final file in files) {
      final version = file.uri.pathSegments.last;
      if (applied.contains(version)) continue;
      final sql = file.readAsStringSync();
      await runTx((tx) async {
        // Execute statements in the migration file
        final statements = _splitSqlStatements(sql);
        for (final stmt in statements) {
          if (stmt.trim().isEmpty) continue;
          await tx.execute(stmt);
        }
        await tx.execute(
          Sql.named('INSERT INTO schema_migrations (version) VALUES (@v)'),
          parameters: {'v': version},
        );
      });
      newlyApplied.add(version);
    }
    return newlyApplied;
  }

  static List<String> _splitSqlStatements(String sql) {
    final result = <String>[];
    final buf = StringBuffer();
    var inSingleQuote = false;
    var inLineComment = false;
    for (var i = 0; i < sql.length; i++) {
      final ch = sql[i];
      final next = i + 1 < sql.length ? sql[i + 1] : '';
      if (inLineComment) {
        if (ch == '\n') {
          inLineComment = false;
          buf.write(ch);
        }
        continue;
      }
      if (!inSingleQuote && ch == '-' && next == '-') {
        inLineComment = true;
        i++;
        continue;
      }
      if (ch == "'") {
        inSingleQuote = !inSingleQuote;
        buf.write(ch);
        continue;
      }
      if (!inSingleQuote && ch == ';') {
        final s = buf.toString().trim();
        if (s.isNotEmpty) result.add(s);
        buf.clear();
        continue;
      }
      buf.write(ch);
    }
    final tail = buf.toString().trim();
    if (tail.isNotEmpty) result.add(tail);
    return result;
  }

  static Map<String, dynamic> _normalizeRow(Map<String, dynamic> row) {
    return row.map((k, v) {
      if (v is DateTime) return MapEntry(k, v.toUtc().toIso8601String());
      if (v is UndecodedBytes) return MapEntry(k, v.asString);
      return MapEntry(k, v);
    });
  }
}

/// Helper to safely convert postgres numeric/int values to `int` or `double`.
int asInt(dynamic v, [int fallback = 0]) {
  if (v == null) return fallback;
  if (v is int) return v;
  if (v is num) return v.round();
  return int.tryParse(v.toString()) ?? double.tryParse(v.toString())?.round() ?? fallback;
}

double asDouble(dynamic v, [double fallback = 0.0]) {
  if (v == null) return fallback;
  if (v is double) return v;
  if (v is num) return v.toDouble();
  return double.tryParse(v.toString()) ?? fallback;
}
