import '../../core/widgets/common_widgets.dart';

/// One line in the cart (an item with its chosen size, extras and kitchen note).
class CartLine {
  final int menuItemId;
  final int? variantId;
  final String itemName;
  final String variantName;
  final int unitPricePaisa;
  final List<Map<String, dynamic>> modifiers;
  int quantity;
  String notes;
  String guestLabel;

  CartLine({
    required this.menuItemId,
    this.variantId,
    required this.itemName,
    this.variantName = '',
    required this.unitPricePaisa,
    this.modifiers = const [],
    this.quantity = 1,
    this.notes = '',
    this.guestLabel = 'Guest 1',
  });

  int get modPrice => modifiers.fold<int>(0, (s, m) => s + toInt(m['price_paisa']));
  int get lineTotalPaisa => (unitPricePaisa + modPrice) * quantity;

  String get displayName => variantName.isEmpty ? itemName : '$itemName ($variantName)';

  /// Short second line shown under the item name in the cart.
  String get detailLine {
    final parts = <String>[
      if (modifiers.isNotEmpty) modifiers.map((m) => m['name']).join(', '),
      if (notes.isNotEmpty) 'Note: $notes',
      if (guestLabel.isNotEmpty && guestLabel != 'Guest 1') guestLabel,
    ];
    return parts.join(' - ');
  }

  Map<String, dynamic> toOrderItem() => {
        'menu_item_id': menuItemId,
        'variant_id': variantId,
        'quantity': quantity,
        'modifier_ids': modifiers.map((m) => m['id']).toList(),
        'notes': notes,
        'guest_label': guestLabel,
      };

  String get signature =>
      '$menuItemId/$variantId/$quantity/${modifiers.map((m) => m['id']).join('+')}/$notes/$guestLabel';
}

/// A bill being built at the counter. Several can be open at once.
class DraftTicket {
  String label;
  String orderType = 'takeaway';
  String orderSource = 'counter';
  int? tableId;
  String tableLabel = '';
  int guestCount = 1;
  String serverNo = '';
  String punchComment = '';
  int? customerId;
  String customerName = '';
  String customerPhone = '';
  String deliveryAddress = '';
  String notes = '';
  String promoCode = '';
  int discountPaisa = 0;
  String discountReason = '';
  int redeemLoyaltyPoints = 0;
  final List<CartLine> lines = [];

  // Optional: when punching additional items onto an already-open order/table
  int? appendToOrderId;
  String appendToOrderNumber = '';

  // A payment attempt keeps its key (and the order it created) so that pressing
  // Retry never creates a second order. Any change to the cart starts a new attempt.
  String? attemptKey;
  String? attemptSignature;
  int? attemptOrderId;

  DraftTicket({required this.label});

  bool get isAppending => appendToOrderId != null;

  int get itemCount => lines.fold<int>(0, (s, l) => s + l.quantity);

  String get signature => [
        lines.map((l) => l.signature).join('|'),
        orderType,
        orderSource,
        tableId,
        appendToOrderId,
        guestCount,
        serverNo,
        punchComment,
        customerId,
        customerName,
        customerPhone,
        deliveryAddress,
        notes,
        promoCode,
        discountPaisa,
        discountReason,
        redeemLoyaltyPoints,
      ].join('#');
}

const Map<String, String> kOrderTypeLabels = {
  'dine_in': 'Dine-in',
  'takeaway': 'Takeaway',
  'pickup': 'Pickup',
  'delivery': 'Delivery',
};

/// Customer self-ordering is retired, so the till only offers these two sources.
const Map<String, String> kOrderSourceLabels = {
  'counter': 'Counter',
  'phone': 'Phone',
};
