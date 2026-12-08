import 'dart:io';
import 'package:shelf/shelf_io.dart' as shelf_io;
import 'package:viola_cafe_backend/config/app_config.dart';
import 'package:viola_cafe_backend/db/database.dart';
import 'package:viola_cafe_backend/routes/api_router.dart';
import 'package:viola_cafe_backend/routes/app_context.dart';
import 'seed.dart';

Future<void> main(List<String> args) async {
  final config = AppConfig.fromEnv();
  final db = await Database.connect(config);

  stdout.writeln('Running PostgreSQL migrations...');
  final migrationsDir = Directory('migrations').existsSync()
      ? 'migrations'
      : (Directory('backend/migrations').existsSync() ? 'backend/migrations' : 'migrations');
  final applied = await db.runMigrations(migrationsDir);
  if (applied.isNotEmpty) {
    stdout.writeln('Applied migrations: ${applied.join(', ')}');
  }

  final ctx = AppContext.create(config, db);
  if (args.contains('--seed') || config.autoSeed) {
    final templatesDir = Directory('../templates').existsSync()
        ? '../templates'
        : (Directory('templates').existsSync() ? 'templates' : null);
    await seedDatabase(
      ctx,
      templatesDir: templatesDir,
      writeTemplates: templatesDir != null,
    );
  }

  // Start background KPRA durable retry worker
  ctx.kpra.startRetryWorker(interval: const Duration(seconds: 20));

  final handler = buildApiHandler(ctx);
  final server = await shelf_io.serve(handler, config.host, config.port);
  stdout.writeln('Viola Cafe Backend listening on http://${server.address.host}:${server.port}');
  stdout.writeln('Customer QR menu and public ordering are turned off (HTTP 410).');

  ProcessSignal.sigint.watch().listen((_) async {
    stdout.writeln('\nShutting down Viola Cafe backend...');
    ctx.kpra.stopRetryWorker();
    await server.close();
    await db.close();
    exit(0);
  });
}
