import 'package:postgres/postgres.dart';
import 'database.dart';

class OfficialMenuCategory {
  final String name;
  final int sortOrder;
  final String kitchenStation;
  const OfficialMenuCategory(this.name, this.sortOrder, this.kitchenStation);
}

class OfficialMenuVariant {
  final String name;
  final int priceDeltaPaisa;
  final bool isDefault;
  const OfficialMenuVariant(this.name, this.priceDeltaPaisa, {this.isDefault = false});
}

class OfficialMenuItem {
  final String categoryName;
  final String sku;
  final String name;
  final String description;
  final int basePricePaisa;
  final String kitchenStation;
  final bool isCombo;
  final List<OfficialMenuVariant> variants;
  final List<String> modifierNames;

  const OfficialMenuItem({
    required this.categoryName,
    required this.sku,
    required this.name,
    required this.description,
    required this.basePricePaisa,
    required this.kitchenStation,
    this.isCombo = false,
    this.variants = const [],
    this.modifierNames = const [],
  });
}

const _specialPizzaVariants = [
  OfficialMenuVariant('Medium', 0, isDefault: true), // Rs. 1,449
  OfficialMenuVariant('Large', 55000), // Rs. 1,999
  OfficialMenuVariant('Family', 175000), // Rs. 3,199
];

const _regularPizzaVariants = [
  OfficialMenuVariant('Medium', 0, isDefault: true), // Rs. 1,399
  OfficialMenuVariant('Large', 55000), // Rs. 1,949
  OfficialMenuVariant('Family', 160000), // Rs. 2,999
];

const _coffeeMods = ['Extra Espresso Shot', 'Oat Milk', 'Vanilla Syrup'];
const _kitchenCheeseMod = ['Extra Cheddar Cheese'];

/// Complete 26-category official Voila Cafe printed menu.
const List<OfficialMenuCategory> officialMenuCategories = [
  OfficialMenuCategory('Appetizers', 1, 'hot_kitchen'),
  OfficialMenuCategory('Soups', 2, 'hot_kitchen'),
  OfficialMenuCategory('Salads', 3, 'hot_kitchen'),
  OfficialMenuCategory('Sandwiches', 4, 'hot_kitchen'),
  OfficialMenuCategory('Peri Peri Chicken', 5, 'hot_kitchen'),
  OfficialMenuCategory('Wraps', 6, 'hot_kitchen'),
  OfficialMenuCategory('Pastas', 7, 'hot_kitchen'),
  OfficialMenuCategory('Fish & Seafood Special', 8, 'hot_kitchen'),
  OfficialMenuCategory('Chinese Cuisine', 9, 'hot_kitchen'),
  OfficialMenuCategory('Grilled Chicken', 10, 'hot_kitchen'),
  OfficialMenuCategory('Steaks', 11, 'hot_kitchen'),
  OfficialMenuCategory('Burgers', 12, 'hot_kitchen'),
  OfficialMenuCategory('Special Pizzas', 13, 'hot_kitchen'),
  OfficialMenuCategory('Pizzas', 14, 'hot_kitchen'),
  OfficialMenuCategory('Lemonades', 15, 'espresso_bar'),
  OfficialMenuCategory('Mojito', 16, 'espresso_bar'),
  OfficialMenuCategory('Smoothies', 17, 'espresso_bar'),
  OfficialMenuCategory('Soft Drinks', 18, 'espresso_bar'),
  OfficialMenuCategory('Shakes', 19, 'espresso_bar'),
  OfficialMenuCategory('Kunafa', 20, 'bakery'),
  OfficialMenuCategory('Desserts', 21, 'bakery'),
  OfficialMenuCategory('Tea', 22, 'espresso_bar'),
  OfficialMenuCategory('Iced Tea', 23, 'espresso_bar'),
  OfficialMenuCategory('Coffees', 24, 'espresso_bar'),
  OfficialMenuCategory('Cold Coffees', 25, 'espresso_bar'),
  OfficialMenuCategory('Hi-Tea Platter', 26, 'hot_kitchen'),
];

