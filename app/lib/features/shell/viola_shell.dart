import 'package:flutter/material.dart';
import 'package:viola_shared/viola_shared.dart';
import '../../core/format/labels.dart';
import '../../core/security/security_capture.dart';
import '../../core/state/app_state.dart';
import '../../core/theme/viola_theme.dart';
import '../../core/widgets/common_widgets.dart';
import '../accounting/accounting_screen.dart';
import '../enterprise/operations_hub_screen.dart';
import '../enterprise/stock_intelligence_screen.dart';
import '../inventory/inventory_screen.dart';
import '../kitchen/kitchen_screen.dart';
import '../kpra/kpra_screen.dart';
import '../menu/menu_screen.dart';
import '../overview/overview_screen.dart';
import '../pos/pos_screen.dart';
import '../reports/reports_screen.dart';
import '../security/security_center_screen.dart';
import '../settings/settings_screen.dart';
import '../staff_loyalty/staff_loyalty_screen.dart';
import '../suppliers/suppliers_screen.dart';
import '../tables/tables_screen.dart';

/// One place the user can go. Several entries can open the same screen with a different
/// `section` (Purchasing: Suppliers, Invoices, Excel imports).
class _Dest {
  final String key; // unique, e.g. "suppliers:imports"
  final String screen; // screen id
  final String? section;
  final String label;
  final IconData icon;
  final bool Function(ViolaAppState) visible;

  const _Dest(this.key, this.screen, this.label, this.icon, this.visible, {this.section});
}

class _Group {
  final String label;
  final IconData icon;
  final List<_Dest> items;
  const _Group(this.label, this.icon, this.items);

  /// A group with one entry that carries the same name is shown as a plain top-level item.
  bool get isSingle => items.length == 1 && items.first.label == label;
}

/// Screens the shell can host. They stay alive after the first visit, so filters,
/// scroll position and half-finished forms survive moving around the app.
const _screenIds = [
  'overview',
  'pos',
  'menu',
  'tables',
  'kitchen',
  'customers',
  'stock',
  'stock_intel',
  'suppliers',
  'accounts',
  'kpra',
  'reports',
  'operations',
  'security',
  'settings',
];

const _screenAliases = {
  'inventory': 'stock',
  'accounting': 'accounts',
  'staff_loyalty': 'customers',
  'purchasing': 'suppliers',
  'compare': 'operations',
  'safe': 'operations',
  'smart_import': 'stock_intel',
};

final List<_Group> _groups = [
  _Group('Overview', Icons.dashboard_outlined, [
    _Dest('overview', 'overview', 'Overview', Icons.dashboard_outlined, (_) => true),
  ]),
  _Group('Sales', Icons.point_of_sale_outlined, [
    _Dest('pos', 'pos', 'Sell', Icons.point_of_sale_outlined, (s) => s.hasPerm(Permissions.posOperate)),
    _Dest('menu', 'menu', 'Menu and prices', Icons.restaurant_menu_outlined,
        (s) => s.hasPerm(Permissions.menuManage) || s.hasPerm(Permissions.menuToggleAvailability)),
  ]),
  _Group('Operations', Icons.storefront_outlined, [
    _Dest('tables', 'tables', 'Tables', Icons.table_restaurant_outlined, (s) => s.hasPerm(Permissions.tablesOperate)),
    _Dest('kitchen', 'kitchen', 'Kitchen', Icons.soup_kitchen_outlined, (s) => s.hasPerm(Permissions.kitchenView)),
    _Dest('customers', 'customers', 'Customers and staff', Icons.groups_outlined,
        (s) => s.hasPerm(Permissions.customersManage) || s.hasPerm(Permissions.staffView) || s.hasPerm(Permissions.attendanceSelf)),
  ]),
  _Group('Stock', Icons.inventory_2_outlined, [
    _Dest('stock', 'stock', 'Stock & recipes', Icons.inventory_2_outlined, (s) => s.hasPerm(Permissions.inventoryView)),
    _Dest('stock_intel', 'stock_intel', 'Wastage, Recon & AI Import', Icons.auto_fix_high_outlined,
        (s) => s.hasPerm(Permissions.inventoryView) || s.hasPerm(Permissions.purchasesPost)),
  ]),
  _Group('Purchasing', Icons.local_shipping_outlined, [
    _Dest('suppliers:suppliers', 'suppliers', 'Suppliers', Icons.local_shipping_outlined,
        (s) => s.hasPerm(Permissions.suppliersView), section: 'suppliers'),
    _Dest('suppliers:invoices', 'suppliers', 'Invoices', Icons.receipt_long_outlined,
        (s) => s.hasPerm(Permissions.suppliersView), section: 'invoices'),
    _Dest('suppliers:imports', 'suppliers', 'Excel imports', Icons.upload_file_outlined,
        (s) => s.hasPerm(Permissions.purchasesPost) || s.hasPerm(Permissions.recipeManage), section: 'imports'),
  ]),
  _Group('Accounts', Icons.account_balance_outlined, [
    _Dest('accounts', 'accounts', 'Profit and expenses', Icons.account_balance_outlined, (s) => s.hasPerm(Permissions.accountingView)),
    _Dest('kpra', 'kpra', 'KPRA invoices', Icons.qr_code_2_outlined, (s) => s.hasPerm(Permissions.kpraView)),
  ]),
  _Group('Reports', Icons.assessment_outlined, [
    _Dest('reports', 'reports', 'Reports', Icons.assessment_outlined,
        (s) => s.hasPerm(Permissions.reportsSales) || s.hasPerm(Permissions.reportsInventory)),
    _Dest('operations', 'operations', 'Compare, Forecast & Safe', Icons.compare_arrows_rounded,
        (s) => s.hasPerm(Permissions.reportsSales) || s.hasPerm(Permissions.accountingView) || s.hasPerm(Permissions.posOperate)),
  ]),
  _Group('Security & Settings', Icons.settings_outlined, [
    _Dest('security', 'security', 'Security & Anti-Theft', Icons.shield_outlined, (s) => s.hasPerm(Permissions.securityView)),
    _Dest('settings', 'settings', 'Settings', Icons.settings_outlined, (_) => true),
  ]),
];

