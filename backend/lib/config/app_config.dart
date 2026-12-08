import 'dart:io';

class AppConfig {
  final String host;
  final int port;
  final String pgHost;
  final int pgPort;
  final String pgDatabase;
  final String pgUser;
  final String pgPassword;
  final bool pgSsl;
  final String jwtSecret;
  final int jwtTtlHours;
  final String kpraRouteMode;
  final String kpraUtilityUrl;
  final String kpraDirectUrl;
  final String kpraCreditNoteUrl;
  final String kpraSimulatorUrl;
  final String publicBaseUrl;
  final bool autoSeed;
  final bool kpraBuiltinSimulator;

  const AppConfig({
    required this.host,
    required this.port,
    required this.pgHost,
    required this.pgPort,
    required this.pgDatabase,
    required this.pgUser,
    required this.pgPassword,
    required this.pgSsl,
    required this.jwtSecret,
    required this.jwtTtlHours,
    required this.kpraRouteMode,
    required this.kpraUtilityUrl,
    required this.kpraDirectUrl,
    required this.kpraCreditNoteUrl,
    required this.kpraSimulatorUrl,
    required this.publicBaseUrl,
    this.autoSeed = false,
    this.kpraBuiltinSimulator = false,
  });

  factory AppConfig.fromEnv([Map<String, String>? override]) {
    final env = <String, String>{...Platform.environment};
    for (final path in const ['.env', '../.env']) {
      final dotEnvFile = File(path);
      if (!dotEnvFile.existsSync()) continue;
      for (final line in dotEnvFile.readAsLinesSync()) {
        final trimmed = line.trim();
        if (trimmed.isEmpty || trimmed.startsWith('#')) continue;
        final idx = trimmed.indexOf('=');
        if (idx > 0) {
          env.putIfAbsent(
            trimmed.substring(0, idx).trim(),
            () => trimmed.substring(idx + 1).trim(),
          );
        }
      }
    }
    if (override != null) env.addAll(override);

    var pgHost = env['PG_HOST'] ?? '127.0.0.1';
    var pgPort = int.tryParse(env['PG_PORT'] ?? '') ?? 5432;
    var pgDatabase = env['PG_DATABASE'] ?? 'viola_cafe';
    var pgUser = env['PG_USER'] ?? 'viola';
    var pgPassword = env['PG_PASSWORD'] ?? 'viola_dev_pass';
    var pgSsl = (env['PG_SSL'] ?? 'false').toLowerCase() == 'true';

    final dbUrl = env['DATABASE_URL'] ?? env['PG_CONNECTION_STRING'];
    if (dbUrl != null && dbUrl.trim().isNotEmpty) {
      final uri = Uri.parse(dbUrl.trim());
      if (uri.host.isNotEmpty) pgHost = uri.host;
      if (uri.hasPort) pgPort = uri.port;
      if (uri.pathSegments.isNotEmpty && uri.pathSegments.first.isNotEmpty) {
        pgDatabase = uri.pathSegments.first;
      }
      if (uri.userInfo.isNotEmpty) {
        final sep = uri.userInfo.indexOf(':');
        if (sep >= 0) {
          pgUser = Uri.decodeComponent(uri.userInfo.substring(0, sep));
          pgPassword = Uri.decodeComponent(uri.userInfo.substring(sep + 1));
        } else {
          pgUser = Uri.decodeComponent(uri.userInfo);
        }
      }
      final sslMode = uri.queryParameters['sslmode']?.toLowerCase();
      if (sslMode == 'require' || sslMode == 'verify-full' || sslMode == 'verify-ca') {
        pgSsl = true;
      } else if (sslMode == 'disable') {
        pgSsl = false;
      }
    }

    // Explicit test/caller overrides take precedence over DATABASE_URL
    if (override != null) {
      if (override.containsKey('PG_HOST')) pgHost = override['PG_HOST']!;
      if (override.containsKey('PG_PORT')) pgPort = int.tryParse(override['PG_PORT']!) ?? pgPort;
      if (override.containsKey('PG_DATABASE')) pgDatabase = override['PG_DATABASE']!;
      if (override.containsKey('PG_USER')) pgUser = override['PG_USER']!;
      if (override.containsKey('PG_PASSWORD')) pgPassword = override['PG_PASSWORD']!;
      if (override.containsKey('PG_SSL')) pgSsl = override['PG_SSL']!.toLowerCase() == 'true';
    }

    return AppConfig(
      host: env['HOST'] ?? '0.0.0.0',
      port: int.tryParse(env['PORT'] ?? '') ?? 8080,
      pgHost: pgHost,
      pgPort: pgPort,
      pgDatabase: pgDatabase,
      pgUser: pgUser,
      pgPassword: pgPassword,
      pgSsl: pgSsl,
      jwtSecret: env['JWT_SECRET'] ?? 'viola_cafe_dev_jwt_secret_change_in_prod_2026',
      jwtTtlHours: int.tryParse(env['JWT_TTL_HOURS'] ?? '') ?? 24,
      kpraRouteMode: env['KPRA_ROUTE_MODE'] ?? 'simulator',
      kpraUtilityUrl: env['KPRA_UTILITY_URL'] ?? 'http://localhost:3000/api/invoice',
      kpraDirectUrl: env['KPRA_DIRECT_URL'] ?? 'https://kpra.gov.pk/api/rims-integration',
      kpraCreditNoteUrl: env['KPRA_CREDIT_NOTE_URL'] ?? 'https://kpra.gov.pk/api/kpra-credit-note',
      kpraSimulatorUrl: env['KPRA_SIMULATOR_URL'] ?? 'http://127.0.0.1:8099',
      publicBaseUrl: env['PUBLIC_BASE_URL'] ?? 'http://localhost:8080',
      autoSeed: (env['AUTO_SEED'] ?? 'false').toLowerCase() == 'true',
      kpraBuiltinSimulator: (env['KPRA_BUILTIN_SIMULATOR'] ?? 'false').toLowerCase() == 'true',
    );
  }
}
