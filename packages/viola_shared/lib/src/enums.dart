enum OrderType {
  dineIn('dine_in', 'Dine-In'),
  takeaway('takeaway', 'Takeaway'),
  pickup('pickup', 'Pickup'),
  delivery('delivery', 'Delivery');

  final String code;
  final String label;
  const OrderType(this.code, this.label);

  static OrderType fromCode(String code) => OrderType.values.firstWhere(
        (e) => e.code == code,
        orElse: () => OrderType.dineIn,
      );
}

enum OrderSource {
  counter('counter', 'Counter'),
  waiterApp('waiter_app', 'Waiter Phone'),
  phone('phone', 'Phone'),
  onlineMenu('online_menu', 'Customer self-order (retired)');

  final String code;
  final String label;
  const OrderSource(this.code, this.label);

  static OrderSource fromCode(String code) => OrderSource.values.firstWhere(
        (e) => e.code == code,
        orElse: () => OrderSource.counter,
      );
}

enum OrderStatus {
  pendingReview('pending_review', 'Pending Review'),
  open('open', 'Open'),
  held('held', 'Held'),
  completed('completed', 'Completed'),
  voided('voided', 'Voided'),
  refunded('refunded', 'Refunded'),
  partiallyRefunded('partially_refunded', 'Partially Refunded');

  final String code;
  final String label;
  const OrderStatus(this.code, this.label);

  static OrderStatus fromCode(String code) => OrderStatus.values.firstWhere(
        (e) => e.code == code,
        orElse: () => OrderStatus.open,
      );
}

enum KitchenStatus {
  newOrder('new', 'New'),
  preparing('preparing', 'Preparing'),
  ready('ready', 'Ready'),
  served('served', 'Served / Collected');

  final String code;
  final String label;
  const KitchenStatus(this.code, this.label);

  static KitchenStatus fromCode(String code) => KitchenStatus.values.firstWhere(
        (e) => e.code == code,
        orElse: () => KitchenStatus.newOrder,
      );
}

enum PaymentMethod {
  cash('cash', 'Cash', 1),
  card('card', 'Credit / Debit Card', 2),
  sadaPay('sadapay', 'SadaPay', 2),
  jazzCash('jazzcash', 'JazzCash', 2),
  easyPaisa('easypaisa', 'EasyPaisa', 2),
  bankTransfer('bank_transfer', 'Bank Transfer', 2),
  loyaltyPoints('loyalty_points', 'Loyalty Points', 1);

  final String code;
  final String label;

  /// Official KPRA RIMS `payment_mode`: 1 = cash, 2 = card/digital.
  final int kpraPaymentMode;

  const PaymentMethod(this.code, this.label, this.kpraPaymentMode);

  static PaymentMethod fromCode(String code) => PaymentMethod.values.firstWhere(
        (e) => e.code == code.toLowerCase(),
        orElse: () => PaymentMethod.cash,
      );
}

/// Official KPRA RIMS deployment paths (route each invoice through ONE configured path).
enum KpraRouteMode {
  windowsUtility('windows_utility', 'KPRA RIMS Windows Utility (localhost:3000)'),
  directApi('direct_api', 'Direct Live KPRA RIMS API (HTTPS)'),
  simulator('simulator', 'Local KPRA Test Simulator');

  final String code;
  final String label;
  const KpraRouteMode(this.code, this.label);

  static KpraRouteMode fromCode(String code) => KpraRouteMode.values.firstWhere(
        (e) => e.code == code,
        orElse: () => KpraRouteMode.windowsUtility,
      );
}

enum KpraSubmissionStatus {
  pending('pending', 'Pending'),
  submitted('submitted', 'Submitted'),
  failed('failed', 'Failed');

  final String code;
  final String label;
  const KpraSubmissionStatus(this.code, this.label);
}

/// Builds the official KPRA RIMS verification QR URL per https://posregistration.kpra.gov.pk/docs
String buildKpraVerificationQrUrl({
  required String posId,
  required String invoiceNo,
}) {
  final encodedPos = Uri.encodeQueryComponent(posId);
  final encodedInv = Uri.encodeQueryComponent(invoiceNo);
  return 'https://kpra.gov.pk/api/?pos_id=$encodedPos&invoice_no=$encodedInv';
}
