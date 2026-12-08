import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:viola_shared/viola_shared.dart';
import 'package:web_socket_channel/web_socket_channel.dart';
import '../api/api_client.dart';
import '../offline/offline_store.dart';

class ViolaAppState extends ChangeNotifier {
  final ViolaApiClient api = ViolaApiClient();
  final OfflineTillStore offline = OfflineTillStore();

  Map<String, dynamic>? currentUser;
  List<Map<String, dynamic>> branches = [];
  List<Map<String, dynamic>> registers = [];
  int activeBranchId = 1;
  int activeRegisterId = 1;

  Map<String, dynamic>? cachedMenu;
  List<Map<String, dynamic>> pendingOfflineSales = [];
  DateTime? lastSyncedAt;
  bool isOffline = false;
  bool isSyncing = false;
  String? statusBanner;

  WebSocketChannel? _ws;
  int realtimeTick = 0;

  static const defaultServerUrl = String.fromEnvironment(
    'VIOLA_API_URL',
    defaultValue: 'http://localhost:8080',
  );

  static const _serverUrlKey = 'viola_cafe_server_url_v1';
  static const _tokenKey = 'viola_cafe_jwt_token_v1';

  bool get isAuthenticated => currentUser != null && api.token != null;

  StaffRole get role => currentUser == null
      ? StaffRole.manager
      : StaffRole.fromCode(currentUser!['role'] as String);

  bool get isOwner => currentUser != null && role == StaffRole.owner;

  /// Permissions come from the server, so a Manager whose access the Owner
  /// changed sees the new rights after the next refresh (and the API enforces them regardless).
  bool hasPerm(String permission) {
    final user = currentUser;
    if (user == null) return false;
    final list = user['permissions'];
    if (list is List) return list.contains(permission);
    return Permissions.hasPermission(role, permission);
  }

  /// Deep links between screens (for example an Overview alert opening one supplier invoice).
  /// Screens that are interested listen, check `screen`, and apply `args` once per `id`.
  final ValueNotifier<NavRequest?> navRequest = ValueNotifier<NavRequest?>(null);
  int _navSeq = 0;

  void openScreen(String screen, {String? section, Map<String, dynamic> args = const {}}) {
    navRequest.value = NavRequest(++_navSeq, screen, section, args);
  }

  Future<void> init() async {
    final prefs = await SharedPreferences.getInstance();
    api.baseUrl = prefs.getString(_serverUrlKey) ?? defaultServerUrl;
    api.token = prefs.getString(_tokenKey);
    cachedMenu = await offline.loadMenuCache();
    pendingOfflineSales = await offline.loadPendingSales();
    lastSyncedAt = await offline.loadLastSyncedAt();

    if (api.token != null && api.token!.isNotEmpty) {
      try {
        await refreshSession();
        await syncMenuAndOfflineQueue();
      } catch (_) {
        // Stay gracefully on login if token expired
        api.token = null;
      }
    }
    notifyListeners();
  }

  Future<void> setServerUrl(String url) async {
    api.baseUrl = url.trim();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_serverUrlKey, api.baseUrl);
    notifyListeners();
  }

  Future<void> login(String username, String password) async {
    final resp = await api.post('/api/auth/login', {
      'username': username.trim(),
      'password': password,
    });
    api.token = resp['token'] as String;
    currentUser = resp['user'] as Map<String, dynamic>;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_tokenKey, api.token!);
    if (resp.containsKey('branches') && resp.containsKey('registers')) {
      _applySessionMetadata(resp);
    } else {
      await refreshSession();
    }
    _connectWebSocket();
    notifyListeners();
    unawaited(syncMenuAndOfflineQueue());
  }

  Future<void> logout() async {
    _ws?.sink.close();
    _ws = null;
    api.token = null;
    currentUser = null;
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_tokenKey);
    notifyListeners();
  }

  void _applySessionMetadata(Map<String, dynamic> me) {
    currentUser = me['user'] as Map<String, dynamic>;
    branches = (me['branches'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();
    registers = (me['registers'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();
    if (branches.isNotEmpty) {
      activeBranchId = (currentUser?['branch_id'] as int?) ?? (branches.first['id'] as int);
    }
    if (registers.isNotEmpty) {
      activeRegisterId = registers.first['id'] as int;
    }
    isOffline = false;
    lastSyncedAt = DateTime.now().toUtc();
  }

  Future<void> refreshSession() async {
    final me = await api.get('/api/auth/me');
    _applySessionMetadata(me);
    notifyListeners();
  }

  Future<void> syncMenuAndOfflineQueue() async {
    if (!isAuthenticated) return;
    isSyncing = true;
    notifyListeners();
    try {
      final menu = await api.get('/api/menu');
      cachedMenu = menu;
      await offline.saveMenuCache(menu);
      isOffline = false;
      lastSyncedAt = DateTime.now().toUtc();

      // Sync any queued offline sales idempotently!
      final queue = await offline.loadPendingSales();
      var syncedCount = 0;
      for (final sale in List<Map<String, dynamic>>.from(queue)) {
        try {
          await api.post('/api/sync/offline-sale', sale);
          await offline.removeSyncedSale(sale['idempotency_key'] as String);
          syncedCount++;
        } catch (_) {
          // Keep remaining items queued until next reconnect
        }
      }
      pendingOfflineSales = await offline.loadPendingSales();
      if (syncedCount > 0) {
        statusBanner = 'Synced $syncedCount offline sale(s) to server safely.';
      }
    } catch (_) {
      isOffline = true;
    } finally {
      isSyncing = false;
      notifyListeners();
    }
  }

  Future<void> recordOfflineSale(Map<String, dynamic> salePayload) async {
    await offline.enqueueSale(salePayload);
    pendingOfflineSales = await offline.loadPendingSales();
    statusBanner = 'Saved offline (${pendingOfflineSales.length} pending sync). Will sync safely when internet returns.';
    notifyListeners();
  }

  void _connectWebSocket() {
    try {
      _ws?.sink.close();
      final wsUrl = api.normalizedBaseUrl.replaceFirst('https://', 'wss://').replaceFirst('http://', 'ws://');
      _ws = WebSocketChannel.connect(Uri.parse('$wsUrl/ws'));
      _ws!.stream.listen(
        (msg) {
          try {
            final decoded = jsonDecode(msg.toString());
            if (decoded is Map<String, dynamic>) {
              realtimeTick++;
              lastSyncedAt = DateTime.now().toUtc();
              notifyListeners();
            }
          } catch (_) {}
        },
        onError: (_) {},
      );
    } catch (_) {}
  }

  void clearBanner() {
    statusBanner = null;
    notifyListeners();
  }
}

/// A request to open [screen] (optionally a [section] inside it) with filters in [args].
class NavRequest {
  final int id;
  final String screen;
  final String? section;
  final Map<String, dynamic> args;

  const NavRequest(this.id, this.screen, this.section, this.args);
}
