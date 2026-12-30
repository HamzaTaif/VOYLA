/// Staff roles supported across Viola Cafe.
enum StaffRole {
  owner('owner', 'Owner'),
  manager('manager', 'Manager'),
  cashier('cashier', 'Cashier'),
  waiter('waiter', 'Waiter'),
  kitchen('kitchen', 'Kitchen'),
  purchasing('purchasing', 'Purchasing'),
  accountant('accountant', 'Accountant');

  final String code;
  final String label;

  const StaffRole(this.code, this.label);

  /// Only the Owner and the Manager can sign in on this deployment.
  /// The other roles stay in the enum so historical records (orders, audit
  /// trail, attendance) still resolve, but those accounts are inactive.
  static const Set<StaffRole> activeRoles = {StaffRole.owner, StaffRole.manager};

  bool get isActiveRole => activeRoles.contains(this);

  static StaffRole fromCode(String code) {
    return StaffRole.values.firstWhere(
      (r) => r.code == code.toLowerCase(),
      orElse: () => throw ArgumentError('Unknown role: $code'),
    );
  }
}

/// Fine-grained backend-enforced permissions.
class Permissions {
  static const posOperate = 'pos.operate';
  static const posApplyDiscount = 'pos.discount';
  static const posVoidOrder = 'pos.void';
  static const posRefund = 'pos.refund';
  static const posShiftManage = 'pos.shift';
  static const posPrinterManage = 'pos.printer';

  static const menuView = 'menu.view';
  static const menuManage = 'menu.manage';
  static const menuToggleAvailability = 'menu.availability';

  static const kitchenView = 'kitchen.view';
  static const kitchenUpdateStatus = 'kitchen.update';

  static const tablesOperate = 'tables.operate';
  static const reservationsManage = 'reservations.manage';
  static const qrOrderReview = 'qr.review';

  static const inventoryView = 'inventory.view';
  static const inventoryAdjust = 'inventory.adjust';
  static const recipeManage = 'recipe.manage';

  static const suppliersView = 'suppliers.view';
  static const suppliersManage = 'suppliers.manage';
  static const purchasesPost = 'purchases.post';
  static const supplierPay = 'suppliers.pay';

  static const accountingView = 'accounting.view';
  static const accountingPost = 'accounting.post';
  static const accountingReverse = 'accounting.reverse';

  static const staffView = 'staff.view';
  static const staffManage = 'staff.manage';
  static const attendanceSelf = 'attendance.self';
  static const attendanceReports = 'attendance.reports';
  static const auditView = 'audit.view';
  static const managerApprove = 'manager.approve';

  static const customersManage = 'customers.manage';
  static const loyaltyManage = 'loyalty.manage';

  static const reportsSales = 'reports.sales';
  static const reportsFinancial = 'reports.financial';
  static const reportsInventory = 'reports.inventory';
  static const ownerDashboard = 'owner.dashboard';

  static const kpraView = 'kpra.view';
  static const kpraManage = 'kpra.manage';
  static const kpraRetry = 'kpra.retry';

  /// Owner-only: who can sign in and what each Manager may do.
  static const accessManage = 'access.manage';

  /// Owner-only: security center, login timeline, suspicious screenshots, safe withdrawals.
  static const securityView = 'security.view';
  static const safeManage = 'safe.manage';

  static const settingsManage = 'settings.manage';

  static final Map<StaffRole, Set<String>> roleMatrix = {
    StaffRole.owner: {
      posOperate, posApplyDiscount, posVoidOrder, posRefund, posShiftManage, posPrinterManage,
      menuView, menuManage, menuToggleAvailability,
      kitchenView, kitchenUpdateStatus,
      tablesOperate, reservationsManage,
      inventoryView, inventoryAdjust, recipeManage,
      suppliersView, suppliersManage, purchasesPost, supplierPay,
      accountingView, accountingPost, accountingReverse,
      staffView, staffManage, attendanceSelf, attendanceReports, auditView, managerApprove,
      customersManage, loyaltyManage,
      reportsSales, reportsFinancial, reportsInventory, ownerDashboard,
      kpraView, kpraManage, kpraRetry,
      settingsManage, accessManage, securityView, safeManage,
    },
    StaffRole.manager: {
      posOperate, posApplyDiscount, posVoidOrder, posRefund, posShiftManage,
      menuView, menuManage, menuToggleAvailability,
      kitchenView, kitchenUpdateStatus,
      tablesOperate, reservationsManage,
      inventoryView, inventoryAdjust, recipeManage,
      suppliersView, suppliersManage, purchasesPost, supplierPay,
      accountingView,
      staffView, attendanceSelf, attendanceReports, auditView, managerApprove,
      customersManage, loyaltyManage,
      reportsSales, reportsInventory, ownerDashboard,
      kpraView, kpraRetry,
    },
    StaffRole.cashier: {
      posOperate, posShiftManage, posPrinterManage,
      menuView,
      tablesOperate, reservationsManage,
      attendanceSelf,
      customersManage, loyaltyManage,
      kpraView,
    },
    StaffRole.waiter: {
      posOperate,
      menuView,
      kitchenView,
      tablesOperate, reservationsManage,
      attendanceSelf,
      customersManage,
    },
    StaffRole.kitchen: {
      menuView, menuToggleAvailability,
      kitchenView, kitchenUpdateStatus,
      inventoryView,
      attendanceSelf,
    },
    StaffRole.purchasing: {
      menuView,
      inventoryView, inventoryAdjust, recipeManage,
      suppliersView, suppliersManage, purchasesPost,
      attendanceSelf,
      reportsInventory,
    },
    StaffRole.accountant: {
      suppliersView, supplierPay,
      accountingView, accountingPost, accountingReverse,
      auditView,
      attendanceSelf, attendanceReports,
      reportsSales, reportsFinancial, reportsInventory,
      kpraView,
    },
  };