class ViolaShell extends StatefulWidget {
  final ViolaAppState state;
  const ViolaShell({super.key, required this.state});

  @override
  State<ViolaShell> createState() => _ViolaShellState();
}

class _ViolaShellState extends State<ViolaShell> {
  String _screen = 'overview';
  String _purchasingSection = 'suppliers';
  bool _showMore = false; // phone "More" menu page
  final Set<String> _visited = {'overview'};
  int _lastNavId = 0;

  ViolaAppState get s => widget.state;

  @override
  void initState() {
    super.initState();
    s.navRequest.addListener(_onNav);
    // A request made before this shell existed is not ours to replay.
    _lastNavId = s.navRequest.value?.id ?? 0;
  }

  @override
  void dispose() {
    s.navRequest.removeListener(_onNav);
    super.dispose();
  }

  List<_Group> get _visibleGroups => [
        for (final g in _groups)
          if (g.items.any((d) => d.visible(s))) _Group(g.label, g.icon, [for (final d in g.items) if (d.visible(s)) d]),
      ];

  bool _screenAllowed(String screen) =>
      _groups.any((g) => g.items.any((d) => d.screen == screen && d.visible(s)));

  void _onNav() {
    final req = s.navRequest.value;
    if (req == null || req.id == _lastNavId) return;
    _lastNavId = req.id;
    final screen = _screenAliases[req.screen] ?? req.screen;
    if (!_screenIds.contains(screen) || !_screenAllowed(screen)) {
      if (mounted) showToast(context, 'That page is not part of your access.', isError: true);
      return;
    }
    _go(screen, section: req.section);
  }

  void _go(String screen, {String? section}) {
    setState(() {
      _screen = screen;
      _showMore = false;
      _visited.add(screen);
      if (screen == 'suppliers') _purchasingSection = section ?? _purchasingSection;
    });
  }

  void _goDest(_Dest d) => _go(d.screen, section: d.section);