/// Complete 170-item official Voila Cafe printed menu with descriptions, sizes, and PKR prices (in paisa).
const List<OfficialMenuItem> officialMenuItems = [
  // ── 1. Appetizers (17 items) ──────────────────────────────────────────────
  OfficialMenuItem(
    categoryName: 'Appetizers',
    sku: 'APP-SKEWERS',
    name: 'Chicken Skewers',
    description: '8 Pieces Chicken Sticks With Voila Special Sauce',
    basePricePaisa: 84900,
    kitchenStation: 'hot_kitchen',
  ),
  OfficialMenuItem(
    categoryName: 'Appetizers',
    sku: 'APP-BBQ-WINGS',
    name: 'BBQ Wings',
    description: '6 Pieces BBQ Wings With Fries & Homemade BBQ Dip',
    basePricePaisa: 89900,
    kitchenStation: 'hot_kitchen',
  ),
  OfficialMenuItem(
    categoryName: 'Appetizers',
    sku: 'APP-HONEY-WINGS',
    name: 'Honey Wings',
    description: '6 Pieces Honey Wings With Fries & Honey Mustard Dip',
    basePricePaisa: 89900,
    kitchenStation: 'hot_kitchen',
  ),
  OfficialMenuItem(
    categoryName: 'Appetizers',
    sku: 'APP-WINGS-PLATTER',
    name: 'Wings Platter',
    description: '9 Pieces Wings Platter With 3 BBQ Wings, 3 Honey Wings, 3 Fried Wings, Fries & Buffalo/BBQ/Honey Mustard Dip',
    basePricePaisa: 129900,
    kitchenStation: 'hot_kitchen',
  ),
  OfficialMenuItem(
    categoryName: 'Appetizers',
    sku: 'APP-FRIES',
    name: 'French Fries',
    description: 'Golden, crispy French Fries crunchy outside & irresistibly savory with every bite',
    basePricePaisa: 84900,
    kitchenStation: 'hot_kitchen',
  ),
  OfficialMenuItem(
    categoryName: 'Appetizers',
    sku: 'APP-PIZZA-ROLL',
    name: 'Loaded Pizza Roll',
    description: 'Pizza Sauce, Chicken, Mushroom, Black Olives, Capsicums, Tomatoes, With Lots of Cheese',
    basePricePaisa: 99900,
    kitchenStation: 'hot_kitchen',
  ),
  OfficialMenuItem(
    categoryName: 'Appetizers',
    sku: 'APP-SPRING-ROLL',
    name: 'Spring Roll',
    description: 'Special Sauce, Chicken, Black Olives, Capsicums, Tomatoes, With Lots of Cheese',
    basePricePaisa: 84900,
    kitchenStation: 'hot_kitchen',
  ),
  OfficialMenuItem(
    categoryName: 'Appetizers',
    sku: 'APP-FATAYER',
    name: 'Chicken Cheese Fatayer',
    description: 'Homemade Sauce, Mix with Chicken & Veggies',
    basePricePaisa: 89900,
    kitchenStation: 'hot_kitchen',
  ),
  OfficialMenuItem(
    categoryName: 'Appetizers',
    sku: 'APP-FRIED-BASKET',
    name: 'Fried Chicken Basket',
    description: '4 Pieces of Fried Chicken Served With Fries & Homemade Sauce',
    basePricePaisa: 119900,
    kitchenStation: 'hot_kitchen',
  ),
  OfficialMenuItem(
    categoryName: 'Appetizers',
    sku: 'APP-VOILA-PLATTER',
    name: 'Voila Special Platter',
    description: 'Classic Cheesy Roll, 5 Pieces Baked Wings, Served With Fries & Homemade Sauce',
    basePricePaisa: 119900,
    kitchenStation: 'hot_kitchen',
  ),
  OfficialMenuItem(
    categoryName: 'Appetizers',
    sku: 'APP-MEAT-TRILOGY',
    name: 'Meat Trilogy',
    description: 'Fish & Chicken Strips With Fried Wings, Served With Fries & BBQ, Honey & Tartar Dips',
    basePricePaisa: 134900,
    kitchenStation: 'hot_kitchen',
  ),
  OfficialMenuItem(
    categoryName: 'Appetizers',
    sku: 'APP-STUFFED-STRIPS',
    name: 'Stuffed Chicken Strips',
    description: 'Stuffed With Cheese & Herbs Served With Fries & Honey Mustard Dip',
    basePricePaisa: 89900,
    kitchenStation: 'hot_kitchen',
  ),
  OfficialMenuItem(
    categoryName: 'Appetizers',
    sku: 'APP-FISH-STRIPS',
    name: 'Fish Strips',
    description: '6 Pieces Fish Strips With Fries & Tartar Dip',
    basePricePaisa: 84900,
    kitchenStation: 'hot_kitchen',
  ),
  OfficialMenuItem(
    categoryName: 'Appetizers',
    sku: 'APP-NACHOS',
    name: 'Chicken Nachos',
    description: 'With Grilled Chicken Chunks Served With Salsa, Sour Cream & Cheese Sauce',
    basePricePaisa: 79900,
    kitchenStation: 'hot_kitchen',
  ),
  OfficialMenuItem(
    categoryName: 'Appetizers',
    sku: 'APP-FRIES-PLATTER',
    name: 'Fries Platter',
    description: 'Onion Rings, Spicy Fries & French Fries With Garlic Mayo Dip',
    basePricePaisa: 69900,
    kitchenStation: 'hot_kitchen',
  ),
  OfficialMenuItem(
    categoryName: 'Appetizers',
    sku: 'APP-GARLIC-FRIES',
    name: 'Garlic Mayo Fries',
    description: 'Fries Served With Garlic Mayo Dip',
    basePricePaisa: 44900,
    kitchenStation: 'hot_kitchen',
  ),
  OfficialMenuItem(
    categoryName: 'Appetizers',
    sku: 'APP-LOADED-FRIES',
    name: 'Loaded Fries',
    description: 'French Fries Topped With Chicken Chunks, Pizza Sauce & Nacho Cheese',
    basePricePaisa: 84900,
    kitchenStation: 'hot_kitchen',
  ),

  // ── 2. Soups (6 items) ────────────────────────────────────────────────────
  OfficialMenuItem(
    categoryName: 'Soups',
    sku: 'SOUP-CORN',
    name: 'Chicken Corn Soup',
    description: 'Indulged with Chicken Stock, Nestled in a Bread Bowl',
    basePricePaisa: 74900,
    kitchenStation: 'hot_kitchen',
  ),
  OfficialMenuItem(
    categoryName: 'Soups',
    sku: 'SOUP-VOILA',
    name: 'Voila Special Soup',
    description: 'Classic Soup, Chicken, Beef, Prawn Chunks & Mild Spicy',
    basePricePaisa: 89900,
    kitchenStation: 'hot_kitchen',
  ),
  OfficialMenuItem(
    categoryName: 'Soups',
    sku: 'SOUP-MUSHROOM',
    name: 'Creamy Chicken Wild Mushroom',
    description: 'Thick & Creamy Chicken & Wild Mushroom Served in a Bread Bowl',
    basePricePaisa: 74900,
    kitchenStation: 'hot_kitchen',
  ),
  OfficialMenuItem(
    categoryName: 'Soups',
    sku: 'SOUP-19B',
    name: '19-B Soup',
    description: 'Classic 19-B Soup, Mix Vegetables & Chicken, Olives, Mushroom Mild Spicy',
    basePricePaisa: 89900,
    kitchenStation: 'hot_kitchen',
  ),
  OfficialMenuItem(
    categoryName: 'Soups',
    sku: 'SOUP-FAMILY',
    name: 'Family Soup (4 Persons)',
    description: 'Family-size soup bowl for 4 persons',
    basePricePaisa: 234900,
    kitchenStation: 'hot_kitchen',
  ),
  OfficialMenuItem(
    categoryName: 'Soups',
    sku: 'SOUP-HOTSOUR',
    name: 'Traditional Hot & Sour Soup',
    description: 'Hot & Spicy Soup With Chicken & Vegetables',
    basePricePaisa: 74900,
    kitchenStation: 'hot_kitchen',
  ),

  // ── 3. Salads (4 items) ───────────────────────────────────────────────────
  OfficialMenuItem(
    categoryName: 'Salads',
    sku: 'SAL-CHICK-NUTS',
    name: 'Chicken N Nuts Salad',
    description: 'Grilled chicken & fresh veggies tossed with premium nuts & our signature sauce, served with French & garlic bread rolls',
    basePricePaisa: 114900,
    kitchenStation: 'hot_kitchen',
  ),
  OfficialMenuItem(
    categoryName: 'Salads',
    sku: 'SAL-WALDORF',
    name: 'Waldorf Salad',
    description: 'Creamy Dressing With Mixed Fruits & Nuts',
    basePricePaisa: 99900,
    kitchenStation: 'hot_kitchen',
  ),
  OfficialMenuItem(
    categoryName: 'Salads',
    sku: 'SAL-CAESAR',
    name: 'Caesar Chicken Salad',
    description: 'Grilled Chicken Topped With Signature Caesar Dressing Served With Jalapenos, Olives & Garlic Bread Roll',
    basePricePaisa: 99900,
    kitchenStation: 'hot_kitchen',
  ),
  OfficialMenuItem(
    categoryName: 'Salads',
    sku: 'SAL-RUSSIAN',
    name: 'Russian Salad',
    description: 'Apples, Carrots, Potatoes, Green Peas With Special Sauce',
    basePricePaisa: 79900,
    kitchenStation: 'hot_kitchen',
  ),

  // ── 4. Sandwiches (4 items) ───────────────────────────────────────────────
  OfficialMenuItem(
    categoryName: 'Sandwiches',
    sku: 'KIT-PANINI',
    name: 'Panini',
    description: 'Warm, golden panini — crisp on the outside, oozing with melted cheese and savory fillings inside, served with fries & coleslaw',
    basePricePaisa: 94900,
    kitchenStation: 'hot_kitchen',
    modifierNames: _kitchenCheeseMod,
  ),
  OfficialMenuItem(
    categoryName: 'Sandwiches',
    sku: 'SND-CLUBHOUSE',
    name: 'Club House',
    description: 'Layered clubhouse sandwich toasted bread stacked with tender chicken, fresh veggies & creamy spreads, making every bite hearty and satisfying',
    basePricePaisa: 99900,
    kitchenStation: 'hot_kitchen',
    modifierNames: _kitchenCheeseMod,
  ),
  OfficialMenuItem(
    categoryName: 'Sandwiches',
    sku: 'SND-CHEESE-SUB',
    name: 'Cheese N Dip Sub',
    description: 'Fried Chicken Strips With Garlic Mayo Sauce, Cheese Dip, Coleslaw & Fries',
    basePricePaisa: 89900,
    kitchenStation: 'hot_kitchen',
    modifierNames: _kitchenCheeseMod,
  ),
  OfficialMenuItem(
    categoryName: 'Sandwiches',
    sku: 'SND-JALAPENO-CLUB',
    name: 'Classic Jalapeno Club',
    description: 'Traditional Grilled Chicken With Jalapeno Sauce',
    basePricePaisa: 99900,
    kitchenStation: 'hot_kitchen',
    modifierNames: _kitchenCheeseMod,
  ),

  // ── 5. Peri Peri Chicken (3 items) ────────────────────────────────────────
  OfficialMenuItem(
    categoryName: 'Peri Peri Chicken',
    sku: 'PERI-GARLIC',
    name: 'Garlic and Herbs',
    description: 'Steamed & Grilled Half Chicken Served With Sautéed Vegetables, Garlic Rice & Choice of One Side',
    basePricePaisa: 164900,
    kitchenStation: 'hot_kitchen',
  ),
  OfficialMenuItem(
    categoryName: 'Peri Peri Chicken',
    sku: 'PERI-HOT',
    name: 'Hot & Spicy',
    description: 'Steamed & Grilled Half Chicken Served With Sautéed Vegetables, Garlic Rice & Choice of One Side',
    basePricePaisa: 164900,
    kitchenStation: 'hot_kitchen',
  ),
  OfficialMenuItem(
    categoryName: 'Peri Peri Chicken',
    sku: 'PERI-MILD',
    name: 'Mild & Tangy',
    description: 'Steamed & Grilled Half Chicken Served With Sautéed Vegetables, Garlic Rice & Choice of One Side',
    basePricePaisa: 164900,
    kitchenStation: 'hot_kitchen',
  ),

  // ── 6. Wraps (3 items) ────────────────────────────────────────────────────
  OfficialMenuItem(
    categoryName: 'Wraps',
    sku: 'WRP-CRISPY',
    name: 'Crispy Crunch',
    description: 'Stuffed Crispy Fried Chicken Wrapped in a tortilla smothered with Honey Mustard sauce Served With Fries & Coleslaw',
    basePricePaisa: 84900,
    kitchenStation: 'hot_kitchen',
  ),
  OfficialMenuItem(
    categoryName: 'Wraps',
    sku: 'WRP-CLASSIC',
    name: 'Classic Wrap',
    description: 'Chicken Chunks wrapped & smothered in Voila Special Sauce, Fries & Coleslaw',
    basePricePaisa: 84900,
    kitchenStation: 'hot_kitchen',
  ),
  OfficialMenuItem(
    categoryName: 'Wraps',
    sku: 'WRP-MEXICAN',
    name: 'Mexican Jalapeno',
    description: 'Grilled Chicken Wrapped in a tortilla Served With Garlic Mayo & Assorted Vegetables, Sided by Fries & Coleslaw',
    basePricePaisa: 84900,
    kitchenStation: 'hot_kitchen',
  ),

  // ── 7. Pastas (8 items) ───────────────────────────────────────────────────
  OfficialMenuItem(
    categoryName: 'Pastas',
    sku: 'PAS-BREAD-CHEESY',
    name: 'Bread Bowl Cheesy Pasta',
    description: 'Bread Bowl Cheesy Pasta a Combination of Grilled Chicken & Cheese With Homemade Sauce',
    basePricePaisa: 114900,
    kitchenStation: 'hot_kitchen',
  ),
  OfficialMenuItem(
    categoryName: 'Pastas',
    sku: 'PAS-LASAGNA',
    name: 'Chicken Mushroom Lasagna',
    description: 'Creamy Mushroom Sauce layered with Chicken & Served With Bread Roll',
    basePricePaisa: 134900,
    kitchenStation: 'hot_kitchen',
  ),
  OfficialMenuItem(
    categoryName: 'Pastas',
    sku: 'PAS-PARMESAN',
    name: 'Chicken Parmesan',
    description: 'Crumbled Fried Chicken Breast Topped With Parmesan Cheese Served With Creamy Penne Pasta & Bread Roll',
    basePricePaisa: 139900,
    kitchenStation: 'hot_kitchen',
  ),
  OfficialMenuItem(
    categoryName: 'Pastas',
    sku: 'PAS-SPICY-PARM',
    name: 'Spicy Chicken Parmesan',
    description: 'Fried Chicken Breast With Spicy Parmesan',
    basePricePaisa: 134900,
    kitchenStation: 'hot_kitchen',
  ),
  OfficialMenuItem(
    categoryName: 'Pastas',
    sku: 'PAS-VOILA-SPICY',
    name: 'Voila Spicy Pasta',
    description: 'Creamy Spicy Sauce, Black Olives & Mushrooms, Pan Fried Chicken',
    basePricePaisa: 139900,
    kitchenStation: 'hot_kitchen',
  ),
  OfficialMenuItem(
    categoryName: 'Pastas',
    sku: 'PAS-CRUNCHY',
    name: 'Crunchy Pasta',
    description: 'Macaroni Pasta Served With Cheese & Crispy Chicken Chunks',
    basePricePaisa: 134900,
    kitchenStation: 'hot_kitchen',
  ),
  OfficialMenuItem(
    categoryName: 'Pastas',
    sku: 'PAS-FETTUCCINE',
    name: 'Chicken Fettuccine',
    description: 'Fettuccine With Grilled Chicken in white Sauce Served With Garlic Bread Roll',
    basePricePaisa: 134900,
    kitchenStation: 'hot_kitchen',
  ),
  OfficialMenuItem(
    categoryName: 'Pastas',
    sku: 'PAS-BREAD-MOROCCAN',
    name: 'Bread Bowl Moroccan Pasta',
    description: 'Combination of Grilled Chicken & Cheese With Moroccan Sauce',
    basePricePaisa: 114900,
    kitchenStation: 'hot_kitchen',
  ),

  // ── 8. Fish & Seafood Special (7 items) ───────────────────────────────────
  OfficialMenuItem(
    categoryName: 'Fish & Seafood Special',
    sku: 'SEA-SESAME-FISH',
    name: 'Sesame Fried Fish',
    description: '6 Pieces Fish, Served With Fries Voila Special Sauce',
    basePricePaisa: 114900,
    kitchenStation: 'hot_kitchen',
  ),
  OfficialMenuItem(
    categoryName: 'Fish & Seafood Special',
    sku: 'SEA-VEG-PRAWN',
    name: 'Vegetable Prawn',
    description: 'Vegetable Spicy Prawn Served With Rice',
    basePricePaisa: 139900,
    kitchenStation: 'hot_kitchen',
  ),
  OfficialMenuItem(
    categoryName: 'Fish & Seafood Special',
    sku: 'SEA-VOILA-FISH',
    name: 'Voila Special Fish',
    description: 'Mild Spicy Grilled Fish, Veggies Served With Voila Special Sauce',
    basePricePaisa: 139900,
    kitchenStation: 'hot_kitchen',
  ),
  OfficialMenuItem(
    categoryName: 'Fish & Seafood Special',
    sku: 'SEA-MEXICAN-FISH',
    name: 'Mexican Fish',
    description: 'Grilled Fish Fillets Topped with Mexican Sauce',
    basePricePaisa: 139900,
    kitchenStation: 'hot_kitchen',
  ),
  OfficialMenuItem(
    categoryName: 'Fish & Seafood Special',
    sku: 'SEA-FRIED-PRAWN',
    name: 'Fried Prawn',
    description: '5 Pieces of Fried Prawn, Served With Vegetables, Fries & Homemade Sauce',
    basePricePaisa: 129900,
    kitchenStation: 'hot_kitchen',
  ),
  OfficialMenuItem(
    categoryName: 'Fish & Seafood Special',
    sku: 'SEA-FISH-CHIPS',
    name: "Fish'n Chips",
    description: 'Grilled Fish Fillets Topped With Tartar Sauce',
    basePricePaisa: 134900,
    kitchenStation: 'hot_kitchen',
  ),
  OfficialMenuItem(
    categoryName: 'Fish & Seafood Special',
    sku: 'SEA-MOROCCAN-FISH',
    name: 'Moroccan Fish',
    description: 'Grilled Fish Fillets Topped With Moroccan Sauce',
    basePricePaisa: 134900,
    kitchenStation: 'hot_kitchen',
  ),

  // ── 9. Chinese Cuisine (8 items) ──────────────────────────────────────────
  OfficialMenuItem(
    categoryName: 'Chinese Cuisine',
    sku: 'CHN-MANCHURIAN',
    name: 'Chicken Manchurian',
    description: 'Fried Chicken, Tomatoes, Onions, Signature Sauce Served With Rice',
    basePricePaisa: 104900,
    kitchenStation: 'hot_kitchen',
  ),
  OfficialMenuItem(
    categoryName: 'Chinese Cuisine',
    sku: 'CHN-CASHEW',
    name: 'Chicken Cashew Nut',
    description: 'Fried Chicken, Cashew Nuts',
    basePricePaisa: 119900,
    kitchenStation: 'hot_kitchen',
  ),
  OfficialMenuItem(
    categoryName: 'Chinese Cuisine',
    sku: 'CHN-CHICK-CHILLI',
    name: 'Chicken Chilli Dry',
    description: 'Stir Fried Chicken, Capsicums, Green Onions, Green Chilies Served With Egg Fried Rice',
    basePricePaisa: 109900,
    kitchenStation: 'hot_kitchen',
  ),
  OfficialMenuItem(
    categoryName: 'Chinese Cuisine',
    sku: 'CHN-CHICK-RICE',
    name: 'Chicken Fried Rice',
    description: 'Rice Served With Vegetables & Chicken Chunks',
    basePricePaisa: 79900,
    kitchenStation: 'hot_kitchen',
  ),
  OfficialMenuItem(
    categoryName: 'Chinese Cuisine',
    sku: 'CHN-BEEF-CHILLI',
    name: 'Beef Chilli Dry',
    description: 'Stir Fried Beef, Capsicums, Green Onions, Green Chilies Served With Egg Fried Rice',
    basePricePaisa: 124900,
    kitchenStation: 'hot_kitchen',
  ),
  OfficialMenuItem(
    categoryName: 'Chinese Cuisine',
    sku: 'CHN-EGG-RICE',
    name: 'Egg Fried Rice',
    description: 'Rice Served With Vegetables & An Egg',
    basePricePaisa: 119900,
    kitchenStation: 'hot_kitchen',
  ),
  OfficialMenuItem(
    categoryName: 'Chinese Cuisine',
    sku: 'CHN-CHOWMEIN',
    name: 'Special Chowmein',
    description: 'Homemade Noodles, Capsicums, Onions, Chicken & Spice',
    basePricePaisa: 109900,
    kitchenStation: 'hot_kitchen',
  ),
  OfficialMenuItem(
    categoryName: 'Chinese Cuisine',
    sku: 'CHN-STIR-FRIED',
    name: 'Stir-Fried Chicken',
    description: 'Premium Slice Chicken With Bell Peppers, Stir Fried Rice',
    basePricePaisa: 139900,
    kitchenStation: 'hot_kitchen',
  ),

  // ── 10. Grilled Chicken (12 items) ────────────────────────────────────────
  OfficialMenuItem(
    categoryName: 'Grilled Chicken',
    sku: 'GRL-TWIN',
    name: 'Twin Chicken',
    description: '2 Pieces Grilled Chicken, Twin Sauce, Served with Vegetables & Fries',
    basePricePaisa: 164900,
    kitchenStation: 'hot_kitchen',
  ),
  OfficialMenuItem(
    categoryName: 'Grilled Chicken',
    sku: 'GRL-CLASSIC-MOROCCAN',
    name: 'Classic Moroccan',
    description: 'Grilled Chicken Fillets Topped With Sparkling Moroccan Sauce, Served With Choice of Mashed Potato/Fries/Baked Potato & Fresh Salad',
    basePricePaisa: 164900,
    kitchenStation: 'hot_kitchen',
  ),
  OfficialMenuItem(
    categoryName: 'Grilled Chicken',
    sku: 'GRL-MEXICAN-FLAME',
    name: 'Mexican Flame',
    description: 'Grilled Chicken Fillets Topped With Hot & Spicy Mexican Sauce',
    basePricePaisa: 144900,
    kitchenStation: 'hot_kitchen',
  ),
  OfficialMenuItem(
    categoryName: 'Grilled Chicken',
    sku: 'GRL-TARRAGON',
    name: 'Tarragon Chicken',
    description: 'Grilled Chicken Fillets Topped With Tarragon Sauce',
    basePricePaisa: 144900,
    kitchenStation: 'hot_kitchen',
  ),
  OfficialMenuItem(
    categoryName: 'Grilled Chicken',
    sku: 'GRL-VINTAGE-TARRAGON',
    name: 'Vintage Tarragon',
    description: 'Authentic Vintage Tarragon Sauce Over Grilled Chicken Fillets, Served With Choice of Mashed Potato/Fries/Baked Potato & Fresh Salad',
    basePricePaisa: 164900,
    kitchenStation: 'hot_kitchen',
  ),
  OfficialMenuItem(
    categoryName: 'Grilled Chicken',
    sku: 'GRL-BLACK-PEPPER',
    name: 'Black Pepper Chicken',
    description: 'Grilled Chicken Fillets Topped With Black Pepper Sauce',
    basePricePaisa: 144900,
    kitchenStation: 'hot_kitchen',
  ),
  OfficialMenuItem(
    categoryName: 'Grilled Chicken',
    sku: 'GRL-MUSHROOM',
    name: 'Mushroom With Grilled Chicken',
    description: 'Grilled Chicken Fillets Topped With Mushroom Sauce',
    basePricePaisa: 144900,
    kitchenStation: 'hot_kitchen',
  ),
  OfficialMenuItem(
    categoryName: 'Grilled Chicken',
    sku: 'GRL-MOROCCAN-DELIGHT',
    name: 'Moroccan Delight',
    description: 'Grilled Chicken Fillets Topped With Moroccan Sauce',
    basePricePaisa: 144900,
    kitchenStation: 'hot_kitchen',
  ),
  OfficialMenuItem(
    categoryName: 'Grilled Chicken',
    sku: 'GRL-VOILA-SPECIAL',
    name: 'Voila Special Grilled Chicken',
    description: 'Grilled Chicken Fillets Topped With Voila Special Sauce',
    basePricePaisa: 144900,
    kitchenStation: 'hot_kitchen',
  ),
  OfficialMenuItem(
    categoryName: 'Grilled Chicken',
    sku: 'GRL-SUPREME',
    name: 'Supreme Chicken',
    description: 'Fried Fillet Chicken With Veggies & Cheesy Sauce',
    basePricePaisa: 144900,
    kitchenStation: 'hot_kitchen',
  ),
  OfficialMenuItem(
    categoryName: 'Grilled Chicken',
    sku: 'GRL-CHEF-SPECIAL',
    name: 'Chef Special Chicken',
    description: 'Grilled Chicken With Homemade Sauce, Sauteed Vegetables & Fries',
    basePricePaisa: 184900,
    kitchenStation: 'hot_kitchen',
  ),
  OfficialMenuItem(
    categoryName: 'Grilled Chicken',
    sku: 'GRL-STUFFED-BITES',
    name: 'Stuffed Chicken Bites',
    description: 'Fried Chicken With Cheese, Vegetables & Fries',
    basePricePaisa: 144900,
    kitchenStation: 'hot_kitchen',
  ),

  // ── 11. Steaks (11 items — Herbs Infused In Olive Oil) ────────────────────
  OfficialMenuItem(
    categoryName: 'Steaks',
    sku: 'STK-BLACK-PEPPER',
    name: 'Black Pepper Steak',
    description: 'Undercut Beef Steak Marinated With Olive Oil With Oregano, Parsley & Thyme Herbs, Served With Sautéed Vegetables & Choice of Mashed Potatoes/Fries/Baked Potatoes, Garlic Rice, Black Pepper Sauce',
    basePricePaisa: 254900,
    kitchenStation: 'hot_kitchen',
  ),
  OfficialMenuItem(
    categoryName: 'Steaks',
    sku: 'STK-GREEK-BEEF',
    name: 'Greek Beef Steak',
    description: 'Beef Undercut Slice, Homemade Greek Sauce, Vegetable & Fries',
    basePricePaisa: 279900,
    kitchenStation: 'hot_kitchen',
  ),
  OfficialMenuItem(
    categoryName: 'Steaks',
    sku: 'STK-VOILA-SPECIAL',
    name: 'Voila Special Steak',
    description: 'Undercut Beef Steak Marinated With Olive Oil With Oregano, Parsley & Thyme Herbs, Served With Sautéed Vegetables & Choice of Mashed Potatoes/Fries/Baked Potatoes, Garlic Rice, Special Sauce',
    basePricePaisa: 259900,
    kitchenStation: 'hot_kitchen',
  ),
  OfficialMenuItem(
    categoryName: 'Steaks',
    sku: 'STK-SPECIAL-BOARD',
    name: 'Special Steak Board',
    description: 'Undercut Fillets, Potato Veggies, Grilled Vegetables, Roasted Garlic & Jalapeno Creamy Sauce',
    basePricePaisa: 279900,
    kitchenStation: 'hot_kitchen',
  ),
  OfficialMenuItem(
    categoryName: 'Steaks',
    sku: 'STK-BEEF-TARRAGON',
    name: 'Beef Tarragon Steak',
    description: 'Undercut Beef Steak Marinated With Olive Oil With Oregano, Parsley & Thyme Herbs, Served With Sautéed Vegetables & Choice of Mashed Potatoes/Fries/Baked Potatoes, Garlic Rice, Creamy Tarragon Sauce',
    basePricePaisa: 254900,
    kitchenStation: 'hot_kitchen',
  ),
  OfficialMenuItem(
    categoryName: 'Steaks',
    sku: 'STK-CHEF-SPECIAL',
    name: 'Chef Special Steak',
    description: 'Beef Undercut Fillet, Homemade Special Sauce, Vegetable & Fries',
    basePricePaisa: 289900,
    kitchenStation: 'hot_kitchen',
  ),
  OfficialMenuItem(
    categoryName: 'Steaks',
    sku: 'STK-BEEF-MOROCCAN',
    name: 'Beef Moroccan Steak',
    description: 'Undercut Beef Steak Marinated With Olive Oil With Oregano, Parsley & Thyme Herbs, Served With Sautéed Vegetables & Choice of Mashed Potatoes/Fries/Baked Potatoes, Garlic Rice, Moroccan Sauce',
    basePricePaisa: 254900,
    kitchenStation: 'hot_kitchen',
  ),
  OfficialMenuItem(
    categoryName: 'Steaks',
    sku: 'STK-AMERICAN',
    name: 'American Steak',
    description: 'Undercut Beef Steak Marinated With Olive Oil With Oregano, Parsley & Thyme Herbs, Served With Sautéed Vegetables & Choice of Mashed Potatoes/Fries/Baked Potatoes, Garlic Rice, Spicy American Sauce',
    basePricePaisa: 254900,
    kitchenStation: 'hot_kitchen',
  ),
  OfficialMenuItem(
    categoryName: 'Steaks',
    sku: 'STK-MUSHROOM',
    name: 'Mushroom Steak',
    description: 'Undercut Beef Steak Marinated With Olive Oil With Oregano, Parsley & Thyme Herbs, Served With Sautéed Vegetables & Choice of Mashed Potatoes/Fries/Baked Potatoes, Garlic Rice, Creamy Mushrooms Sauce',
    basePricePaisa: 254900,
    kitchenStation: 'hot_kitchen',
  ),
  OfficialMenuItem(
    categoryName: 'Steaks',
    sku: 'STK-TOMAHAWK',
    name: 'Tomahawk Special Steak',
    description: 'Served With Grilled Vegetable, Mashed Potatoes & Homemade Special Sauce',
    basePricePaisa: 339900,
    kitchenStation: 'hot_kitchen',
  ),
  OfficialMenuItem(
    categoryName: 'Steaks',
    sku: 'STK-TBONE',
    name: 'T-Bone Steak',
    description: 'T-Bone Steak, Salt, Black Pepper, Garlic, Rosemary, Bone Marrow, Butter & Olive Oil. Served with Sautéed Vegetables, Roasted Potatoes, Fresh Salad & Signature Sauce.',
    basePricePaisa: 350000,
    kitchenStation: 'hot_kitchen',
  ),

  // ── 12. Burgers (9 items) ─────────────────────────────────────────────────
  OfficialMenuItem(
    categoryName: 'Burgers',
    sku: 'BRG-ZING',
    name: 'Zing Burger',
    description: 'Fried Chicken, Homemade Sauce & Fries',
    basePricePaisa: 74900,
    kitchenStation: 'hot_kitchen',
    modifierNames: _kitchenCheeseMod,
  ),
  OfficialMenuItem(
    categoryName: 'Burgers',
    sku: 'BRG-CALIFORNIA',
    name: 'California Crispy',
    description: 'Crumbled Fried Chicken Fillet With Garlic Mayo Sauce',
    basePricePaisa: 99900,
    kitchenStation: 'hot_kitchen',
    modifierNames: _kitchenCheeseMod,
  ),
  OfficialMenuItem(
    categoryName: 'Burgers',
    sku: 'BRG-VOILA-SIG',
    name: 'Voila Signature Burger',
    description: 'Premium Beef Undercut, Cheese Slice & Fries With Homemade Sauce',
    basePricePaisa: 119900,
    kitchenStation: 'hot_kitchen',
    modifierNames: _kitchenCheeseMod,
  ),
  OfficialMenuItem(
    categoryName: 'Burgers',
    sku: 'BRG-SMOKEHOUSE',
    name: 'Smoke House Classic',
    description: 'Grilled Chicken Fillet With Homemade BBQ Sauce',
    basePricePaisa: 89900,
    kitchenStation: 'hot_kitchen',
    modifierNames: _kitchenCheeseMod,
  ),
  OfficialMenuItem(
    categoryName: 'Burgers',
    sku: 'BRG-DBL-SMOKY',
    name: 'Double Smoky Beef Blast',
    description: 'Premium Beef Double Patty, Cooked Medium Well, With Jalapenos & Homemade Special Sauce',
    basePricePaisa: 144900,
    kitchenStation: 'hot_kitchen',
    modifierNames: _kitchenCheeseMod,
  ),
  OfficialMenuItem(
    categoryName: 'Burgers',
    sku: 'BRG-SMOKY-BEEF',
    name: 'Smoky Beef Blast',
    description: 'Premium Beef Grilled With Jalapenos & Homemade Special Sauce',
    basePricePaisa: 109900,
    kitchenStation: 'hot_kitchen',
    modifierNames: _kitchenCheeseMod,
  ),
  OfficialMenuItem(
    categoryName: 'Burgers',
    sku: 'BRG-DBL-TAKER',
    name: 'Double Taker',
    description: '2 Pcs Grilled Chicken Fillets Served With Homemade Special Sauce',
    basePricePaisa: 129900,
    kitchenStation: 'hot_kitchen',
    modifierNames: _kitchenCheeseMod,
  ),
  OfficialMenuItem(
    categoryName: 'Burgers',
    sku: 'BRG-OCEAN-ROYAL',
    name: 'Ocean Royal',
    description: 'Fried crumbled Fish Fillet, Slice of Cheese With Homemade Tartar Sauce',
    basePricePaisa: 89900,
    kitchenStation: 'hot_kitchen',
    modifierNames: _kitchenCheeseMod,
  ),
  OfficialMenuItem(
    categoryName: 'Burgers',
    sku: 'BRG-ANGRY-BEEF',
    name: 'Angry Beef Burger',
    description: 'Spicy Grilled Premium Beef Patty & Wild Button Mushrooms',
    basePricePaisa: 109900,
    kitchenStation: 'hot_kitchen',
    modifierNames: _kitchenCheeseMod,
  ),

  // ── 13. Special Pizzas (6 items: Medium Rs.1,449 / Large Rs.1,999 / Family Rs.3,199) ─
  OfficialMenuItem(
    categoryName: 'Special Pizzas',
    sku: 'SPZ-CROWN',
    name: 'Crown Crust',
    description: 'Voila Special Sauce, Cheese, Onions, Capsicums, Black Olives & Tomatoes',
    basePricePaisa: 144900,
    kitchenStation: 'hot_kitchen',
    variants: _specialPizzaVariants,
    modifierNames: _kitchenCheeseMod,
  ),
  OfficialMenuItem(
    categoryName: 'Special Pizzas',
    sku: 'SPZ-DIAMOND',
    name: 'Diamond Crust',
    description: 'Voila Special Sauce, Cheese, Onions, Capsicums, Black Olives & Tomatoes',
    basePricePaisa: 144900,
    kitchenStation: 'hot_kitchen',
    variants: _specialPizzaVariants,
    modifierNames: _kitchenCheeseMod,
  ),
  OfficialMenuItem(
    categoryName: 'Special Pizzas',
    sku: 'SPZ-STUFFED-CHEESE',
    name: 'Stuffed Cheese Crust',
    description: 'Cheese Stuffed With Red Sauce, Chicken, Mushrooms & Veggies',
    basePricePaisa: 144900,
    kitchenStation: 'hot_kitchen',
    variants: _specialPizzaVariants,
    modifierNames: _kitchenCheeseMod,
  ),
  OfficialMenuItem(
    categoryName: 'Special Pizzas',
    sku: 'SPZ-STUFFED-KABAB',
    name: 'Stuffed Kabab Crust',
    description: 'Pizza Sauce, Tomatoes, Capsicums, Olives',
    basePricePaisa: 144900,
    kitchenStation: 'hot_kitchen',
    variants: _specialPizzaVariants,
    modifierNames: _kitchenCheeseMod,
  ),
  OfficialMenuItem(
    categoryName: 'Special Pizzas',
    sku: 'SPZ-CHICK-EXTREME',
    name: 'Chicken Extreme',
    description: 'Red Sauce, Lots of Chicken, Mushrooms, Black Olives & Cheese',
    basePricePaisa: 144900,
    kitchenStation: 'hot_kitchen',
    variants: _specialPizzaVariants,
    modifierNames: _kitchenCheeseMod,
  ),
  OfficialMenuItem(
    categoryName: 'Special Pizzas',
    sku: 'SPZ-SPIRAL',
    name: 'Spiral Crust Pizza',
    description: 'Pizza Sauce, Tomatoes, Capsicums, Olives',
    basePricePaisa: 144900,
    kitchenStation: 'hot_kitchen',
    variants: _specialPizzaVariants,
    modifierNames: _kitchenCheeseMod,
  ),

  // ── 14. Pizzas (11 items: Medium Rs.1,399 / Large Rs.1,949 / Family Rs.2,999) ─
  OfficialMenuItem(
    categoryName: 'Pizzas',
    sku: 'PIZ-CHEESE-LOVER',
    name: 'Cheese Lover Pizza',
    description: 'Red Sauce, Lots Of Cheese Cheddar + Mozzarella',
    basePricePaisa: 139900,
    kitchenStation: 'hot_kitchen',
    variants: _regularPizzaVariants,
    modifierNames: _kitchenCheeseMod,
  ),
  OfficialMenuItem(
    categoryName: 'Pizzas',
    sku: 'PIZ-FAJITA',
    name: 'Chicken Fajita',
    description: 'Pizza Sauce, Fajita Chicken, Capsicums, Mushrooms, Cheese',
    basePricePaisa: 139900,
    kitchenStation: 'hot_kitchen',
    variants: _regularPizzaVariants,
    modifierNames: _kitchenCheeseMod,
  ),
  OfficialMenuItem(
    categoryName: 'Pizzas',
    sku: 'PIZ-TIKKA',
    name: 'Chicken Tikka Pizza',
    description: 'Pizza Sauce, Tikka Chicken, Onions, Black Olives, Cheese',
    basePricePaisa: 139900,
    kitchenStation: 'hot_kitchen',
    variants: _regularPizzaVariants,
    modifierNames: _kitchenCheeseMod,
  ),
  OfficialMenuItem(
    categoryName: 'Pizzas',
    sku: 'PIZ-PEPPERONI',
    name: 'Pepperoni Cheese Pizza',
    description: 'Pizza Sauce, Cheese, Pepperoni',
    basePricePaisa: 139900,
    kitchenStation: 'hot_kitchen',
    variants: _regularPizzaVariants,
    modifierNames: _kitchenCheeseMod,
  ),
  OfficialMenuItem(
    categoryName: 'Pizzas',
    sku: 'PIZ-CALZONE',
    name: 'Calzone Pizza',
    description: 'Sauce, Chicken, Cheese, Olives, Capsicums',
    basePricePaisa: 139900,
    kitchenStation: 'hot_kitchen',
    variants: _regularPizzaVariants,
    modifierNames: _kitchenCheeseMod,
  ),
  OfficialMenuItem(
    categoryName: 'Pizzas',
    sku: 'PIZ-RING-STICK',
    name: 'Ring Chicken Cheese Stick Pizza',
    description: 'Chicken, Cheese, Capsicums, Tomatoes, Mushrooms, Fries & Homemade Sauce',
    basePricePaisa: 139900,
    kitchenStation: 'hot_kitchen',
    variants: _regularPizzaVariants,
    modifierNames: _kitchenCheeseMod,
  ),
  OfficialMenuItem(
    categoryName: 'Pizzas',
    sku: 'PIZ-SUPREME',
    name: 'Chicken Supreme',
    description: 'Red Sauce, Chicken, Mushrooms, Olives, Jalapenos, Cheese',
    basePricePaisa: 139900,
    kitchenStation: 'hot_kitchen',
    variants: _regularPizzaVariants,
    modifierNames: _kitchenCheeseMod,
  ),
  OfficialMenuItem(
    categoryName: 'Pizzas',
    sku: 'PIZ-MALAI',
    name: 'Chicken Malai',
    description: 'Creamy Sauce, Malai Chicken, Mozzarella Cheese',
    basePricePaisa: 139900,
    kitchenStation: 'hot_kitchen',
    variants: _regularPizzaVariants,
    modifierNames: _kitchenCheeseMod,
  ),
  OfficialMenuItem(
    categoryName: 'Pizzas',
    sku: 'PIZ-CREAMY-TIKKA',
    name: 'Creamy Tikka Pizza',
    description: 'Creamy Sauce with Creamy Chicken Tikka, Cheese, Capsicums, Onions & Black Olives',
    basePricePaisa: 139900,
    kitchenStation: 'hot_kitchen',
    variants: _regularPizzaVariants,
    modifierNames: _kitchenCheeseMod,
  ),
  OfficialMenuItem(
    categoryName: 'Pizzas',
    sku: 'PIZ-HOT-SPICY',
    name: 'Hot & Spicy Pizza',
    description: 'Red Spicy Sauce, Spicy Chicken, Cheese, Jalapenos, Olives',
    basePricePaisa: 139900,
    kitchenStation: 'hot_kitchen',
    variants: _regularPizzaVariants,
    modifierNames: _kitchenCheeseMod,
  ),
  OfficialMenuItem(
    categoryName: 'Pizzas',
    sku: 'PIZ-TANDOORI',
    name: 'Tandoori Chicken Pizza',
    description: 'Chicken, Cheese, Mushrooms, Capsicums, Black Olives & Sauces',
    basePricePaisa: 139900,
    kitchenStation: 'hot_kitchen',
    variants: _regularPizzaVariants,
    modifierNames: _kitchenCheeseMod,
  ),

  // ── 15. Lemonades (8 items) ───────────────────────────────────────────────
  OfficialMenuItem(
    categoryName: 'Lemonades',
    sku: 'LEM-STRAWBERRY',
    name: 'Strawberry Lemonade',
    description: 'Fresh chilled strawberry lemonade',
    basePricePaisa: 49900,
    kitchenStation: 'espresso_bar',
  ),
  OfficialMenuItem(
    categoryName: 'Lemonades',
    sku: 'LEM-MINT-MARG',
    name: 'Mint Margarita Lemonade',
    description: 'Refreshing blended mint margarita lemonade',
    basePricePaisa: 49900,
    kitchenStation: 'espresso_bar',
  ),
  OfficialMenuItem(
    categoryName: 'Lemonades',
    sku: 'LEM-BLUEBERRY',
    name: 'Blueberry Lemonade',
    description: 'Chilled blueberry citrus lemonade',
    basePricePaisa: 49900,
    kitchenStation: 'espresso_bar',
  ),
  OfficialMenuItem(
    categoryName: 'Lemonades',
    sku: 'LEM-MANGO',
    name: 'Mango Lemonade',
    description: 'Chilled mango lemonade',
    basePricePaisa: 49900,
    kitchenStation: 'espresso_bar',
  ),
  OfficialMenuItem(
    categoryName: 'Lemonades',
    sku: 'LEM-BASIL',
    name: 'Basil Lemonade',
    description: 'Fresh basil citrus lemonade',
    basePricePaisa: 49900,
    kitchenStation: 'espresso_bar',
  ),
  OfficialMenuItem(
    categoryName: 'Lemonades',
    sku: 'LEM-CUCUMBER',
    name: 'Cucumber Lemonade',
    description: 'Crisp cucumber citrus lemonade',
    basePricePaisa: 49900,
    kitchenStation: 'espresso_bar',
  ),
  OfficialMenuItem(
    categoryName: 'Lemonades',
    sku: 'LEM-PINEAPPLE',
    name: 'Pineapple Ginger Mint Lemonade',
    description: 'Pineapple, ginger & fresh mint lemonade',
    basePricePaisa: 49900,
    kitchenStation: 'espresso_bar',
  ),
  OfficialMenuItem(
    categoryName: 'Lemonades',
    sku: 'LEM-PEACH',
    name: 'Peach Lemonade',
    description: 'Chilled peach lemonade',
    basePricePaisa: 49900,
    kitchenStation: 'espresso_bar',
  ),

  // ── 16. Mojito (3 items) ──────────────────────────────────────────────────
  OfficialMenuItem(
    categoryName: 'Mojito',
    sku: 'MOJ-STRAWBERRY',
    name: 'Strawberry Mojito',
    description: 'Chilled strawberry mint mojito',
    basePricePaisa: 49900,
    kitchenStation: 'espresso_bar',
  ),
  OfficialMenuItem(
    categoryName: 'Mojito',
    sku: 'MOJ-BLUEBERRY',
    name: 'Blueberry Mojito',
    description: 'Chilled blueberry mint mojito',
    basePricePaisa: 49900,
    kitchenStation: 'espresso_bar',
  ),
  OfficialMenuItem(
    categoryName: 'Mojito',
    sku: 'MOJ-BLUE-LAGOON',
    name: 'Blue Lagoon Mojito',
    description: 'Sparkling blue lagoon citrus mojito',
    basePricePaisa: 49900,
    kitchenStation: 'espresso_bar',
  ),

  // ── 17. Smoothies (4 items) ───────────────────────────────────────────────
  OfficialMenuItem(
    categoryName: 'Smoothies',
    sku: 'SMO-STRAWBERRY',
    name: 'Strawberry Smoothie',
    description: 'Thick chilled strawberry smoothie',
    basePricePaisa: 59900,
    kitchenStation: 'espresso_bar',
  ),
  OfficialMenuItem(
    categoryName: 'Smoothies',
    sku: 'SMO-MANGO',
    name: 'Mango Smoothie',
    description: 'Thick chilled mango smoothie',
    basePricePaisa: 59900,
    kitchenStation: 'espresso_bar',
  ),
  OfficialMenuItem(
    categoryName: 'Smoothies',
    sku: 'SMO-BLUEBERRY',
    name: 'Blueberry Smoothie',
    description: 'Thick chilled blueberry smoothie',
    basePricePaisa: 59900,
    kitchenStation: 'espresso_bar',
  ),
  OfficialMenuItem(
    categoryName: 'Smoothies',
    sku: 'SMO-PINA-COLADA',
    name: 'Pina Colada',
    description: 'Creamy pineapple & coconut pina colada',
    basePricePaisa: 49900,
    kitchenStation: 'espresso_bar',
  ),

  // ── 18. Soft Drinks (6 items) ─────────────────────────────────────────────
  OfficialMenuItem(
    categoryName: 'Soft Drinks',
    sku: 'DRK-PEPSI',
    name: 'Pepsi',
    description: 'Chilled Pepsi',
    basePricePaisa: 14900,
    kitchenStation: 'espresso_bar',
  ),
  OfficialMenuItem(
    categoryName: 'Soft Drinks',
    sku: 'DRK-7UP',
    name: '7UP',
    description: 'Chilled 7UP',
    basePricePaisa: 14900,
    kitchenStation: 'espresso_bar',
  ),
  OfficialMenuItem(
    categoryName: 'Soft Drinks',
    sku: 'DRK-MIRINDA',
    name: 'Mirinda',
    description: 'Chilled Mirinda',
    basePricePaisa: 14900,
    kitchenStation: 'espresso_bar',
  ),
  OfficialMenuItem(
    categoryName: 'Soft Drinks',
    sku: 'DRK-FRESH-LIME',
    name: 'Fresh Lime',
    description: 'Fresh lime soda',
    basePricePaisa: 14900,
    kitchenStation: 'espresso_bar',
  ),
  OfficialMenuItem(
    categoryName: 'Soft Drinks',
    sku: 'DRK-DIET-CAN',
    name: 'Diet Can Pepsi / 7UP',
    description: 'Chilled Diet Pepsi or Diet 7UP can',
    basePricePaisa: 14900,
    kitchenStation: 'espresso_bar',
  ),
  OfficialMenuItem(
    categoryName: 'Soft Drinks',
    sku: 'DRK-WATER',
    name: 'Mineral Water',
    description: 'Chilled bottled mineral water',
    basePricePaisa: 6900,
    kitchenStation: 'espresso_bar',
  ),

  // ── 19. Shakes (11 items) ─────────────────────────────────────────────────
  OfficialMenuItem(
    categoryName: 'Shakes',
    sku: 'SHK-OREO',
    name: 'Oreo Shake',
    description: 'Creamy Oreo cookie milkshake',
    basePricePaisa: 49900,
    kitchenStation: 'espresso_bar',
  ),
  OfficialMenuItem(
    categoryName: 'Shakes',
    sku: 'SHK-CADBURY',
    name: 'Cadbury Shake',
    description: 'Rich Cadbury chocolate milkshake',
    basePricePaisa: 49900,
    kitchenStation: 'espresso_bar',
  ),
  OfficialMenuItem(
    categoryName: 'Shakes',
    sku: 'SHK-APPLE',
    name: 'Apple Shake',
    description: 'Fresh apple milkshake',
    basePricePaisa: 49900,
    kitchenStation: 'espresso_bar',
  ),
  OfficialMenuItem(
    categoryName: 'Shakes',
    sku: 'SHK-CHOCOLATE',
    name: 'Chocolate Shake',
    description: 'Classic chocolate milkshake',
    basePricePaisa: 49900,
    kitchenStation: 'espresso_bar',
  ),
  OfficialMenuItem(
    categoryName: 'Shakes',
    sku: 'SHK-MANGO',
    name: 'Mango Shake',
    description: 'Fresh mango milkshake',
    basePricePaisa: 49900,
    kitchenStation: 'espresso_bar',
  ),
  OfficialMenuItem(
    categoryName: 'Shakes',
    sku: 'SHK-STRAWBERRY',
    name: 'Strawberry Shake',
    description: 'Fresh strawberry milkshake',
    basePricePaisa: 49900,
    kitchenStation: 'espresso_bar',
  ),
  OfficialMenuItem(
    categoryName: 'Shakes',
    sku: 'SHK-PEACH',
    name: 'Peach Shake',
    description: 'Fresh peach milkshake',
    basePricePaisa: 49900,
    kitchenStation: 'espresso_bar',
  ),
  OfficialMenuItem(
    categoryName: 'Shakes',
    sku: 'SHK-VANILLA',
    name: 'Vanilla Shake',
    description: 'Classic vanilla milkshake',
    basePricePaisa: 49900,
    kitchenStation: 'espresso_bar',
  ),
  OfficialMenuItem(
    categoryName: 'Shakes',
    sku: 'SHK-CHOC-FUDGE',
    name: 'Chocolate Fudge Shake',
    description: 'Rich chocolate fudge milkshake',
    basePricePaisa: 49900,
    kitchenStation: 'espresso_bar',
  ),
  OfficialMenuItem(
    categoryName: 'Shakes',
    sku: 'SHK-BANANA',
    name: 'Banana Shake',
    description: 'Fresh banana milkshake',
    basePricePaisa: 49900,
    kitchenStation: 'espresso_bar',
  ),
  OfficialMenuItem(
    categoryName: 'Shakes',
    sku: 'SHK-FRESH-JUICE',
    name: 'Fresh Juices',
    description: 'As Per Season',
    basePricePaisa: 59900,
    kitchenStation: 'espresso_bar',
  ),

  // ── 20. Kunafa (2 items) ──────────────────────────────────────────────────
  OfficialMenuItem(
    categoryName: 'Kunafa',
    sku: 'KUN-CREAM-CHEESE',
    name: 'Cream Cheese Kunafa',
    description: 'Warm crispy kunafa layered with rich cream cheese',
    basePricePaisa: 84900,
    kitchenStation: 'bakery',
  ),
  OfficialMenuItem(
    categoryName: 'Kunafa',
    sku: 'KUN-DRY-FRUIT',
    name: 'Mix Dry Fruit Cheese Kunafa',
    description: 'Warm crispy kunafa with cream cheese & mixed dry fruits',
    basePricePaisa: 94900,
    kitchenStation: 'bakery',
  ),

  // ── 21. Desserts (5 items) ────────────────────────────────────────────────
  OfficialMenuItem(
    categoryName: 'Desserts',
    sku: 'BAK-CROIS',
    name: 'Chocolate Brownie',
    description: 'Warm fudgy chocolate brownie served with vanilla ice cream & chocolate drizzle',
    basePricePaisa: 69900,
    kitchenStation: 'bakery',
  ),
  OfficialMenuItem(
    categoryName: 'Desserts',
    sku: 'DES-CARAMEL-CAKE',
    name: 'Caramel Cake',
    description: 'Rich caramel cake slice',
    basePricePaisa: 59900,
    kitchenStation: 'bakery',
  ),
  OfficialMenuItem(
    categoryName: 'Desserts',
    sku: 'DES-RED-VELVET',
    name: 'Red Velvet Cake',
    description: 'Classic red velvet cake slice',
    basePricePaisa: 64900,
    kitchenStation: 'bakery',
  ),
  OfficialMenuItem(
    categoryName: 'Desserts',
    sku: 'DES-TURKISH-PUDDING',
    name: 'Turkish Pudding',
    description: 'Traditional creamy Turkish pudding',
    basePricePaisa: 59900,
    kitchenStation: 'bakery',
  ),
  OfficialMenuItem(
    categoryName: 'Desserts',
    sku: 'DES-MOLTEN-LAVA',
    name: 'Molten Lava Cake',
    description: 'Warm chocolate molten lava cake with vanilla ice cream',
    basePricePaisa: 69900,
    kitchenStation: 'bakery',
  ),

  // ── 22. Tea (4 items) ─────────────────────────────────────────────────────
  OfficialMenuItem(
    categoryName: 'Tea',
    sku: 'CHAI-KARAK',
    name: 'Pakistani Mix Tea',
    description: 'Traditional slow-brewed Pakistani milk tea',
    basePricePaisa: 29900,
    kitchenStation: 'espresso_bar',
  ),
  OfficialMenuItem(
    categoryName: 'Tea',
    sku: 'TEA-CARDAMOM',
    name: 'Cardamom Mix Tea',
    description: 'Aromatic cardamom brewed milk tea',
    basePricePaisa: 29900,
    kitchenStation: 'espresso_bar',
  ),
  OfficialMenuItem(
    categoryName: 'Tea',
    sku: 'TEA-GREEN',
    name: 'Green Tea',
    description: 'Hot brewed green tea',
    basePricePaisa: 19900,
    kitchenStation: 'espresso_bar',
  ),
  OfficialMenuItem(
    categoryName: 'Tea',
    sku: 'TEA-BLACK',
    name: 'Black Tea',
    description: 'Hot brewed black tea',
    basePricePaisa: 19900,
    kitchenStation: 'espresso_bar',
  ),

  // ── 23. Iced Tea (4 items) ────────────────────────────────────────────────
  OfficialMenuItem(
    categoryName: 'Iced Tea',
    sku: 'ITEA-LEMON',
    name: 'Lemon Ice Tea',
    description: 'Chilled lemon iced tea',
    basePricePaisa: 49900,
    kitchenStation: 'espresso_bar',
  ),
  OfficialMenuItem(
    categoryName: 'Iced Tea',
    sku: 'ITEA-PEACH',
    name: 'Peach Ice Tea',
    description: 'Chilled peach iced tea',
    basePricePaisa: 49900,
    kitchenStation: 'espresso_bar',
  ),
  OfficialMenuItem(
    categoryName: 'Iced Tea',
    sku: 'ITEA-STRAWBERRY',
    name: 'Strawberry Ice Tea',
    description: 'Chilled strawberry iced tea',
    basePricePaisa: 49900,
    kitchenStation: 'espresso_bar',
  ),
  OfficialMenuItem(
    categoryName: 'Iced Tea',
    sku: 'ITEA-GREEN-APPLE',
    name: 'Green Apple Ice Tea',
    description: 'Chilled green apple iced tea',
    basePricePaisa: 49900,
    kitchenStation: 'espresso_bar',
  ),

  // ── 24. Coffees (9 items) ─────────────────────────────────────────────────
  OfficialMenuItem(
    categoryName: 'Coffees',
    sku: 'COF-ESP-SINGLE',
    name: 'Espresso Single',
    description: 'Single shot freshly pulled espresso',
    basePricePaisa: 19900,
    kitchenStation: 'espresso_bar',
    modifierNames: _coffeeMods,
  ),
  OfficialMenuItem(
    categoryName: 'Coffees',
    sku: 'COF-ESP-DOUBLE',
    name: 'Espresso Double',
    description: 'Double shot freshly pulled espresso',
    basePricePaisa: 29900,
    kitchenStation: 'espresso_bar',
    modifierNames: _coffeeMods,
  ),
  OfficialMenuItem(
    categoryName: 'Coffees',
    sku: 'COF-AMERICANO',
    name: 'Americano',
    description: 'Rich espresso topped with hot water',
    basePricePaisa: 44900,
    kitchenStation: 'espresso_bar',
    modifierNames: _coffeeMods,
  ),
  OfficialMenuItem(
    categoryName: 'Coffees',
    sku: 'COF-CAP',
    name: 'Cappuccino',
    description: 'Rich espresso topped with silky microfoam',
    basePricePaisa: 44900,
    kitchenStation: 'espresso_bar',
    modifierNames: _coffeeMods,
  ),
  OfficialMenuItem(
    categoryName: 'Coffees',
    sku: 'COF-LATTE',
    name: 'White Latte',
    description: 'Espresso with velvety steamed milk',
    basePricePaisa: 49900,
    kitchenStation: 'espresso_bar',
    variants: [OfficialMenuVariant('Regular', 0, isDefault: true)],
    modifierNames: _coffeeMods,
  ),
  OfficialMenuItem(
    categoryName: 'Coffees',
    sku: 'COF-HAZELNUT-LATTE',
    name: 'Hazelnut Latte',
    description: 'Espresso with velvety steamed milk & roasted hazelnut',
    basePricePaisa: 49900,
    kitchenStation: 'espresso_bar',
    modifierNames: _coffeeMods,
  ),
  OfficialMenuItem(
    categoryName: 'Coffees',
    sku: 'COF-CARAMEL-LATTE',
    name: 'Caramel Latte',
    description: 'Espresso with velvety steamed milk & caramel',
    basePricePaisa: 49900,
    kitchenStation: 'espresso_bar',
    modifierNames: _coffeeMods,
  ),
  OfficialMenuItem(
    categoryName: 'Coffees',
    sku: 'COF-HOT-CHOC',
    name: 'Hot Chocolate',
    description: 'Rich creamy hot chocolate',
    basePricePaisa: 39900,
    kitchenStation: 'espresso_bar',
    modifierNames: _coffeeMods,
  ),
  OfficialMenuItem(
    categoryName: 'Coffees',
    sku: 'COF-SPANISH-LATTE',
    name: 'Spanish Latte',
    description: 'Espresso with steamed milk & sweetened condensed milk',
    basePricePaisa: 49900,
    kitchenStation: 'espresso_bar',
    modifierNames: _coffeeMods,
  ),

  // ── 25. Cold Coffees (4 items) ────────────────────────────────────────────
  OfficialMenuItem(
    categoryName: 'Cold Coffees',
    sku: 'CCOF-BLENDED',
    name: 'Blended Cold Coffee',
    description: 'Creamy blended iced coffee',
    basePricePaisa: 39900,
    kitchenStation: 'espresso_bar',
    modifierNames: _coffeeMods,
  ),
  OfficialMenuItem(
    categoryName: 'Cold Coffees',
    sku: 'COF-MOCHA',
    name: 'Coffee Milkshake',
    description: 'Chilled creamy coffee milkshake',
    basePricePaisa: 39900,
    kitchenStation: 'espresso_bar',
    modifierNames: _coffeeMods,
  ),
  OfficialMenuItem(
    categoryName: 'Cold Coffees',
    sku: 'CCOF-ICE-LATTE',
    name: 'Ice Latte',
    description: 'Chilled espresso over cold milk & ice',
    basePricePaisa: 34900,
    kitchenStation: 'espresso_bar',
    modifierNames: _coffeeMods,
  ),
  OfficialMenuItem(
    categoryName: 'Cold Coffees',
    sku: 'CCOF-CARAMEL-FRAPPE',
    name: 'Caramel Frappe',
    description: 'Blended caramel coffee frappe topped with whipped cream',
    basePricePaisa: 59900,
    kitchenStation: 'espresso_bar',
    modifierNames: _coffeeMods,
  ),

  // ── 26. Hi-Tea Platter (1 platter/combo item) ─────────────────────────────
  OfficialMenuItem(
    categoryName: 'Hi-Tea Platter',
    sku: 'PLT-HITEA',
    name: 'Hi-Tea Platter',
    description: '3 Mini Pizzas, Creamy Fruit Salad, 2 Cold Sandwiches, 1 White Sauce Pasta, 2 Grilled Chicken Skewers, 1 Red Sauce Pasta, 2 Honey Wings, 2 Chicken Strips, 2 Buffalo Wings, 2 BBQ Wings, 4 Dips, 2 Drinks of Choice (Tea / Strawberry Lemonade)',
    basePricePaisa: 209900,
    kitchenStation: 'hot_kitchen',
    isCombo: true,
  ),
];

