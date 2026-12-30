import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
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
  StreamSubscription<dynamic>? _wsSub;
  Timer? _wsReconnectTimer;
  int _wsAttempt = 0;
  bool _disposed = false;
  bool _refreshingMenu = false;
  bool _refreshingSession = false;
  int realtimeTick = 0;
  String? lastRealtimeEvent;

  static String get defaultServerUrl {
    const envUrl = String.fromEnvironment('VIOLA_API_URL');
    if (envUrl.isNotEmpty) return envUrl;
    if (kIsWeb && Uri.base.scheme.startsWith('http') && Uri.base.host.isNotEmpty) {
      if (Uri.base.host != 'localhost' && Uri.base.host != '127.0.0.1') {
        return Uri.base.origin;
      }
    }
    return 'http://localhost:8080';
  }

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
        _connectWebSocket();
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

  void setActiveBranch(int branchId) {
    if (activeBranchId == branchId) return;
    activeBranchId = branchId;
    final matchingReg = registers.where((r) => r['branch_id'] == branchId).firstOrNull;
    if (matchingReg != null) {
      activeRegisterId = matchingReg['id'] as int;
    }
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
    _closeWebSocket();
    api.token = null;
    currentUser = null;
    lastRealtimeEvent = null;
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_tokenKey);
    notifyListeners();
  }

  void _applySessionMetadata(Map<String, dynamic> me) {
    currentUser = me['user'] as Map<String, dynamic>;
    branches = (me['branches'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();
    registers = (me['registers'] as List<dynamic>? ?? []).cast<Map<String, dynamic>>();
    if (branches.isNotEmpty) {
      final hasCurrent = branches.any((b) => b['id'] == activeBranchId);
      if (!hasCurrent) {
        activeBranchId = (currentUser?['branch_id'] as int?) ?? (branches.first['id'] as int);
      }
    }
    if (registers.isNotEmpty) {
      final hasCurrentReg = registers.any((r) => r['id'] == activeRegisterId && r['branch_id'] == activeBranchId);
      if (!hasCurrentReg) {
        final branchReg = registers.where((r) => r['branch_id'] == activeBranchId).firstOrNull;
        activeRegisterId = (branchReg ?? registers.first)['id'] as int;
      }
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
      if (_ws == null) {
        _connectWebSocket();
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

  void _closeWebSocket() {
    _wsReconnectTimer?.cancel();
    _wsReconnectTimer = null;
    _wsSub?.cancel();
    _wsSub = null;
    _ws?.sink.close();
    _ws = null;
  }

  void _connectWebSocket() {
    if (_disposed || !isAuthenticated) return;
    try {
      _closeWebSocket();
      final wsUrl = api.normalizedBaseUrl.replaceFirst('https://', 'wss://').replaceFirst('http://', 'ws://');
      _ws = WebSocketChannel.connect(Uri.parse('$wsUrl/ws'));
      _wsSub = _ws!.stream.listen(
        (msg) {
          _wsAttempt = 0;
          try {
            final decoded = jsonDecode(msg.toString());
            if (decoded is Map<String, dynamic>) {
              handleRealtimeEvent(decoded['event']?.toString());
            }
          } catch (_) {}
        },
        onError: (_) => _scheduleWsReconnect(),
        onDone: _scheduleWsReconnect,
      );
    } catch (_) {
      _scheduleWsReconnect();
    }
  }

  void _scheduleWsReconnect() {
    if (_disposed || !isAuthenticated) return;
    _wsSub?.cancel();
    _wsSub = null;
    _ws = null;
    if (_wsReconnectTimer?.isActive ?? false) return;
    const delays = [2, 4, 8, 15, 30];
    final delaySec = delays[_wsAttempt.clamp(0, delays.length - 1)];
    _wsAttempt++;
    _wsReconnectTimer = Timer(Duration(seconds: delaySec), _connectWebSocket);
  }

  @visibleForTesting
  void handleRealtimeEvent(String? event) {
    if (event != null && event.isNotEmpty) {
      lastRealtimeEvent = event;
    }
    realtimeTick++;
    lastSyncedAt = DateTime.now().toUtc();
    isOffline = false;
    notifyListeners();
    if (event == 'menu.updated') {
      unawaited(_refreshMenuCacheQuiet());
    } else if (event == 'settings.updated' || event == 'staff.updated') {
      unawaited(_refreshSessionQuiet());
    }
  }

  Future<void> _refreshMenuCacheQuiet() async {
    if (_refreshingMenu || !isAuthenticated) return;
    _refreshingMenu = true;
    try {
      final menu = await api.get('/api/menu');
      cachedMenu = menu;
      await offline.saveMenuCache(menu);
    } catch (_) {
    } finally {
      _refreshingMenu = false;
    }
  }

  Future<void> _refreshSessionQuiet() async {
    if (_refreshingSession || !isAuthenticated) return;
    _refreshingSession = true;
    try {
      await refreshSession();
    } catch (_) {
    } finally {
      _refreshingSession = false;
    }
  }

  void clearBanner() {
    statusBanner = null;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _closeWebSocket();
    navRequest.dispose();
    super.dispose();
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
