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
  });

  factory AppConfig.fromEnv([Map<String, String>? override]) {
    final env = <String, String>{...Platform.environment};
    final dotEnvFile = File('.env');
    if (dotEnvFile.existsSync()) {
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

    return AppConfig(
      host: env['HOST'] ?? '0.0.0.0',
      port: int.tryParse(env['PORT'] ?? '') ?? 8080,
      pgHost: env['PG_HOST'] ?? '127.0.0.1',
      pgPort: int.tryParse(env['PG_PORT'] ?? '') ?? 5432,
      pgDatabase: env['PG_DATABASE'] ?? 'viola_cafe',
      pgUser: env['PG_USER'] ?? 'viola',
      pgPassword: env['PG_PASSWORD'] ?? 'viola_dev_pass',
      pgSsl: (env['PG_SSL'] ?? 'false').toLowerCase() == 'true',
      jwtSecret: env['JWT_SECRET'] ?? 'viola_cafe_dev_jwt_secret_change_in_prod_2026',
      jwtTtlHours: int.tryParse(env['JWT_TTL_HOURS'] ?? '') ?? 24,
      kpraRouteMode: env['KPRA_ROUTE_MODE'] ?? 'simulator',
      kpraUtilityUrl: env['KPRA_UTILITY_URL'] ?? 'http://localhost:3000/api/invoice',
      kpraDirectUrl: env['KPRA_DIRECT_URL'] ?? 'https://kpra.gov.pk/api/rims-integration',
      kpraCreditNoteUrl: env['KPRA_CREDIT_NOTE_URL'] ?? 'https://kpra.gov.pk/api/kpra-credit-note',
      kpraSimulatorUrl: env['KPRA_SIMULATOR_URL'] ?? 'http://127.0.0.1:8099',
      publicBaseUrl: env['PUBLIC_BASE_URL'] ?? 'http://localhost:8080',
    );
  }
}
