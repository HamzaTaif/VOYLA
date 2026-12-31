import 'dart:io';
import 'package:viola_cafe_backend/config/app_config.dart';
import 'package:viola_cafe_backend/db/database.dart';
import 'package:viola_cafe_backend/db/official_menu.dart';

/// Safely syncs the complete 26-category, 170-item Voila Cafe official menu
/// (with descriptions, prices, and pizza size variants) into an existing database
/// without deleting any existing orders, bills, or accounting entries.
Future<void> main(List<String> args) async {
  final config = AppConfig.fromEnv();
  final db = await Database.connect(config);
  try {
    final biz = await db.queryOne('SELECT id, name FROM businesses ORDER BY id LIMIT 1');
    if (biz == null) {
      stderr.writeln('No business found. Run `dart run bin/seed.dart` first.');
      exitCode = 1;
      return;
    }
    final bizId = asInt(biz['id']);
    final res = await db.runTx((tx) => syncOfficialVoilaMenu(db, bizId, session: tx));
    stdout.writeln(
      'Synced Voila Cafe official menu for "${biz['name']}" (business_id=$bizId): '
      '${res['categories_synced']} categories, ${res['total_items']} items '
      '(${res['items_created']} created, ${res['items_updated']} updated, ${res['variants_synced']} variants).',
    );
  } finally {
    await db.close();
  }
}
