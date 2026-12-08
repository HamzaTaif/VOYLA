import 'dart:convert';
import 'package:shared_preferences/shared_preferences.dart';

/// Persists cached menu data and pending offline till sales across app restarts.
/// Ensures Windows counter tills can keep billing during internet outages and sync
/// safely without duplicate orders when connectivity returns.
class OfflineTillStore {
  static const _menuCacheKey = 'viola_cafe_offline_menu_cache_v1';
  static const _queueKey = 'viola_cafe_offline_sales_queue_v1';
  static const _lastSyncedKey = 'viola_cafe_last_synced_at_v1';

  Future<void> saveMenuCache(Map<String, dynamic> menu) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_menuCacheKey, jsonEncode(menu));
    await prefs.setString(_lastSyncedKey, DateTime.now().toUtc().toIso8601String());
  }

  Future<Map<String, dynamic>?> loadMenuCache() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_menuCacheKey);
    if (raw == null || raw.isEmpty) return null;
    return jsonDecode(raw) as Map<String, dynamic>;
  }

  Future<DateTime?> loadLastSyncedAt() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_lastSyncedKey);
    return raw == null ? null : DateTime.tryParse(raw);
  }

  Future<List<Map<String, dynamic>>> loadPendingSales() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_queueKey);
    if (raw == null || raw.isEmpty) return [];
    final list = jsonDecode(raw) as List<dynamic>;
    return list.cast<Map<String, dynamic>>();
  }

  Future<void> enqueueSale(Map<String, dynamic> salePayload) async {
    final list = await loadPendingSales();
    final ikey = salePayload['idempotency_key'];
    if (list.any((e) => e['idempotency_key'] == ikey)) return;
    list.add(salePayload);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_queueKey, jsonEncode(list));
  }

  Future<void> removeSyncedSale(String idempotencyKey) async {
    final list = await loadPendingSales();
    list.removeWhere((e) => e['idempotency_key'] == idempotencyKey);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_queueKey, jsonEncode(list));
  }
}