  Future<void> _confirmSignOut() async {
    final pending = s.pendingOfflineSales.length;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Sign out of Voila?'),
        content: Text(
          pending > 0
              ? 'You have $pending offline sale(s) waiting to sync. Signing out keeps them saved on this device until you sign back in.'
              : 'You will return to the sign-in screen.',
        ),
        actions: [
          OutlinedButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Stay signed in'),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: ViolaColors.danger, foregroundColor: Colors.white),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Sign out'),
          ),
        ],
      ),
    );
    if (ok == true) await s.logout();
  }

  Future<void> _pickBranch() async {
    if (s.branches.length <= 1) return;
    final chosen = await showDialog<int>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('Switch branch'),
        children: [
          for (final b in s.branches)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, b['id'] as int),
              child: Row(
                children: [
                  Icon(
                    b['id'] == s.activeBranchId ? Icons.radio_button_checked : Icons.radio_button_unchecked,
                    size: 20,
                    color: b['id'] == s.activeBranchId ? ViolaColors.primary : ViolaColors.muted,
                  ),
                  const SizedBox(width: ViolaSpace.s12),
                  Expanded(
                    child: Text(
                      (b['name'] ?? 'Branch').toString(),
                      style: b['id'] == s.activeBranchId ? ViolaType.body16Bold : ViolaType.body16,
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
    if (chosen != null) s.setActiveBranch(chosen);
  }

  String _cleanDisplayName(Map<String, dynamic> user) {
    final full = (user['full_name'] ?? '').toString().trim();
    final roleLabel = (user['role_label'] ?? '').toString().trim();
    final dupSuffix = '($roleLabel)';
    if (full.endsWith(dupSuffix)) {
      return full.substring(0, full.length - dupSuffix.length).trim();
    }
    return full;
  }

  String get _activeKey {
    if (_screen == 'suppliers') return 'suppliers:$_purchasingSection';
    return _screen;
  }

  Widget _buildScreen(String id) {
    switch (id) {
      case 'overview':
        return OverviewScreen(state: s);
      case 'pos':
        return PosScreen(state: s);
      case 'menu':
        return MenuScreen(state: s);
      case 'tables':
        return TablesScreen(state: s);
      case 'kitchen':
        return KitchenScreen(state: s);
      case 'customers':
        return StaffLoyaltyScreen(state: s);
      case 'stock':
        return InventoryScreen(state: s);
      case 'stock_intel':
        return StockIntelligenceScreen(state: s);
      case 'suppliers':
        return SuppliersScreen(
          state: s,
          section: _purchasingSection,
          onSection: (v) => setState(() => _purchasingSection = v),
        );
      case 'accounts':
        return AccountingScreen(state: s);
      case 'kpra':
        return KpraScreen(state: s);
      case 'reports':
        return ReportsScreen(state: s);
      case 'operations':
        return OperationsHubScreen(state: s);
      case 'security':
        return SecurityCenterScreen(state: s);
      default:
        return SettingsScreen(state: s);
    }
  }

  Widget _stack() {
    final index = _screenIds.indexOf(_screen).clamp(0, _screenIds.length - 1);
    return IndexedStack(
      index: index,
      children: [
        for (final id in _screenIds)
          if (_visited.contains(id) && _screenAllowed(id))
            AnimatedOpacity(
              key: ValueKey('screen-$id'),
              opacity: _screen == id ? 1.0 : 0.0,
              duration: const Duration(milliseconds: 160),
              curve: Curves.easeOutCubic,
              child: _buildScreen(id),
            )
          else
            const SizedBox.shrink(),
      ],
    );
  }

  Widget _statusActions({required bool wide}) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (s.isOffline)
          Padding(
            padding: const EdgeInsets.only(right: ViolaSpace.s8),
            child: StatusPill(
              label: 'Offline',
              fg: ViolaColors.warning,
              bg: ViolaColors.warningBg,
              borderColor: ViolaColors.warningBorder,
            ),
          ),
        if (s.pendingOfflineSales.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(right: ViolaSpace.s8),
            child: OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                minimumSize: const Size(48, 40),
                side: const BorderSide(color: ViolaColors.warningBorder),
                backgroundColor: ViolaColors.warningBg,
                foregroundColor: ViolaColors.warning,
              ),
              onPressed: () => s.syncMenuAndOfflineQueue(),
              icon: const Icon(Icons.cloud_upload_outlined, size: 18),
              label: Text('Waiting to sync (${s.pendingOfflineSales.length})'),
            ),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.of(context).size.width >= 960;
    return RepaintBoundary(
      key: SecurityCaptureService.instance.captureKey,
      child: wide ? _buildWide(context) : _buildPhone(context),
    );
  }

  // ------------------------------------------------------------------ Desktop

  Widget _buildWide(BuildContext context) {
    final user = s.currentUser!;
    final cleanName = _cleanDisplayName(user);
    final roleLabel = user['role_label']?.toString() ?? '';
    final groups = _visibleGroups;
    final branch = s.branches.where((b) => b['id'] == s.activeBranchId).firstOrNull;

    return Scaffold(
      backgroundColor: ViolaColors.canvas,
      body: Column(
        children: [
          _banner(),
          Expanded(
            child: Row(
              children: [
                Container(
                  width: 232,
                  decoration: const BoxDecoration(
                    color: ViolaColors.surface,
                    border: Border(right: BorderSide(color: ViolaColors.border)),
                  ),
                  child: Column(
                    children: [
                      Padding(
                        padding: const EdgeInsets.fromLTRB(ViolaSpace.s16, ViolaSpace.s16, ViolaSpace.s16, ViolaSpace.s12),
                        child: Row(
                          children: [
                            const ViolaLogo(size: 40, radius: ViolaRadius.md),
                            const SizedBox(width: ViolaSpace.s12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  const Text('Voila', style: ViolaType.title20),
                                  if (branch != null)
                                    InkWell(
                                      borderRadius: BorderRadius.circular(ViolaRadius.sm),
                                      onTap: s.branches.length > 1 ? _pickBranch : null,
                                      child: Padding(
                                        padding: const EdgeInsets.symmetric(vertical: 2),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            Flexible(
                                              child: Text(
                                                branch['name'].toString(),
                                                style: ViolaType.caption12.copyWith(
                                                  color: s.branches.length > 1 ? ViolaColors.primary : ViolaColors.muted,
                                                  fontWeight: s.branches.length > 1 ? FontWeight.w600 : FontWeight.w400,
                                                ),
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                              ),
                                            ),
                                            if (s.branches.length > 1) ...[
                                              const SizedBox(width: 2),
                                              const Icon(Icons.unfold_more_outlined, size: 14, color: ViolaColors.primary),
                                            ],
                                          ],
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                      Expanded(
                        child: ListView(
                          padding: const EdgeInsets.fromLTRB(ViolaSpace.s8, ViolaSpace.s8, ViolaSpace.s8, ViolaSpace.s8),
                          children: [
                            for (final g in groups) ...[
                              if (g.isSingle)
                                _sideItem(g.items.first, g.icon)
                              else ...[
                                Padding(
                                  padding: const EdgeInsets.fromLTRB(ViolaSpace.s12, ViolaSpace.s8, ViolaSpace.s12, ViolaSpace.s4),
                                  child: Text(g.label, style: ViolaType.caption12Semi.copyWith(color: ViolaColors.muted)),
                                ),
                                for (final d in g.items) _sideItem(d, d.icon),
                              ],
                            ],
                          ],
                        ),
                      ),
                      const Divider(height: 1),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(ViolaSpace.s12, ViolaSpace.s8, ViolaSpace.s8, ViolaSpace.s8),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Text(cleanName, style: ViolaType.body14Semi, maxLines: 1, overflow: TextOverflow.ellipsis),
                            Text(
                              '$roleLabel • ${s.isOffline ? 'Offline' : (s.lastSyncedAt != null ? 'Synced ${formatTimePkt(s.lastSyncedAt!.toIso8601String())}' : 'Connected')}',
                              style: ViolaType.caption12.copyWith(color: ViolaColors.muted),
                            ),
                            _statusActions(wide: true),
                            Align(
                              alignment: Alignment.centerLeft,
                              child: TextButton.icon(
                                style: TextButton.styleFrom(
                                  minimumSize: const Size(48, 48),
                                  foregroundColor: ViolaColors.danger,
                                  padding: const EdgeInsets.symmetric(horizontal: ViolaSpace.s8),
                                ),
                                onPressed: _confirmSignOut,
                                icon: const Icon(Icons.logout_outlined, size: 18),
                                label: const Text('Sign out'),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                Expanded(child: _stack()),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _sideItem(_Dest d, IconData icon) {
    final selected = d.key == _activeKey;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 1),
      child: Semantics(
        button: true,
        selected: selected,
        label: d.label,
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          curve: Curves.easeOutCubic,
          decoration: BoxDecoration(
            color: selected ? ViolaColors.primaryTint : Colors.transparent,
            borderRadius: BorderRadius.circular(ViolaRadius.md),
          ),
          child: Material(
            color: Colors.transparent,
            borderRadius: BorderRadius.circular(ViolaRadius.md),
            child: InkWell(
              borderRadius: BorderRadius.circular(ViolaRadius.md),
              hoverColor: ViolaColors.surfaceSubtle,
              onTap: () => _goDest(d),
              child: ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 40),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: ViolaSpace.s12),
                  child: Row(
                    children: [
                      AnimatedContainer(
                        duration: const Duration(milliseconds: 150),
                        width: 3,
                        height: selected ? 18 : 0,
                        margin: const EdgeInsets.only(right: ViolaSpace.s8),
                        decoration: BoxDecoration(
                          color: ViolaColors.primary,
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                      Icon(icon, size: 20, color: selected ? ViolaColors.primary : ViolaColors.muted),
                      const SizedBox(width: ViolaSpace.s12),
                      Expanded(
                        child: ExcludeSemantics(
                          child: Text(
                            d.label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: selected
                                ? ViolaType.body14Bold.copyWith(color: ViolaColors.primary)
                                : ViolaType.body14Semi,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _banner() {
    if (s.statusBanner == null) return const SizedBox.shrink();
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: ViolaSpace.s16, vertical: ViolaSpace.s8),
      decoration: const BoxDecoration(
        color: ViolaColors.warningBg,
        border: Border(bottom: BorderSide(color: ViolaColors.warningBorder)),
      ),
      child: SafeArea(
        bottom: false,
        child: Row(
          children: [
            const Icon(Icons.info_outline, size: 18, color: ViolaColors.warning),
            const SizedBox(width: ViolaSpace.s8),
            Expanded(
              child: Text(
                s.statusBanner!,
                style: ViolaType.body14Semi.copyWith(color: ViolaColors.warning),
              ),
            ),
            TextButton(onPressed: s.clearBanner, child: const Text('Dismiss')),
          ],
        ),
      ),
    );
  }

  // -------------------------------------------------------------------- Phone

  Widget _buildPhone(BuildContext context) {
    final groups = _visibleGroups;
    final canSell = _screenAllowed('pos');
    final canReport = _screenAllowed('reports');

    // Bottom navigation: Home, Sales, Reports, More.
    final tabs = <(String, String, IconData)>[
      ('overview', 'Home', Icons.home_outlined),
      if (canSell) ('pos', 'Sales', Icons.point_of_sale_outlined),
      if (canReport) ('reports', 'Reports', Icons.assessment_outlined),
      ('more', 'More', Icons.menu_outlined),
    ];
    String activeTab;
    if (_showMore) {
      activeTab = 'more';
    } else if (_screen == 'overview' || _screen == 'pos' || _screen == 'reports') {
      activeTab = _screen;
    } else {
      activeTab = 'more';
    }
    final selectedIndex = tabs.indexWhere((t) => t.$1 == activeTab).clamp(0, tabs.length - 1);
    final fromMore = !_showMore && activeTab == 'more';

    return Scaffold(
      backgroundColor: ViolaColors.canvas,
      appBar: AppBar(
        automaticallyImplyLeading: false,
        titleSpacing: fromMore ? 0 : ViolaSpace.s16,
        leading: fromMore
            ? IconButton(
                tooltip: 'Back to More',
                onPressed: () => setState(() => _showMore = true),
                icon: const Icon(Icons.arrow_back_outlined),
              )
            : null,
        title: _showMore
            ? const Text('More', style: ViolaType.title20)
            : const Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ViolaLogo(size: 30, radius: ViolaRadius.sm),
                  SizedBox(width: ViolaSpace.s8),
                  Text('Voila', style: ViolaType.title20),
                ],
              ),
        actions: [
          if (s.isOffline)
            const Padding(
              padding: EdgeInsets.only(right: ViolaSpace.s8),
              child: Center(
                child: StatusPill(
                  label: 'Offline',
                  fg: ViolaColors.warning,
                  bg: ViolaColors.warningBg,
                  borderColor: ViolaColors.warningBorder,
                ),
              ),
            ),
          if (s.pendingOfflineSales.isNotEmpty)
            IconButton(
              tooltip: '${s.pendingOfflineSales.length} waiting to sync. Tap to sync now.',
              onPressed: () => s.syncMenuAndOfflineQueue(),
              icon: Badge(
                label: Text('${s.pendingOfflineSales.length}'),
                child: const Icon(Icons.cloud_upload_outlined),
              ),
            ),
          IconButton(
            tooltip: s.isSyncing ? 'Syncing…' : 'Refresh and sync',
            constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
            onPressed: s.isSyncing ? null : () => s.syncMenuAndOfflineQueue(),
            icon: s.isSyncing
                ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                : const Icon(Icons.sync_outlined),
          ),
        ],
      ),
      body: Column(
        children: [
          _banner(),
          Expanded(
            child: Stack(
              children: [
                Offstage(offstage: _showMore, child: _stack()),
                if (_showMore) _MorePage(
                  state: s,
                  groups: groups,
                  userName: _cleanDisplayName(s.currentUser!),
                  activeKey: _activeKey,
                  onOpen: _goDest,
                  onPickBranch: s.branches.length > 1 ? _pickBranch : null,
                  onSignOut: _confirmSignOut,
                ),
              ],
            ),
          ),
        ],
      ),
      bottomNavigationBar: Container(
        decoration: const BoxDecoration(border: Border(top: BorderSide(color: ViolaColors.border))),
        child: NavigationBar(
          selectedIndex: selectedIndex,
          onDestinationSelected: (i) {
            final id = tabs[i].$1;
            if (id == 'more') {
              setState(() => _showMore = true);
            } else {
              _go(id);
            }
          },
          destinations: [for (final t in tabs) NavigationDestination(icon: Icon(t.$3), label: t.$2)],
        ),
      ),
    );
  }
}

/// Phone "More": every other section the signed-in person may open, grouped as on desktop.
class _MorePage extends StatelessWidget {
  final ViolaAppState state;
  final List<_Group> groups;
  final String userName;
  final String activeKey;
  final void Function(_Dest) onOpen;
  final VoidCallback? onPickBranch;
  final VoidCallback onSignOut;

  const _MorePage({
    required this.state,
    required this.groups,
    required this.userName,
    required this.activeKey,
    required this.onOpen,
    required this.onPickBranch,
    required this.onSignOut,
  });

  @override
  Widget build(BuildContext context) {
    final roleLabel = state.currentUser?['role_label']?.toString() ?? '';
    final branch = state.branches.where((b) => b['id'] == state.activeBranchId).firstOrNull;
    // Home, Sales and Reports have their own tabs; everything else is listed here.
    const tabbed = {'overview', 'pos', 'reports'};
    return Container(
      color: ViolaColors.canvas,
      child: ListView(
        padding: const EdgeInsets.all(ViolaSpace.s16),
        children: [
          ViolaPanel(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    const Icon(Icons.account_circle_outlined, size: 32, color: ViolaColors.muted),
                    const SizedBox(width: ViolaSpace.s12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(userName, style: ViolaType.body16Bold, maxLines: 1, overflow: TextOverflow.ellipsis),
                          Text(
                            '$roleLabel • ${state.isOffline ? 'Offline' : 'Connected'}',
                            style: ViolaType.body14.copyWith(color: ViolaColors.muted),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: ViolaSpace.s12),
                Wrap(
                  spacing: ViolaSpace.s8,
                  runSpacing: ViolaSpace.s8,
                  children: [
                    if (onPickBranch != null && branch != null)
                      OutlinedButton.icon(
                        onPressed: onPickBranch,
                        icon: const Icon(Icons.storefront_outlined, size: 18),
                        label: Text('Branch: ${branch['name']}'),
                      ),
                    OutlinedButton.icon(
                      onPressed: state.isSyncing ? null : () => state.syncMenuAndOfflineQueue(),
                      icon: const Icon(Icons.sync_outlined, size: 18),
                      label: Text(state.isSyncing ? 'Syncing…' : 'Sync now'),
                    ),
                    OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(foregroundColor: ViolaColors.danger),
                      onPressed: onSignOut,
                      icon: const Icon(Icons.logout_outlined, size: 18),
                      label: const Text('Sign out'),
                    ),
                  ],
                ),
              ],
            ),
          ),
          for (final g in groups) ...[
            if (g.items.where((d) => !tabbed.contains(d.screen)).isNotEmpty) ...[
              Padding(
                padding: const EdgeInsets.fromLTRB(ViolaSpace.s4, ViolaSpace.s16, ViolaSpace.s4, ViolaSpace.s8),
                child: Text(g.label, style: ViolaType.body14Semi.copyWith(color: ViolaColors.muted)),
              ),
              ViolaPanel(
                padding: EdgeInsets.zero,
                child: Column(
                  children: [
                    for (final entry in g.items.where((d) => !tabbed.contains(d.screen)).toList().asMap().entries) ...[
                      if (entry.key > 0) const Divider(height: 1),
                      InkWell(
                        onTap: () => onOpen(entry.value),
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(minHeight: 56),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: ViolaSpace.s16),
                            child: Row(
                              children: [
                                Icon(entry.value.icon, size: 22, color: ViolaColors.primary),
                                const SizedBox(width: ViolaSpace.s16),
                                Expanded(child: Text(entry.value.label, style: ViolaType.body16)),
                                const Icon(Icons.chevron_right_outlined, size: 20, color: ViolaColors.muted),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ],
          const SizedBox(height: ViolaSpace.s16),
        ],
      ),
    );
  }
}