  /// Permissions the Owner may switch on or off for an individual Manager,
  /// grouped for the Access screen. Anything not listed here is either
  /// always on (menu.view, attendance.self) or Owner-only.
  static const List<PermissionGroup> managerAssignable = [
    PermissionGroup('sales', 'Sales', [
      PermissionItem(posOperate, 'Take orders and payments'),
      PermissionItem(posApplyDiscount, 'Give discounts'),
      PermissionItem(posVoidOrder, 'Void orders'),
      PermissionItem(posRefund, 'Refund sales'),
      PermissionItem(posShiftManage, 'Open and close cash shifts'),
      PermissionItem(managerApprove, 'Approve voids and refunds'),
    ]),
    PermissionGroup('operations', 'Operations', [
      PermissionItem(tablesOperate, 'Tables'),
      PermissionItem(reservationsManage, 'Reservations'),
      PermissionItem(kitchenView, 'See the kitchen queue'),
      PermissionItem(kitchenUpdateStatus, 'Update kitchen tickets'),
      PermissionItem(menuManage, 'Edit menu and prices'),
      PermissionItem(menuToggleAvailability, 'Mark items sold out'),
    ]),
    PermissionGroup('stock', 'Stock', [
      PermissionItem(inventoryView, 'See stock levels'),
      PermissionItem(inventoryAdjust, 'Adjust stock and record waste'),
      PermissionItem(recipeManage, 'Edit recipes'),
    ]),
    PermissionGroup('purchasing', 'Purchasing', [
      PermissionItem(suppliersView, 'See suppliers and ledgers'),
      PermissionItem(suppliersManage, 'Edit suppliers'),
      PermissionItem(purchasesPost, 'Enter invoices and imports'),
      PermissionItem(supplierPay, 'Pay suppliers'),
    ]),
    PermissionGroup('accounts', 'Accounts', [
      PermissionItem(accountingView, 'See accounts (read only)'),
    ]),
    PermissionGroup('reports', 'Reports', [
      PermissionItem(reportsSales, 'Sales reports and Overview'),
      PermissionItem(reportsInventory, 'Stock and food cost reports'),
      PermissionItem(ownerDashboard, 'Live dashboard'),
    ]),
    PermissionGroup('people', 'Customers and staff records', [
      PermissionItem(customersManage, 'Customers'),
      PermissionItem(loyaltyManage, 'Loyalty points'),
      PermissionItem(staffView, 'See staff list'),
      PermissionItem(attendanceReports, 'Attendance reports'),
      PermissionItem(auditView, 'Audit trail'),
    ]),
    PermissionGroup('kpra', 'KPRA invoices', [
      PermissionItem(kpraView, 'See KPRA invoices'),
      PermissionItem(kpraRetry, 'Retry failed submissions'),
    ]),
  ];

  /// Permissions every active user keeps regardless of assignment.
  static const Set<String> alwaysOn = {menuView, attendanceSelf};

  static Set<String> get managerAssignableKeys =>
      {for (final g in managerAssignable) for (final i in g.items) i.key};

  /// Effective permission set. The Owner always has the full role set.
  /// A Manager gets the role default unless the Owner assigned a custom list.
  static Set<String> effective(StaffRole role, Iterable<String>? assigned) {
    final base = permissionsFor(role);
    if (role != StaffRole.manager || assigned == null) return base;
    final allowed = managerAssignableKeys;
    return {...alwaysOn, ...assigned.where(allowed.contains)};
  }

  static bool hasPermission(StaffRole role, String permission) {
    return roleMatrix[role]?.contains(permission) ?? false;
  }

  static Set<String> permissionsFor(StaffRole role) {
    return roleMatrix[role] ?? const {};
  }
}

class PermissionItem {
  final String key;
  final String label;
  const PermissionItem(this.key, this.label);
}

class PermissionGroup {
  final String id;
  final String label;
  final List<PermissionItem> items;
  const PermissionGroup(this.id, this.label, this.items);

  Map<String, dynamic> toJson() => {
        'id': id,
        'label': label,
        'items': [for (final i in items) {'key': i.key, 'label': i.label}],
      };
}
