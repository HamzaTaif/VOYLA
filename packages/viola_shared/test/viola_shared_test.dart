import 'package:test/test.dart';
import 'package:viola_shared/viola_shared.dart';

void main() {
  group('Money precision math', () {
    test('parses and formats PKR accurately', () {
      expect(Money.fromPkr(1250).paisa, 125000);
      expect(Money.fromPkr(1250).format(), 'PKR 1,250');
      expect(Money.fromPkr(1250.5).format(), 'PKR 1,250.50');
      expect(Money.parse('PKR 2,450.75').paisa, 245075);
      expect(Money.parse('2450.75').toDecimalString(), '2450.75');
    });

    test('computes percentage tax and split without losing paisa', () {
      final subtotal = Money.fromPkr(1000);
      expect(subtotal.percent(16), Money.fromPkr(160));
      expect(subtotal.percent(5), Money.fromPkr(50));

      final split = Money.fromPkr(100).splitEvenly(3);
      expect(split.fold<int>(0, (s, m) => s + m.paisa), 10000);
      expect(split.map((m) => m.paisa).toList(), [3334, 3333, 3333]);
    });
  });

  group('UnitConverter', () {
    test('converts mass and volume accurately', () {
      expect(UnitConverter.convert(1.5, 'kg', 'g'), 1500.0);
      expect(UnitConverter.convert(600, 'mL', 'L'), 0.6);
      expect(UnitConverter.toBase(0.2, 'L'), 200.0);
      expect(UnitConverter.formatFriendly(2500, 'mL'), '2.50 L');
    });

    test('rejects invalid units and cross-category conversions', () {
      expect(() => UnitConverter.parse('buckets'), throwsFormatException);
      expect(() => UnitConverter.convert(100, 'g', 'mL'), throwsFormatException);
    });
  });

  group('PktTime & KPRA QR URL', () {
    test('formats UTC instant in PKT (UTC+5)', () {
      final utc = DateTime.utc(2026, 4, 2, 7, 12, 12);
      expect(PktTime.formatKpraDateTime(utc), '2026-04-02 12:12:12');
      expect(PktTime.formatDate(utc), '2026-04-02');
    });

    test('builds exact official KPRA verification QR URL', () {
      expect(
        buildKpraVerificationQrUrl(posId: 'K123456', invoiceNo: 'INV123'),
        'https://kpra.gov.pk/api/?pos_id=K123456&invoice_no=INV123',
      );
    });
  });

  group('RBAC permissions', () {
    test('cashier cannot void, refund, or edit accounting', () {
      expect(Permissions.hasPermission(StaffRole.cashier, Permissions.posOperate), isTrue);
      expect(Permissions.hasPermission(StaffRole.cashier, Permissions.posVoidOrder), isFalse);
      expect(Permissions.hasPermission(StaffRole.cashier, Permissions.posRefund), isFalse);
      expect(Permissions.hasPermission(StaffRole.cashier, Permissions.accountingPost), isFalse);
    });

    test('manager and owner can approve voids/refunds', () {
      expect(Permissions.hasPermission(StaffRole.manager, Permissions.managerApprove), isTrue);
      expect(Permissions.hasPermission(StaffRole.manager, Permissions.posRefund), isTrue);
      expect(Permissions.hasPermission(StaffRole.owner, Permissions.ownerDashboard), isTrue);
    });

    test('only owner and manager are active roles', () {
      expect(StaffRole.activeRoles, [StaffRole.owner, StaffRole.manager]);
      expect(StaffRole.cashier.isActiveRole, isFalse);
    });

    test('manager cannot change business settings, KPRA setup, access, or post accounting entries', () {
      for (final p in [
        Permissions.settingsManage,
        Permissions.kpraManage,
        Permissions.accessManage,
        Permissions.posPrinterManage,
        Permissions.accountingPost,
      ]) {
        expect(Permissions.hasPermission(StaffRole.manager, p), isFalse, reason: p);
        expect(Permissions.hasPermission(StaffRole.owner, p), isTrue, reason: p);
      }
    });

    test('owner-assigned manager permissions are limited to the assignable catalog', () {
      final custom = Permissions.effective(StaffRole.manager, [Permissions.posOperate, Permissions.settingsManage]);
      expect(custom.contains(Permissions.posOperate), isTrue);
      expect(custom.contains(Permissions.settingsManage), isFalse);
      expect(custom.contains(Permissions.inventoryView), isFalse);
      expect(custom.contains(Permissions.menuView), isTrue); // always on
      // The owner always keeps the full role set, whatever is assigned.
      expect(Permissions.effective(StaffRole.owner, const []), Permissions.permissionsFor(StaffRole.owner));
    });
  });
}
