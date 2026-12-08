import 'dart:io';
import 'package:viola_cafe_backend/config/app_config.dart';
import 'package:viola_cafe_backend/db/database.dart';

Future<void> main(List<String> args) async {
  final config = AppConfig.fromEnv();
  final migrationsDir = args.isNotEmpty ? args.first : 'migrations';
  final db = await Database.connect(config);
  try {
    final applied = await db.runMigrations(migrationsDir);
    if (applied.isEmpty) {
      stdout.writeln('All migrations already applied.');
    } else {
      stdout.writeln('Applied migrations: ${applied.join(', ')}');
    }
  } finally {
    await db.close();
  }
}