/// Idempotently syncs all 26 categories and 170 official Voila Cafe menu items
/// (with descriptions, prices, pizza size variants, and modifiers) into PostgreSQL.
/// Safe to run on both fresh databases and live databases with existing order history.
Future<Map<String, dynamic>> syncOfficialVoilaMenu(
  Database db,
  int bizId, {
  Session? session,
  bool updateExisting = true,
}) async {
  // 1. Ensure standard modifiers exist
  final modSeeds = const [
    ('Coffee Extras', 'Extra Espresso Shot', 15000),
    ('Milk Choice', 'Oat Milk', 18000),
    ('Syrups', 'Vanilla Syrup', 12000),
    ('Kitchen Add-ons', 'Extra Cheddar Cheese', 14000),
  ];
  final modIdsByName = <String, int>{};
  for (final m in modSeeds) {
    final existing = await db.queryOne(
      'SELECT id FROM menu_modifiers WHERE business_id = @b AND LOWER(name) = LOWER(@n) LIMIT 1',
      params: {'b': bizId, 'n': m.$2},
      session: session,
    );
    if (existing != null) {
      modIdsByName[m.$2] = asInt(existing['id']);
    } else {
      final ins = await db.queryOne(
        'INSERT INTO menu_modifiers (business_id, group_name, name, price_paisa) VALUES (@b, @g, @n, @p) RETURNING id',
        params: {'b': bizId, 'g': m.$1, 'n': m.$2, 'p': m.$3},
        session: session,
      );
      modIdsByName[m.$2] = asInt(ins!['id']);
    }
  }

  // 2. Upsert categories
  final catIdsByName = <String, int>{};
  for (final c in officialMenuCategories) {
    final existing = await db.queryOne(
      'SELECT id FROM menu_categories WHERE business_id = @b AND LOWER(name) = LOWER(@n) LIMIT 1',
      params: {'b': bizId, 'n': c.name},
      session: session,
    );
    if (existing != null) {
      final cid = asInt(existing['id']);
      catIdsByName[c.name] = cid;
      if (updateExisting) {
        await db.execute(
          'UPDATE menu_categories SET sort_order = @so, kitchen_station = @st, is_active = TRUE WHERE id = @id',
          params: {'id': cid, 'so': c.sortOrder, 'st': c.kitchenStation},
          session: session,
        );
      }
    } else {
      final ins = await db.queryOne(
        '''
        INSERT INTO menu_categories (business_id, name, sort_order, kitchen_station, is_active)
        VALUES (@b, @n, @so, @st, TRUE) RETURNING id
        ''',
        params: {'b': bizId, 'n': c.name, 'so': c.sortOrder, 'st': c.kitchenStation},
        session: session,
      );
      catIdsByName[c.name] = asInt(ins!['id']);
    }
  }

  // 3. Upsert all 170 menu items + variants + modifiers
  var created = 0;
  var updated = 0;
  var variantsSynced = 0;
  final itemIdBySku = <String, int>{};
  final variantIdsBySku = <String, Map<String, int>>{};

  for (final it in officialMenuItems) {
    final catId = catIdsByName[it.categoryName]!;
    final existing = await db.queryOne(
      'SELECT id FROM menu_items WHERE business_id = @b AND sku = @sku LIMIT 1',
      params: {'b': bizId, 'sku': it.sku},
      session: session,
    );

    int itemId;
    if (existing != null) {
      itemId = asInt(existing['id']);
      if (updateExisting) {
        await db.execute(
          '''
          UPDATE menu_items
          SET category_id = @c,
              name = @n,
              description = @d,
              base_price_paisa = @p,
              kitchen_station = @st,
              is_combo = @cmb,
              is_active = TRUE
          WHERE id = @id
          ''',
          params: {
            'id': itemId,
            'c': catId,
            'n': it.name,
            'd': it.description,
            'p': it.basePricePaisa,
            'st': it.kitchenStation,
            'cmb': it.isCombo,
          },
          session: session,
        );
        updated++;
      }
    } else {
      final ins = await db.queryOne(
        '''
        INSERT INTO menu_items (business_id, category_id, sku, name, description, base_price_paisa, kitchen_station, is_combo)
        VALUES (@b, @c, @sku, @n, @d, @p, @st, @cmb) RETURNING id
        ''',
        params: {
          'b': bizId,
          'c': catId,
          'sku': it.sku,
          'n': it.name,
          'd': it.description,
          'p': it.basePricePaisa,
          'st': it.kitchenStation,
          'cmb': it.isCombo,
        },
        session: session,
      );
      itemId = asInt(ins!['id']);
      created++;
    }
    itemIdBySku[it.sku] = itemId;

    // Upsert variants
    final vMap = <String, int>{};
    for (final v in it.variants) {
      final ev = await db.queryOne(
        'SELECT id FROM menu_variants WHERE menu_item_id = @iid AND LOWER(name) = LOWER(@vn) LIMIT 1',
        params: {'iid': itemId, 'vn': v.name},
        session: session,
      );
      if (ev != null) {
        final vid = asInt(ev['id']);
        vMap[v.name] = vid;
        if (updateExisting) {
          await db.execute(
            'UPDATE menu_variants SET price_delta_paisa = @pd, is_default = @def WHERE id = @id',
            params: {'id': vid, 'pd': v.priceDeltaPaisa, 'def': v.isDefault},
            session: session,
          );
        }
      } else {
        final iv = await db.queryOne(
          'INSERT INTO menu_variants (menu_item_id, name, price_delta_paisa, is_default) VALUES (@iid, @vn, @pd, @def) RETURNING id',
          params: {'iid': itemId, 'vn': v.name, 'pd': v.priceDeltaPaisa, 'def': v.isDefault},
          session: session,
        );
        vMap[v.name] = asInt(iv!['id']);
      }
      variantsSynced++;
    }
    variantIdsBySku[it.sku] = vMap;

    // Attach modifiers safely
    for (final modName in it.modifierNames) {
      final mid = modIdsByName[modName];
      if (mid == null) continue;
      await db.execute(
        '''
        INSERT INTO menu_item_modifiers (menu_item_id, modifier_id)
        VALUES (@iid, @mid)
        ON CONFLICT DO NOTHING
        ''',
        params: {'iid': itemId, 'mid': mid},
        session: session,
      );
    }
  }

  return {
    'categories_synced': officialMenuCategories.length,
    'items_created': created,
    'items_updated': updated,
    'total_items': officialMenuItems.length,
    'variants_synced': variantsSynced,
    'item_ids': itemIdBySku,
    'variant_ids': variantIdsBySku,
  };
}
