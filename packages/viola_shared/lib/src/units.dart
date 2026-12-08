/// Measurement categories for café ingredients.
enum UnitCategory { mass, volume, count }

/// Canonical storage units:
/// - mass: `g` (grams)
/// - volume: `mL` (millilitres)
/// - count: `pcs` (pieces)
class UnitSpec {
  final String canonicalCode;
  final String displayName;
  final UnitCategory category;
  final double factorToBase;

  const UnitSpec({
    required this.canonicalCode,
    required this.displayName,
    required this.category,
    required this.factorToBase,
  });
}

class UnitConverter {
  static const Map<String, UnitSpec> _specs = {
    'g': UnitSpec(
      canonicalCode: 'g',
      displayName: 'Grams (g)',
      category: UnitCategory.mass,
      factorToBase: 1.0,
    ),
    'kg': UnitSpec(
      canonicalCode: 'kg',
      displayName: 'Kilograms (kg)',
      category: UnitCategory.mass,
      factorToBase: 1000.0,
    ),
    'ml': UnitSpec(
      canonicalCode: 'mL',
      displayName: 'Millilitres (mL)',
      category: UnitCategory.volume,
      factorToBase: 1.0,
    ),
    'l': UnitSpec(
      canonicalCode: 'L',
      displayName: 'Litres (L)',
      category: UnitCategory.volume,
      factorToBase: 1000.0,
    ),
    'pcs': UnitSpec(
      canonicalCode: 'pcs',
      displayName: 'Pieces (pcs)',
      category: UnitCategory.count,
      factorToBase: 1.0,
    ),
  };

  static const Map<String, String> _aliases = {
    'g': 'g',
    'gm': 'g',
    'gms': 'g',
    'gram': 'g',
    'grams': 'g',
    'kg': 'kg',
    'kgs': 'kg',
    'kilogram': 'kg',
    'kilograms': 'kg',
    'ml': 'ml',
    'millilitre': 'ml',
    'millilitres': 'ml',
    'milliliter': 'ml',
    'milliliters': 'ml',
    'l': 'l',
    'lt': 'l',
    'ltr': 'l',
    'litre': 'l',
    'litres': 'l',
    'liter': 'l',
    'liters': 'l',
    'pc': 'pcs',
    'pcs': 'pcs',
    'piece': 'pcs',
    'pieces': 'pcs',
    'unit': 'pcs',
    'units': 'pcs',
    'ea': 'pcs',
    'each': 'pcs',
  };

  static List<String> get supportedUnits => const ['g', 'kg', 'mL', 'L', 'pcs'];

  static UnitSpec? tryParse(String rawUnit) {
    final normalized = rawUnit.trim().toLowerCase();
    final key = _aliases[normalized];
    if (key == null) return null;
    return _specs[key];
  }

  static UnitSpec parse(String rawUnit) {
    final spec = tryParse(rawUnit);
    if (spec == null) {
      throw FormatException(
        'Invalid unit "$rawUnit". Supported units: ${supportedUnits.join(', ')}',
      );
    }
    return spec;
  }

  static String baseUnitFor(String rawUnit) {
    final spec = parse(rawUnit);
    switch (spec.category) {
      case UnitCategory.mass:
        return 'g';
      case UnitCategory.volume:
        return 'mL';
      case UnitCategory.count:
        return 'pcs';
    }
  }

  /// Converts [quantity] from [fromUnit] to [toUnit]. Throws [FormatException]
  /// if either unit is unknown or categories do not match (e.g. grams to litres).
  static double convert(double quantity, String fromUnit, String toUnit) {
    final from = parse(fromUnit);
    final to = parse(toUnit);
    if (from.category != to.category) {
      throw FormatException(
        'Cannot convert ${from.canonicalCode} (${from.category.name}) to ${to.canonicalCode} (${to.category.name})',
      );
    }
    final inBase = quantity * from.factorToBase;
    return inBase / to.factorToBase;
  }

  /// Converts [quantity] in [rawUnit] into canonical base units (`g`, `mL`, or `pcs`).
  static double toBase(double quantity, String rawUnit) {
    final spec = parse(rawUnit);
    return quantity * spec.factorToBase;
  }

  /// Formats a quantity in base units cleanly (e.g. 2500 mL -> "2.50 L", 600 mL -> "600 mL").
  static String formatFriendly(double quantityInBase, String baseUnit) {
    final spec = parse(baseUnit);
    if (spec.category == UnitCategory.mass && quantityInBase.abs() >= 1000) {
      return '${(quantityInBase / 1000).toStringAsFixed(2)} kg';
    }
    if (spec.category == UnitCategory.volume && quantityInBase.abs() >= 1000) {
      return '${(quantityInBase / 1000).toStringAsFixed(2)} L';
    }
    if (quantityInBase == quantityInBase.roundToDouble()) {
      return '${quantityInBase.toInt()} ${spec.canonicalCode}';
    }
    return '${quantityInBase.toStringAsFixed(2)} ${spec.canonicalCode}';
  }
}
