import 'package:postgres/postgres.dart';
import 'package:viola_shared/viola_shared.dart';
import '../auth/security.dart';
import '../db/database.dart';
import 'accounting_service.dart';

class InventoryService {
  final Database db;
  final SecurityService security;
  final AccountingService accounting;

  InventoryService(this.db, this.security, this.accounting);

  Future<int> getDefaultStorageLocationId(int branchId, {Session? session}) async {
    final row = await db.queryOne(
      'SELECT id FROM storage_locations WHERE branch_id = @bid ORDER BY is_default DESC, id ASC LIMIT 1',
      params: {'bid': branchId},
      session: session,
    );
    if (row == null) {
      throw ApiException(400, 'No storage location configured for branch $branchId');
    }
    return asInt(row['id']);
  }

  /// Applies a signed stock movement in base units, updates stock_balances, and logs movement.
  Future<Map<String, dynamic>> recordMovement({
    required int branchId,
    required int storageLocationId,
    required int ingredientId,
    required String movementType,
    required double quantityEntered,
    required String unitEntered,
    required bool isInbound,
    double? unitCostPerBasePaisa,
    String referenceType = '',
    String referenceId = '',
    String department = '',
    String notes = '',
    String wasteSource = '',
    int? supplierId,
    double? rawQuantityBase,
    double? readyQuantityBase,
    int? actorUserId,
    String? idempotencyKey,
    Session? session,
  }) async {
    // Check idempotency if provided
    if (idempotencyKey != null && idempotencyKey.isNotEmpty) {
      final existing = await db.queryOne(
        'SELECT * FROM stock_movements WHERE idempotency_key = @k',
        params: {'k': idempotencyKey},
        session: session,
      );
      if (existing != null) return existing;
    }

    final ing = await db.queryOne(
      'SELECT * FROM ingredients WHERE id = @id',
      params: {'id': ingredientId},
      session: session,
    );
    if (ing == null) {
      throw ApiException(404, 'Ingredient $ingredientId not found');
    }

    final baseUnit = ing['base_unit'] as String;
    final convertedBase = UnitConverter.convert(quantityEntered.abs(), unitEntered, baseUnit);
    final signedBase = isInbound ? convertedBase : -convertedBase;

    // Determine unit cost in paisa per base unit
    final currentAvgCost = asDouble(ing['avg_cost_per_base_paisa']);
    final effectiveUnitCost = unitCostPerBasePaisa ?? currentAvgCost;
    final totalCostPaisa = (convertedBase * effectiveUnitCost).round();

    // Upsert stock balance
    final existingBal = await db.queryOne(
      '''
      SELECT quantity_base FROM stock_balances
      WHERE branch_id = @bid AND storage_location_id = @slid AND ingredient_id = @iid
      ''',
      params: {'bid': branchId, 'slid': storageLocationId, 'iid': ingredientId},
      session: session,
    );
    final oldQty = asDouble(existingBal?['quantity_base']);
    final newQty = oldQty + signedBase;

    await db.execute(
      '''
      INSERT INTO stock_balances (branch_id, storage_location_id, ingredient_id, quantity_base, updated_at)
      VALUES (@bid, @slid, @iid, @qty, NOW())
      ON CONFLICT (branch_id, storage_location_id, ingredient_id)
      DO UPDATE SET quantity_base = stock_balances.quantity_base + @delta, updated_at = NOW()
      ''',
      params: {
        'bid': branchId,
        'slid': storageLocationId,
        'iid': ingredientId,
        'qty': newQty,
        'delta': signedBase,
      },
      session: session,
    );

    // Update weighted average cost on inbound purchase / opening stock
    if (isInbound && unitCostPerBasePaisa != null && unitCostPerBasePaisa > 0) {
      final positiveOld = oldQty > 0 ? oldQty : 0.0;
      final denom = positiveOld + convertedBase;
      if (denom > 0) {
        final newAvg = ((positiveOld * currentAvgCost) + (convertedBase * unitCostPerBasePaisa)) / denom;
        await db.execute(
          'UPDATE ingredients SET avg_cost_per_base_paisa = @avg WHERE id = @id',
          params: {'avg': newAvg, 'id': ingredientId},
          session: session,
        );
      }
    }

    final mv = await db.queryOne(
      '''
      INSERT INTO stock_movements (
        branch_id, storage_location_id, ingredient_id, movement_type,
        quantity_base, unit_entered, quantity_entered, unit_cost_per_base_paisa,
        total_cost_paisa, reference_type, reference_id, department, notes,
        waste_source, supplier_id, raw_quantity_base, ready_quantity_base,
        actor_user_id, idempotency_key
      ) VALUES (
        @bid, @slid, @iid, @mtype,
        @qbase, @uent, @qent, @ucost,
        @tcost, @rtype, @rid, @dept, @notes,
        @wsrc, @supid, @rawq, @rdyq,
        @uid, @ikey
      ) RETURNING *
      ''',
      params: {
        'bid': branchId,
        'slid': storageLocationId,
        'iid': ingredientId,
        'mtype': movementType,
        'qbase': signedBase,
        'uent': unitEntered,
        'qent': isInbound ? quantityEntered.abs() : -quantityEntered.abs(),
        'ucost': effectiveUnitCost,
        'tcost': totalCostPaisa,
        'rtype': referenceType,
        'rid': referenceId,
        'dept': department,
        'notes': notes,
        'wsrc': wasteSource,
        'supid': supplierId,
        'rawq': rawQuantityBase,
        'rdyq': readyQuantityBase,
        'uid': actorUserId,
        'ikey': idempotencyKey,
      },
      session: session,
    );

    return mv!;
  }

  /// Deducts recipe ingredients for every item (including variant recipes & combo components)
  /// when a sale is completed. Returns total COGS in paisa.
  Future<int> deductRecipesForOrder({
    required int branchId,
    required int orderId,
    required String orderNumber,
    int? actorUserId,
    Session? session,
  }) async {
    final storageId = await getDefaultStorageLocationId(branchId, session: session);
    final items = await db.queryMaps(
      '''
      SELECT oi.id, oi.menu_item_id, oi.variant_id, oi.quantity, mi.is_combo
      FROM order_items oi
      JOIN menu_items mi ON mi.id = oi.menu_item_id
      WHERE oi.order_id = @oid AND COALESCE(oi.item_status, 'active') = 'active'
      ''',
      params: {'oid': orderId},
      session: session,
    );

    var totalCogsPaisa = 0;

    for (final item in items) {
      final qty = asInt(item['quantity']);
      final menuItemId = asInt(item['menu_item_id']);
      final variantId = item['variant_id'] == null ? null : asInt(item['variant_id']);
      final isCombo = item['is_combo'] == true;

      if (isCombo) {
        final components = await db.queryMaps(
          'SELECT component_item_id, component_variant_id, quantity FROM combo_components WHERE combo_item_id = @cid',
          params: {'cid': menuItemId},
          session: session,
        );
        for (final comp in components) {
          totalCogsPaisa += await _deductSingleItemRecipe(
            branchId: branchId,
            storageLocationId: storageId,
            menuItemId: asInt(comp['component_item_id']),
            variantId: comp['component_variant_id'] == null ? null : asInt(comp['component_variant_id']),
            soldQty: qty * asInt(comp['quantity'], 1),
            orderId: orderId,
            orderNumber: orderNumber,
            lineKey: 'order_${orderId}_item_${item['id']}_comp_${comp['component_item_id']}',
            actorUserId: actorUserId,
            session: session,
          );
        }
      } else {
        totalCogsPaisa += await _deductSingleItemRecipe(
          branchId: branchId,
          storageLocationId: storageId,
          menuItemId: menuItemId,
          variantId: variantId,
          soldQty: qty,
          orderId: orderId,
          orderNumber: orderNumber,
          lineKey: 'order_${orderId}_item_${item['id']}',
          actorUserId: actorUserId,
          session: session,
        );
      }
    }

    return totalCogsPaisa;
  }

  Future<int> _deductSingleItemRecipe({
    required int branchId,
    required int storageLocationId,
    required int menuItemId,
    required int? variantId,
    required int soldQty,
    required int orderId,
    required String orderNumber,
    required String lineKey,
    int? actorUserId,
    Session? session,
  }) async {
    // Prefer exact variant recipe; fallback to item-level recipe (variant_id IS NULL)
    Map<String, dynamic>? recipe;
    if (variantId != null) {
      recipe = await db.queryOne(
        'SELECT id FROM recipes WHERE menu_item_id = @mid AND variant_id = @vid',
        params: {'mid': menuItemId, 'vid': variantId},
        session: session,
      );
    }
    recipe ??= await db.queryOne(
      'SELECT id FROM recipes WHERE menu_item_id = @mid AND variant_id IS NULL',
      params: {'mid': menuItemId},
      session: session,
    );
    if (recipe == null) return 0;

    final recipeIngs = await db.queryMaps(
      '''
      SELECT ri.ingredient_id, ri.quantity_base, i.base_unit
      FROM recipe_ingredients ri
      JOIN ingredients i ON i.id = ri.ingredient_id
      WHERE ri.recipe_id = @rid
      ''',
      params: {'rid': asInt(recipe['id'])},
      session: session,
    );

    var cogs = 0;
    for (final ri in recipeIngs) {
      final ingId = asInt(ri['ingredient_id']);
      final baseUnit = ri['base_unit'] as String;
      final totalDeductionBase = asDouble(ri['quantity_base']) * soldQty;
      if (totalDeductionBase <= 0) continue;

      final mv = await recordMovement(
        branchId: branchId,
        storageLocationId: storageLocationId,
        ingredientId: ingId,
        movementType: 'sale_deduction',
        quantityEntered: totalDeductionBase,
        unitEntered: baseUnit,
        isInbound: false,
        referenceType: 'order',
        referenceId: orderId.toString(),
        notes: 'Recipe deduction for $orderNumber (qty $soldQty)',
        actorUserId: actorUserId,
        idempotencyKey: '${lineKey}_ing_$ingId',
        session: session,
      );
      cogs += asInt(mv['total_cost_paisa']);
    }
    return cogs;
  }

  /// Handles stock impact of a void/refund.
  /// CRITICAL CAFÉ RULE: Prepared food/drinks do NOT automatically return to inventory!
  /// When [restockInventory] is false (default), records a 0-balance `refund_waste` trace row
  /// documenting that ingredients were consumed and not returned.
  /// When [restockInventory] is true (e.g. unopened packaged items), restores recipe ingredients
  /// and returns restored COGS in paisa.
  Future<int> handleRefundStockImpact({
    required int branchId,
    required int orderId,
    required int refundId,
    required String refundNumber,
    required bool restockInventory,
    required List<Map<String, dynamic>> refundedItems,
    int? actorUserId,
    Session? session,
  }) async {
    final storageId = await getDefaultStorageLocationId(branchId, session: session);
    var restockedCogs = 0;

    for (final item in refundedItems) {
      final menuItemId = asInt(item['menu_item_id']);
      final variantId = item['variant_id'] == null ? null : asInt(item['variant_id']);
      final qty = asInt(item['quantity']);
      if (qty <= 0) continue;

      Map<String, dynamic>? recipe;
      if (variantId != null) {
        recipe = await db.queryOne(
          'SELECT id FROM recipes WHERE menu_item_id = @mid AND variant_id = @vid',
          params: {'mid': menuItemId, 'vid': variantId},
          session: session,
        );
      }
      recipe ??= await db.queryOne(
        'SELECT id FROM recipes WHERE menu_item_id = @mid AND variant_id IS NULL',
        params: {'mid': menuItemId},
        session: session,
      );
      if (recipe == null) continue;

      final recipeIngs = await db.queryMaps(
        '''
        SELECT ri.ingredient_id, ri.quantity_base, i.base_unit, i.avg_cost_per_base_paisa
        FROM recipe_ingredients ri
        JOIN ingredients i ON i.id = ri.ingredient_id
        WHERE ri.recipe_id = @rid
        ''',
        params: {'rid': asInt(recipe['id'])},
        session: session,
      );

      for (final ri in recipeIngs) {
        final ingId = asInt(ri['ingredient_id']);
        final baseUnit = ri['base_unit'] as String;
        final totalBase = asDouble(ri['quantity_base']) * qty;
        if (restockInventory) {
          final mv = await recordMovement(
            branchId: branchId,
            storageLocationId: storageId,
            ingredientId: ingId,
            movementType: 'refund_restock',
            quantityEntered: totalBase,
            unitEntered: baseUnit,
            isInbound: true,
            referenceType: 'order_refund',
            referenceId: refundId.toString(),
            notes: 'Restocked on refund $refundNumber',
            actorUserId: actorUserId,
            idempotencyKey: 'refund_${refundId}_restock_${menuItemId}_$ingId',
            session: session,
          );
          restockedCogs += asInt(mv['total_cost_paisa']);
        } else {
          // Record non-restocked prepared-food waste trace without adding stock back!
          await db.execute(
            '''
            INSERT INTO stock_movements (
              branch_id, storage_location_id, ingredient_id, movement_type,
              quantity_base, unit_entered, quantity_entered, unit_cost_per_base_paisa,
              total_cost_paisa, reference_type, reference_id, notes, actor_user_id
            ) VALUES (
              @bid, @slid, @iid, 'refund_waste',
              0, @uent, @qent, @ucost,
              @tcost, 'order_refund', @rid, @notes, @uid
            )
            ''',
            params: {
              'bid': branchId,
              'slid': storageId,
              'iid': ingId,
              'uent': baseUnit,
              'qent': totalBase,
              'ucost': asDouble(ri['avg_cost_per_base_paisa']),
              'tcost': (totalBase * asDouble(ri['avg_cost_per_base_paisa'])).round(),
              'rid': refundId.toString(),
              'notes': 'Prepared item refunded ($refundNumber) - NOT returned to stock',
              'uid': actorUserId,
            },
            session: session,
          );
        }
      }
    }
    return restockedCogs;
  }

  /// Stock transfer between two storage locations or branches (atomic).
  Future<Map<String, dynamic>> transferStock({
    required int fromBranchId,
    required int fromLocationId,
    required int toBranchId,
    required int toLocationId,
    required int ingredientId,
    required double quantity,
    required String unit,
    required String notes,
    required AuthUser actor,
  }) async {
    security.requirePermission(actor, Permissions.inventoryAdjust);
    return db.runTx((tx) async {
      final outMv = await recordMovement(
        branchId: fromBranchId,
        storageLocationId: fromLocationId,
        ingredientId: ingredientId,
        movementType: 'transfer_out',
        quantityEntered: quantity,
        unitEntered: unit,
        isInbound: false,
        notes: 'Transfer out: $notes',
        actorUserId: actor.id,
        session: tx,
      );
      final inMv = await recordMovement(
        branchId: toBranchId,
        storageLocationId: toLocationId,
        ingredientId: ingredientId,
        movementType: 'transfer_in',
        quantityEntered: quantity,
        unitEntered: unit,
        isInbound: true,
        notes: 'Transfer in: $notes',
        actorUserId: actor.id,
        session: tx,
      );
      return {'transfer_out': outMv, 'transfer_in': inMv};
    });
  }

  /// Records waste, stock count variance, adjustment, or department issue + accounting entry if waste/adjustment.
  /// Supports `wasteSource` (`supplier_spoilage`, `ready_to_cook_prep`, `kitchen_violation`, `expired`, `other`),
  /// optional `supplierId`, and optional `rawQuantity` + `readyQuantity` (for ready-to-cook yield comparison!).
  Future<Map<String, dynamic>> recordOperationalMovement({
    required int branchId,
    required int storageLocationId,
    required int ingredientId,
    required String movementType, // waste | adjustment | stock_count | department_issue
    required double quantity,
    required String unit,
    required bool isInbound,
    String department = '',
    String notes = '',
    String wasteSource = '',
    int? supplierId,
    double? rawQuantity,
    double? readyQuantity,
    required AuthUser actor,
  }) async {
    security.requirePermission(actor, Permissions.inventoryAdjust);
    return db.runTx((tx) async {
      final ing = await db.queryOne('SELECT base_unit FROM ingredients WHERE id = @id',
          params: {'id': ingredientId}, session: tx);
      if (ing == null) throw ApiException(404, 'Ingredient $ingredientId not found');
      final baseUnit = ing['base_unit'] as String;

      double? rawBase;
      double? readyBase;
      double effectiveQty = quantity;
      if (rawQuantity != null && readyQuantity != null && rawQuantity > 0) {
        rawBase = UnitConverter.convert(rawQuantity, unit, baseUnit);
        readyBase = UnitConverter.convert(readyQuantity, unit, baseUnit);
        if (movementType == 'waste' && effectiveQty <= 0 && rawQuantity > readyQuantity) {
          effectiveQty = rawQuantity - readyQuantity;
        }
      }

      final mv = await recordMovement(
        branchId: branchId,
        storageLocationId: storageLocationId,
        ingredientId: ingredientId,
        movementType: movementType,
        quantityEntered: effectiveQty,
        unitEntered: unit,
        isInbound: isInbound,
        department: department,
        notes: notes,
        wasteSource: wasteSource,
        supplierId: supplierId,
        rawQuantityBase: rawBase,
        readyQuantityBase: readyBase,
        actorUserId: actor.id,
        session: tx,
      );
      final cost = asInt(mv['total_cost_paisa']);
      if (cost > 0 && (movementType == 'waste' || movementType == 'adjustment' || movementType == 'stock_count')) {
        final expAcc = movementType == 'waste'
            ? AccountingService.accWasteExpense
            : AccountingService.accInventoryVariance;
        await accounting.postJournal(
          branchId: branchId,
          voucherType: movementType == 'waste' ? 'waste' : 'inventory_adjustment',
          voucherPrefix: movementType == 'waste' ? 'WV' : 'IV',
          entryDate: PktTime.formatDate(DateTime.now()),
          description: 'Inventory $movementType${wasteSource.isNotEmpty ? ' ($wasteSource)' : ''}: $notes',
          referenceType: 'stock_movement',
          referenceId: mv['id'].toString(),
          lines: isInbound
              ? [
                  JournalLineInput(accountCode: AccountingService.accInventory, debitPaisa: cost),
                  JournalLineInput(accountCode: expAcc, creditPaisa: cost),
                ]
              : [
                  JournalLineInput(accountCode: expAcc, debitPaisa: cost),
                  JournalLineInput(accountCode: AccountingService.accInventory, creditPaisa: cost),
                ],
          createdByUserId: actor.id,
          session: tx,
        );
      }

      await security.logAudit(
        db: db,
        branchId: branchId,
        actorUserId: actor.id,
        action: 'inventory.$movementType',
        entityType: 'ingredient',
        entityId: ingredientId.toString(),
        reason: notes,
        after: {
          'quantity': effectiveQty,
          'unit': unit,
          'is_inbound': isInbound,
          'waste_source': wasteSource,
          'supplier_id': supplierId,
          'cost_paisa': cost,
        },
        session: tx,
      );
      return mv;
    });
  }

  /// Resolves recipe ingredients for a violated "made" item (e.g. Pizza -> Cheese 150g, Flour 250g),
  /// deducts them into wastage (`waste_source = 'kitchen_violation'`), posts Waste accounting journal,
  /// and returns the itemized wasted ingredients list + total cost in paisa.
  Future<({List<Map<String, dynamic>> wastedIngredients, int totalCostPaisa})> deductViolationWasteForItem({
    required int branchId,
    required int orderId,
    required String orderNumber,
    required int menuItemId,
    int? variantId,
    required int quantity,
    required String itemName,
    required String comment,
    required int actorUserId,
    required Session session,
  }) async {
    final storageId = await getDefaultStorageLocationId(branchId, session: session);
    final menuRow = await db.queryOne('SELECT is_combo FROM menu_items WHERE id = @id',
        params: {'id': menuItemId}, session: session);
    final isCombo = menuRow?['is_combo'] == true;

    final targets = <(int, int?, int)>[];
    if (isCombo) {
      final comps = await db.queryMaps(
        'SELECT component_item_id, component_variant_id, quantity FROM combo_components WHERE combo_item_id = @cid',
        params: {'cid': menuItemId},
        session: session,
      );
      for (final c in comps) {
        targets.add((
          asInt(c['component_item_id']),
          c['component_variant_id'] == null ? null : asInt(c['component_variant_id']),
          quantity * asInt(c['quantity'], 1),
        ));
      }
    } else {
      targets.add((menuItemId, variantId, quantity));
    }

    final wasted = <Map<String, dynamic>>[];
    var totalCost = 0;

    for (final (mid, vid, qty) in targets) {
      Map<String, dynamic>? recipe;
      if (vid != null) {
        recipe = await db.queryOne(
          'SELECT id FROM recipes WHERE menu_item_id = @mid AND variant_id = @vid',
          params: {'mid': mid, 'vid': vid},
          session: session,
        );
      }
      recipe ??= await db.queryOne(
        'SELECT id FROM recipes WHERE menu_item_id = @mid AND variant_id IS NULL',
        params: {'mid': mid},
        session: session,
      );
      if (recipe == null) continue;

      final ings = await db.queryMaps(
        '''
        SELECT ri.ingredient_id, ri.quantity_base, i.name, i.base_unit, i.avg_cost_per_base_paisa
        FROM recipe_ingredients ri
        JOIN ingredients i ON i.id = ri.ingredient_id
        WHERE ri.recipe_id = @rid
        ''',
        params: {'rid': asInt(recipe['id'])},
        session: session,
      );

      for (final ri in ings) {
        final ingId = asInt(ri['ingredient_id']);
        final baseUnit = ri['base_unit'] as String;
        final totalBase = asDouble(ri['quantity_base']) * qty;
        if (totalBase <= 0) continue;

        final mv = await recordMovement(
          branchId: branchId,
          storageLocationId: storageId,
          ingredientId: ingId,
          movementType: 'waste',
          quantityEntered: totalBase,
          unitEntered: baseUnit,
          isInbound: false,
          referenceType: 'order_violation',
          referenceId: orderId.toString(),
          department: 'Kitchen',
          wasteSource: 'kitchen_violation',
          notes: 'Violation waste ($orderNumber - ${qty}x $itemName): $comment',
          actorUserId: actorUserId,
          session: session,
        );
        final lineCost = asInt(mv['total_cost_paisa']);
        totalCost += lineCost;
        wasted.add({
          'ingredient_id': ingId,
          'ingredient_name': ri['name'],
          'quantity_base': totalBase,
          'unit': baseUnit,
          'friendly_quantity': UnitConverter.formatFriendly(totalBase, baseUnit),
          'cost_paisa': lineCost,
        });
      }
    }

    if (totalCost > 0) {
      await accounting.postJournal(
        branchId: branchId,
        voucherType: 'waste',
        voucherPrefix: 'WV',
        entryDate: PktTime.formatDate(DateTime.now()),
        description: 'Order violation made waste ($orderNumber - $itemName): $comment',
        referenceType: 'order_violation',
        referenceId: orderId.toString(),
        lines: [
          JournalLineInput(accountCode: AccountingService.accWasteExpense, debitPaisa: totalCost),
          JournalLineInput(accountCode: AccountingService.accInventory, creditPaisa: totalCost),
        ],
        createdByUserId: actorUserId,
        session: session,
      );
    }

    return (wastedIngredients: wasted, totalCostPaisa: totalCost);
  }

  /// Previews exact recipe ingredient requirements (grams/mL/pcs) for punched items (e.g. Pizza -> Cheese 150g).
  Future<List<Map<String, dynamic>>> previewRecipeIngredientsForItems(List<Map<String, dynamic>> items) async {
    final agg = <int, Map<String, dynamic>>{};
    for (final raw in items) {
      final menuItemId = asInt(raw['menu_item_id']);
      final variantId = raw['variant_id'] == null ? null : asInt(raw['variant_id']);
      final qty = asInt(raw['quantity'], 1);
      if (qty <= 0) continue;

      Map<String, dynamic>? recipe;
      if (variantId != null) {
        recipe = await db.queryOne(
          'SELECT id FROM recipes WHERE menu_item_id = @mid AND variant_id = @vid',
          params: {'mid': menuItemId, 'vid': variantId},
        );
      }
      recipe ??= await db.queryOne(
        'SELECT id FROM recipes WHERE menu_item_id = @mid AND variant_id IS NULL',
        params: {'mid': menuItemId},
      );
      if (recipe == null) continue;

      final ings = await db.queryMaps(
        '''
        SELECT ri.ingredient_id, ri.quantity_base, i.name, i.sku, i.base_unit, i.avg_cost_per_base_paisa
        FROM recipe_ingredients ri
        JOIN ingredients i ON i.id = ri.ingredient_id
        WHERE ri.recipe_id = @rid
        ''',
        params: {'rid': asInt(recipe['id'])},
      );
      for (final ri in ings) {
        final iid = asInt(ri['ingredient_id']);
        final baseUnit = ri['base_unit'] as String;
        final needed = asDouble(ri['quantity_base']) * qty;
        final cost = (needed * asDouble(ri['avg_cost_per_base_paisa'])).round();
        final cur = agg[iid];
        if (cur == null) {
          agg[iid] = {
            'ingredient_id': iid,
            'sku': ri['sku'],
            'ingredient_name': ri['name'],
            'base_unit': baseUnit,
            'quantity_base': needed,
            'estimated_cost_paisa': cost,
          };
        } else {
          cur['quantity_base'] = (cur['quantity_base'] as double) + needed;
          cur['estimated_cost_paisa'] = (cur['estimated_cost_paisa'] as int) + cost;
        }
      }
    }
    return agg.values
        .map((e) => {
              ...e,
              'friendly_quantity': UnitConverter.formatFriendly(e['quantity_base'] as double, e['base_unit'] as String),
            })
        .toList();
  }

  /// Upserts a recipe for a menu item (or specific variant) with validated units.
  Future<Map<String, dynamic>> saveRecipe({
    required int menuItemId,
    int? variantId,
    required List<Map<String, dynamic>> ingredients,
    String notes = '',
    Session? session,
  }) async {
    Future<Map<String, dynamic>> run(Session s) async {
      final existing = variantId == null
          ? await db.queryOne(
              'SELECT id FROM recipes WHERE menu_item_id = @mid AND variant_id IS NULL',
              params: {'mid': menuItemId},
              session: s,
            )
          : await db.queryOne(
              'SELECT id FROM recipes WHERE menu_item_id = @mid AND variant_id = @vid',
              params: {'mid': menuItemId, 'vid': variantId},
              session: s,
            );

      int recipeId;
      if (existing != null) {
        recipeId = asInt(existing['id']);
        await db.execute(
          'UPDATE recipes SET notes = @notes, updated_at = NOW() WHERE id = @id',
          params: {'notes': notes, 'id': recipeId},
          session: s,
        );
        await db.execute('DELETE FROM recipe_ingredients WHERE recipe_id = @id',
            params: {'id': recipeId}, session: s);
      } else {
        final created = await db.queryOne(
          'INSERT INTO recipes (menu_item_id, variant_id, notes) VALUES (@mid, @vid, @notes) RETURNING id',
          params: {'mid': menuItemId, 'vid': variantId, 'notes': notes},
          session: s,
        );
        recipeId = asInt(created!['id']);
      }

      for (final item in ingredients) {
        final ingId = asInt(item['ingredient_id']);
        final qty = asDouble(item['quantity']);
        final unit = (item['unit'] as String).trim();
        if (qty <= 0) {
          throw const ApiException(400, 'Recipe ingredient quantity must be > 0');
        }
        final ing = await db.queryOne('SELECT base_unit FROM ingredients WHERE id = @id',
            params: {'id': ingId}, session: s);
        if (ing == null) throw ApiException(400, 'Ingredient $ingId not found');
        final qtyBase = UnitConverter.convert(qty, unit, ing['base_unit'] as String);

        await db.execute(
          '''
          INSERT INTO recipe_ingredients (recipe_id, ingredient_id, quantity_entered, unit_entered, quantity_base)
          VALUES (@rid, @iid, @qent, @uent, @qbase)
          ON CONFLICT (recipe_id, ingredient_id)
          DO UPDATE SET quantity_entered = @qent, unit_entered = @uent, quantity_base = @qbase
          ''',
          params: {
            'rid': recipeId,
            'iid': ingId,
            'qent': qty,
            'uent': UnitConverter.parse(unit).canonicalCode,
            'qbase': qtyBase,
          },
          session: s,
        );
      }

      return {'recipe_id': recipeId, 'menu_item_id': menuItemId, 'variant_id': variantId};
    }

    return session != null ? run(session) : db.runTx(run);
  }

  // ===================== MULTI-SUPPLIER PER INGREDIENT =====================

  Future<List<Map<String, dynamic>>> listIngredientSuppliers({int? ingredientId}) async {
    final where = ingredientId != null ? 'WHERE isup.ingredient_id = @iid' : '';
    final params = ingredientId != null ? {'iid': ingredientId} : null;
    return db.queryMaps(
      '''
      SELECT isup.*, i.sku AS ingredient_sku, i.name AS ingredient_name, i.base_unit,
             s.code AS supplier_code, s.name AS supplier_name, s.phone AS supplier_phone
      FROM ingredient_suppliers isup
      JOIN ingredients i ON i.id = isup.ingredient_id
      JOIN suppliers s ON s.id = isup.supplier_id
      $where
      ORDER BY i.name ASC, isup.is_preferred DESC, isup.unit_price_paisa ASC
      ''',
      params: params,
    );
  }

  Future<Map<String, dynamic>> upsertIngredientSupplier({
    required int ingredientId,
    required int supplierId,
    String supplierSku = '',
    required int unitPricePaisa,
    required String unitEntered,
    double packSizeBase = 1000,
    int leadTimeDays = 1,
    bool isPreferred = false,
    double qualityRating = 5.0,
    String notes = '',
  }) async {
    return db.runTx((tx) async {
      if (isPreferred) {
        await db.execute(
          'UPDATE ingredient_suppliers SET is_preferred = FALSE WHERE ingredient_id = @iid',
          params: {'iid': ingredientId},
          session: tx,
        );
      }
      final row = await db.queryOne(
        '''
        INSERT INTO ingredient_suppliers (
          ingredient_id, supplier_id, supplier_sku, unit_price_paisa, unit_entered,
          pack_size_base, lead_time_days, is_preferred, quality_rating, notes, updated_at
        ) VALUES (
          @iid, @sid, @ssku, @price, @unit,
          @pack, @lead, @pref, @qual, @notes, NOW()
        )
        ON CONFLICT (ingredient_id, supplier_id)
        DO UPDATE SET
          supplier_sku = EXCLUDED.supplier_sku,
          unit_price_paisa = EXCLUDED.unit_price_paisa,
          unit_entered = EXCLUDED.unit_entered,
          pack_size_base = EXCLUDED.pack_size_base,
          lead_time_days = EXCLUDED.lead_time_days,
          is_preferred = EXCLUDED.is_preferred,
          quality_rating = EXCLUDED.quality_rating,
          notes = EXCLUDED.notes,
          updated_at = NOW()
        RETURNING *
        ''',
        params: {
          'iid': ingredientId,
          'sid': supplierId,
          'ssku': supplierSku.trim(),
          'price': unitPricePaisa,
          'unit': unitEntered.trim(),
          'pack': packSizeBase,
          'lead': leadTimeDays,
          'pref': isPreferred,
          'qual': qualityRating,
          'notes': notes.trim(),
        },
        session: tx,
      );
      return row!;
    });
  }

  // ===================== WASTAGE COMPARISON (SUPPLIER vs READY-TO-COOK vs VIOLATIONS) =====================

  Future<Map<String, dynamic>> getWastageComparisonReport({
    String? fromDate,
    String? toDate,
    int? branchId,
  }) async {
    final where = <String>["sm.movement_type IN ('waste', 'refund_waste')"];
    final vWhere = <String>['TRUE'];
    final params = <String, dynamic>{};
    if (fromDate != null && fromDate.isNotEmpty) {
      where.add("(sm.created_at AT TIME ZONE 'Asia/Karachi')::DATE >= CAST(@from AS DATE)");
      vWhere.add('v.business_date >= CAST(@from AS DATE)');
      params['from'] = fromDate;
    }
    if (toDate != null && toDate.isNotEmpty) {
      where.add("(sm.created_at AT TIME ZONE 'Asia/Karachi')::DATE <= CAST(@to AS DATE)");
      vWhere.add('v.business_date <= CAST(@to AS DATE)');
      params['to'] = toDate;
    }
    if (branchId != null) {
      where.add('sm.branch_id = @bid');
      vWhere.add('v.branch_id = @bid');
      params['bid'] = branchId;
    }

    final bySource = await db.queryMaps(
      '''
      SELECT CASE
               WHEN sm.waste_source <> '' THEN sm.waste_source
               WHEN sm.movement_type = 'refund_waste' THEN 'customer_refund'
               ELSE 'other'
             END AS waste_source,
             COUNT(*)::INTEGER AS incident_count,
             COALESCE(SUM(ABS(sm.quantity_base)), 0)::DOUBLE PRECISION AS total_qty_base,
             COALESCE(SUM(sm.total_cost_paisa), 0)::BIGINT AS total_cost_paisa
      FROM stock_movements sm
      WHERE ${where.join(' AND ')}
      GROUP BY 1
      ORDER BY total_cost_paisa DESC
      ''',
      params: params,
    );

    final supplierWastage = await db.queryMaps(
      '''
      SELECT s.id AS supplier_id, s.name AS supplier_name, i.name AS ingredient_name, i.base_unit,
             COUNT(*)::INTEGER AS incidents,
             COALESCE(SUM(ABS(sm.quantity_base)), 0)::DOUBLE PRECISION AS wasted_base,
             COALESCE(SUM(sm.total_cost_paisa), 0)::BIGINT AS waste_cost_paisa
      FROM stock_movements sm
      JOIN ingredients i ON i.id = sm.ingredient_id
      LEFT JOIN suppliers s ON s.id = sm.supplier_id
      WHERE ${where.join(' AND ')} AND sm.waste_source = 'supplier_spoilage'
      GROUP BY s.id, i.id
      ORDER BY waste_cost_paisa DESC
      ''',
      params: params,
    );

    final readyToCookComparison = await db.queryMaps(
      '''
      SELECT i.id AS ingredient_id, i.name AS ingredient_name, i.base_unit,
             COUNT(*)::INTEGER AS batches,
             COALESCE(SUM(sm.raw_quantity_base), 0)::DOUBLE PRECISION AS total_raw_base,
             COALESCE(SUM(sm.ready_quantity_base), 0)::DOUBLE PRECISION AS total_ready_base,
             COALESCE(SUM(ABS(sm.quantity_base)), 0)::DOUBLE PRECISION AS total_prep_waste_base,
             COALESCE(SUM(sm.total_cost_paisa), 0)::BIGINT AS prep_waste_cost_paisa
      FROM stock_movements sm
      JOIN ingredients i ON i.id = sm.ingredient_id
      WHERE ${where.join(' AND ')} AND sm.waste_source = 'ready_to_cook_prep'
      GROUP BY i.id
      ORDER BY prep_waste_cost_paisa DESC
      ''',
      params: params,
    );

    final enrichedReadyToCook = readyToCookComparison.map((r) {
      final raw = asDouble(r['total_raw_base']);
      final ready = asDouble(r['total_ready_base']);
      final yieldPct = raw > 0 ? double.parse(((ready * 100.0) / raw).toStringAsFixed(2)) : 0.0;
      final shrinkPct = raw > 0 ? double.parse((((raw - ready) * 100.0) / raw).toStringAsFixed(2)) : 0.0;
      return {
        ...r,
        'yield_percent': yieldPct,
        'shrinkage_percent': shrinkPct,
        'friendly_raw': UnitConverter.formatFriendly(raw, r['base_unit'] as String),
        'friendly_ready': UnitConverter.formatFriendly(ready, r['base_unit'] as String),
        'friendly_waste': UnitConverter.formatFriendly(asDouble(r['total_prep_waste_base']), r['base_unit'] as String),
      };
    }).toList();

    final violations = await db.queryMaps(
      '''
      SELECT v.*, o.order_number, u1.full_name AS actor_name, u2.full_name AS approved_by_name
      FROM order_item_violations v
      JOIN orders o ON o.id = v.order_id
      JOIN users u1 ON u1.id = v.actor_user_id
      LEFT JOIN users u2 ON u2.id = v.approved_by_user_id
      WHERE ${vWhere.join(' AND ')}
      ORDER BY v.created_at DESC
      LIMIT 200
      ''',
      params: params,
    );

    final totalSupplierWaste = supplierWastage.fold<int>(0, (s, r) => s + asInt(r['waste_cost_paisa']));
    final totalReadyToCookWaste = readyToCookComparison.fold<int>(0, (s, r) => s + asInt(r['prep_waste_cost_paisa']));
    final totalViolationWaste = violations.fold<int>(0, (s, r) => s + asInt(r['waste_cost_paisa']));
    final grandTotal = bySource.fold<int>(0, (s, r) => s + asInt(r['total_cost_paisa']));

    return {
      'from_date': fromDate,
      'to_date': toDate,
      'grand_total_waste_paisa': grandTotal,
      'supplier_waste_paisa': totalSupplierWaste,
      'ready_to_cook_waste_paisa': totalReadyToCookWaste,
      'violation_waste_paisa': totalViolationWaste,
      'by_source': bySource,
      'supplier_wastage': supplierWastage,
      'ready_to_cook_comparison': enrichedReadyToCook,
      'violations': violations,
    };
  }

  // ===================== DAILY RAW MATERIAL REQUISITION & RECONCILIATION =====================

  Future<Map<String, dynamic>> issueRawMaterial({
    required int branchId,
    int? storageLocationId,
    required int ingredientId,
    required double quantity,
    required String unit,
    String department = 'Kitchen',
    String notes = '',
    String? businessDate,
    required AuthUser actor,
  }) async {
    security.requirePermission(actor, Permissions.inventoryAdjust);
    if (quantity <= 0) throw const ApiException(400, 'Issued raw material quantity must be > 0.');
    final locId = storageLocationId ?? await getDefaultStorageLocationId(branchId);
    final bDate = (businessDate != null && businessDate.isNotEmpty)
        ? businessDate
        : PktTime.formatDate(DateTime.now());

    return db.runTx((tx) async {
      final ing = await db.queryOne('SELECT * FROM ingredients WHERE id = @id',
          params: {'id': ingredientId}, session: tx);
      if (ing == null) throw ApiException(404, 'Ingredient $ingredientId not found');
      final baseUnit = ing['base_unit'] as String;
      final qtyBase = UnitConverter.convert(quantity, unit, baseUnit);
      final unitCost = asDouble(ing['avg_cost_per_base_paisa']);

      final req = await db.queryOne(
        '''
        INSERT INTO raw_material_requisitions (
          branch_id, business_date, ingredient_id, storage_location_id, department,
          issued_quantity_base, unit_entered, issued_quantity_entered, unit_cost_per_base_paisa,
          notes, issued_by_user_id
        ) VALUES (
          @bid, CAST(@bdate AS DATE), @iid, @slid, @dept,
          @qbase, @uent, @qent, @ucost, @notes, @uid
        ) RETURNING *
        ''',
        params: {
          'bid': branchId,
          'bdate': bDate,
          'iid': ingredientId,
          'slid': locId,
          'dept': department,
          'qbase': qtyBase,
          'uent': UnitConverter.parse(unit).canonicalCode,
          'qent': quantity,
          'ucost': unitCost,
          'notes': notes.trim(),
          'uid': actor.id,
        },
        session: tx,
      );

      // Log operational department issue for traceability
      await recordMovement(
        branchId: branchId,
        storageLocationId: locId,
        ingredientId: ingredientId,
        movementType: 'department_issue',
        quantityEntered: quantity,
        unitEntered: unit,
        isInbound: false,
        department: department,
        referenceType: 'raw_requisition',
        referenceId: req!['id'].toString(),
        notes: 'Daily raw material issued to $department: $notes',
        actorUserId: actor.id,
        session: tx,
      );

      return req;
    });
  }

  Future<Map<String, dynamic>> closeRawMaterialRequisition({
    required int requisitionId,
    required double closingRemaining,
    required String unit,
    String notes = '',
    required AuthUser actor,
  }) async {
    security.requirePermission(actor, Permissions.inventoryAdjust);
    final req = await db.queryOne(
      '''
      SELECT r.*, i.base_unit
      FROM raw_material_requisitions r
      JOIN ingredients i ON i.id = r.ingredient_id
      WHERE r.id = @id
      ''',
      params: {'id': requisitionId},
    );
    if (req == null) throw const ApiException(404, 'Requisition not found');
    final closingBase = UnitConverter.convert(closingRemaining.clamp(0, double.infinity), unit, req['base_unit'] as String);

    final updated = await db.queryOne(
      '''
      UPDATE raw_material_requisitions
      SET closing_counted_base = @cbase,
          closed_by_user_id = @uid,
          closed_at = NOW(),
          notes = CASE WHEN @notes <> '' THEN notes || ' | Close: ' || @notes ELSE notes END
      WHERE id = @id
      RETURNING *
      ''',
      params: {'id': requisitionId, 'cbase': closingBase, 'uid': actor.id, 'notes': notes.trim()},
    );
    return updated!;
  }

  /// End-of-day Raw Material Taken vs Theoretical Recipe Usage (from punched orders) vs Recorded Wastage = Variance!
  Future<Map<String, dynamic>> getDailyRawMaterialReconciliation({
    required String businessDate,
    int? branchId,
  }) async {
    final params = <String, dynamic>{'bdate': businessDate};
    final branchClause = branchId != null ? 'AND r.branch_id = @bid' : '';
    final smBranchClause = branchId != null ? 'AND sm.branch_id = @bid' : '';
    final ordBranchClause = branchId != null ? 'AND o.branch_id = @bid' : '';
    if (branchId != null) params['bid'] = branchId;

    final reqRows = await db.queryMaps(
      '''
      SELECT r.id, r.ingredient_id, i.sku, i.name AS ingredient_name, i.base_unit, i.avg_cost_per_base_paisa,
             r.department, r.issued_quantity_base, r.closing_counted_base, r.notes, r.closed_at,
             u.full_name AS issued_by_name
      FROM raw_material_requisitions r
      JOIN ingredients i ON i.id = r.ingredient_id
      LEFT JOIN users u ON u.id = r.issued_by_user_id
      WHERE r.business_date = CAST(@bdate AS DATE) $branchClause
      ORDER BY i.name ASC, r.id ASC
      ''',
      params: params,
    );

    // Theoretical recipe usage for EVERY punched active order item on that business date (including open & completed!)
    final recipeUsageRows = await db.queryMaps(
      '''
      SELECT ri.ingredient_id, i.name AS ingredient_name, i.base_unit, i.avg_cost_per_base_paisa,
             oi.item_name,
             SUM(oi.quantity)::INTEGER AS menu_qty_sold,
             SUM(ri.quantity_base * oi.quantity)::DOUBLE PRECISION AS theoretical_used_base
      FROM order_items oi
      JOIN orders o ON o.id = oi.order_id
      JOIN recipes rec ON rec.menu_item_id = oi.menu_item_id
        AND (rec.variant_id = oi.variant_id OR (rec.variant_id IS NULL AND NOT EXISTS (
          SELECT 1 FROM recipes r2 WHERE r2.menu_item_id = oi.menu_item_id AND r2.variant_id = oi.variant_id
        )))
      JOIN recipe_ingredients ri ON ri.recipe_id = rec.id
      JOIN ingredients i ON i.id = ri.ingredient_id
      WHERE o.business_date = CAST(@bdate AS DATE)
        AND o.status IN ('open', 'held', 'completed', 'partially_refunded')
        AND COALESCE(oi.item_status, 'active') = 'active'
        $ordBranchClause
      GROUP BY ri.ingredient_id, i.name, i.base_unit, i.avg_cost_per_base_paisa, oi.item_name
      ORDER BY i.name ASC, theoretical_used_base DESC
      ''',
      params: params,
    );

    // Recorded wastage for that business date
    final wasteRows = await db.queryMaps(
      '''
      SELECT sm.ingredient_id,
             COALESCE(SUM(ABS(sm.quantity_base)), 0)::DOUBLE PRECISION AS wasted_base,
             COALESCE(SUM(sm.total_cost_paisa), 0)::BIGINT AS waste_cost_paisa
      FROM stock_movements sm
      WHERE sm.movement_type IN ('waste', 'refund_waste')
        AND (sm.created_at AT TIME ZONE 'Asia/Karachi')::DATE = CAST(@bdate AS DATE)
        $smBranchClause
      GROUP BY sm.ingredient_id
      ''',
      params: params,
    );

    final wasteByIng = {for (final w in wasteRows) asInt(w['ingredient_id']): w};
    final usageByIng = <int, double>{};
    final breakdownByIng = <int, List<Map<String, dynamic>>>{};
    final metaByIng = <int, Map<String, dynamic>>{};

    for (final u in recipeUsageRows) {
      final iid = asInt(u['ingredient_id']);
      final used = asDouble(u['theoretical_used_base']);
      usageByIng[iid] = (usageByIng[iid] ?? 0) + used;
      breakdownByIng.putIfAbsent(iid, () => []).add({
        'menu_item': u['item_name'],
        'qty_punched': asInt(u['menu_qty_sold']),
        'used_base': used,
        'friendly_used': UnitConverter.formatFriendly(used, u['base_unit'] as String),
      });
      metaByIng[iid] = {
        'name': u['ingredient_name'],
        'base_unit': u['base_unit'],
        'avg_cost_per_base_paisa': asDouble(u['avg_cost_per_base_paisa']),
      };
    }

    final reqAgg = <int, Map<String, dynamic>>{};
    for (final r in reqRows) {
      final iid = asInt(r['ingredient_id']);
      final issued = asDouble(r['issued_quantity_base']);
      final closing = r['closing_counted_base'] == null ? null : asDouble(r['closing_counted_base']);
      metaByIng[iid] = {
        'name': r['ingredient_name'],
        'base_unit': r['base_unit'],
        'avg_cost_per_base_paisa': asDouble(r['avg_cost_per_base_paisa']),
      };
      final cur = reqAgg[iid];
      if (cur == null) {
        reqAgg[iid] = {
          'requisition_ids': [asInt(r['id'])],
          'issued_base': issued,
          'closing_base': closing,
        };
      } else {
        (cur['requisition_ids'] as List<int>).add(asInt(r['id']));
        cur['issued_base'] = (cur['issued_base'] as double) + issued;
        if (closing != null) {
          cur['closing_base'] = ((cur['closing_base'] as double?) ?? 0.0) + closing;
        }
      }
    }

    final allIngIds = {...reqAgg.keys, ...usageByIng.keys, ...wasteByIng.keys};
    final rows = <Map<String, dynamic>>[];
    var totalVarianceCost = 0;

    for (final iid in allIngIds) {
      final meta = metaByIng[iid];
      if (meta == null) continue;
      final baseUnit = meta['base_unit'] as String;
      final costPerBase = asDouble(meta['avg_cost_per_base_paisa']);
      final issued = asDouble(reqAgg[iid]?['issued_base']);
      final closing = reqAgg[iid]?['closing_base'] as double?;
      final theoretical = usageByIng[iid] ?? 0.0;
      final wasted = asDouble(wasteByIng[iid]?['wasted_base']);
      final expectedRemaining = issued - theoretical - wasted;
      // Positive variance = unaccounted shortage (missing grams/mL); negative = surplus
      final varianceBase = closing != null ? (expectedRemaining - closing) : 0.0;
      final varianceCost = (varianceBase * costPerBase).round();
      if (closing != null) totalVarianceCost += varianceCost;

      rows.add({
        'ingredient_id': iid,
        'ingredient_name': meta['name'],
        'base_unit': baseUnit,
        'requisition_ids': reqAgg[iid]?['requisition_ids'] ?? [],
        'issued_base': issued,
        'friendly_issued': UnitConverter.formatFriendly(issued, baseUnit),
        'theoretical_recipe_used_base': theoretical,
        'friendly_theoretical': UnitConverter.formatFriendly(theoretical, baseUnit),
        'recorded_waste_base': wasted,
        'friendly_waste': UnitConverter.formatFriendly(wasted, baseUnit),
        'expected_remaining_base': expectedRemaining,
        'friendly_expected_remaining': UnitConverter.formatFriendly(expectedRemaining, baseUnit),
        'actual_closing_base': closing,
        'friendly_actual_closing': closing == null ? 'Pending count' : UnitConverter.formatFriendly(closing, baseUnit),
        'variance_base': varianceBase,
        'friendly_variance': closing == null ? '—' : UnitConverter.formatFriendly(varianceBase.abs(), baseUnit),
        'variance_status': closing == null
            ? 'pending_close'
            : (varianceBase > 0.5 ? 'shortage' : (varianceBase < -0.5 ? 'surplus' : 'matched')),
        'variance_cost_paisa': varianceCost,
        'recipe_breakdown': breakdownByIng[iid] ?? [],
      });
    }

    rows.sort((a, b) => asInt(b['variance_cost_paisa']).abs().compareTo(asInt(a['variance_cost_paisa']).abs()));

    return {
      'business_date': businessDate,
      'total_variance_cost_paisa': totalVarianceCost,
      'requisitions': reqRows,
      'reconciliation': rows,
    };
  }

  // ===================== ITEM-WISE INVENTORY & FORECASTING =====================

  Future<Map<String, dynamic>> getItemWiseInventoryAndForecast({int? branchId, int lookbackDays = 14}) async {
    final overview = await getStockOverview(branchId: branchId);
    final summary = (overview['summary_by_ingredient'] as List).cast<Map<String, dynamic>>();
    final supLinks = await listIngredientSuppliers();
    final supByIng = <int, List<Map<String, dynamic>>>{};
    for (final s in supLinks) {
      supByIng.putIfAbsent(asInt(s['ingredient_id']), () => []).add(s);
    }

    final burnRows = await db.queryMaps(
      '''
      SELECT ingredient_id,
             COALESCE(SUM(CASE WHEN movement_type = 'sale_deduction' THEN ABS(quantity_base) ELSE 0 END), 0)::DOUBLE PRECISION AS sale_used_base,
             COALESCE(SUM(CASE WHEN movement_type IN ('waste', 'refund_waste') THEN ABS(quantity_base) ELSE 0 END), 0)::DOUBLE PRECISION AS waste_base
      FROM stock_movements
      WHERE created_at >= NOW() - (@days || ' days')::INTERVAL
        ${branchId != null ? 'AND branch_id = @bid' : ''}
      GROUP BY ingredient_id
      ''',
      params: {'days': lookbackDays.toString(), if (branchId != null) 'bid': branchId},
    );
    final burnByIng = {for (final r in burnRows) asInt(r['ingredient_id']): r};

    final items = <Map<String, dynamic>>[];
    for (final ing in summary) {
      final iid = asInt(ing['ingredient_id']);
      final baseUnit = ing['base_unit'] as String;
      final onHand = asDouble(ing['total_quantity_base']);
      final reorder = asDouble(ing['reorder_level_base']);
      final burn = burnByIng[iid];
      final usedPeriod = asDouble(burn?['sale_used_base']);
      final wastePeriod = asDouble(burn?['waste_base']);
      final dailyBurn = (usedPeriod + wastePeriod) / lookbackDays;
      final forecast7d = dailyBurn * 7;
      final forecast30d = dailyBurn * 30;
      final daysOfCover = dailyBurn > 0 ? double.parse((onHand / dailyBurn).toStringAsFixed(1)) : 999.0;
      final suggestedReorder = (forecast7d + reorder - onHand).clamp(0.0, double.infinity);

      final suppliers = supByIng[iid] ?? [];
      suppliers.sort((a, b) => asInt(a['unit_price_paisa']).compareTo(asInt(b['unit_price_paisa'])));

      items.add({
        ...ing,
        'suppliers': suppliers,
        'supplier_count': suppliers.length,
        'cheapest_supplier': suppliers.isNotEmpty ? suppliers.first : null,
        'daily_avg_usage_base': double.parse(dailyBurn.toStringAsFixed(2)),
        'friendly_daily_usage': UnitConverter.formatFriendly(dailyBurn, baseUnit),
        'forecast_7d_base': double.parse(forecast7d.toStringAsFixed(2)),
        'friendly_forecast_7d': UnitConverter.formatFriendly(forecast7d, baseUnit),
        'forecast_30d_base': double.parse(forecast30d.toStringAsFixed(2)),
        'friendly_forecast_30d': UnitConverter.formatFriendly(forecast30d, baseUnit),
        'days_of_cover': daysOfCover,
        'suggested_reorder_base': double.parse(suggestedReorder.toStringAsFixed(2)),
        'friendly_suggested_reorder': UnitConverter.formatFriendly(suggestedReorder, baseUnit),
        'period_waste_base': wastePeriod,
        'friendly_period_waste': UnitConverter.formatFriendly(wastePeriod, baseUnit),
      });
    }

    items.sort((a, b) => asDouble(a['days_of_cover']).compareTo(asDouble(b['days_of_cover'])));
    return {
      'lookback_days': lookbackDays,
      'total_inventory_value_paisa': overview['total_inventory_value_paisa'],
      'low_stock_count': (overview['low_stock_alerts'] as List).length,
      'items': items,
    };
  }

  Future<Map<String, dynamic>> getStockOverview({int? branchId}) async {
    final where = branchId != null ? 'WHERE sb.branch_id = @bid' : '';
    final params = branchId != null ? {'bid': branchId} : null;

    final balances = await db.queryMaps(
      '''
      SELECT i.id AS ingredient_id, i.sku, i.name, i.base_unit, i.display_unit,
             i.reorder_level_base, i.avg_cost_per_base_paisa,
             sb.branch_id, b.name AS branch_name,
             sb.storage_location_id, sl.name AS storage_location_name,
             COALESCE(sb.quantity_base, 0) AS quantity_base,
             ROUND(COALESCE(sb.quantity_base, 0) * i.avg_cost_per_base_paisa)::BIGINT AS value_paisa
      FROM ingredients i
      LEFT JOIN stock_balances sb ON sb.ingredient_id = i.id
      LEFT JOIN branches b ON b.id = sb.branch_id
      LEFT JOIN storage_locations sl ON sl.id = sb.storage_location_id
      $where
      ORDER BY i.name, b.name, sl.name
      ''',
      params: params,
    );

    final lowStock = <Map<String, dynamic>>[];
    var totalValuationPaisa = 0;

    // Aggregate per ingredient for low stock check
    final totalsByIngredient = <int, Map<String, dynamic>>{};
    for (final row in balances) {
      final iid = asInt(row['ingredient_id']);
      final q = asDouble(row['quantity_base']);
      final val = asInt(row['value_paisa']);
      totalValuationPaisa += val;

      final existing = totalsByIngredient[iid];
      if (existing == null) {
        totalsByIngredient[iid] = {
          'ingredient_id': iid,
          'sku': row['sku'],
          'name': row['name'],
          'base_unit': row['base_unit'],
          'display_unit': row['display_unit'],
          'reorder_level_base': asDouble(row['reorder_level_base']),
          'total_quantity_base': q,
          'total_value_paisa': val,
        };
      } else {
        existing['total_quantity_base'] = (existing['total_quantity_base'] as double) + q;
        existing['total_value_paisa'] = (existing['total_value_paisa'] as int) + val;
      }
    }

    for (final agg in totalsByIngredient.values) {
      final qty = agg['total_quantity_base'] as double;
      final reorder = agg['reorder_level_base'] as double;
      agg['friendly_quantity'] = UnitConverter.formatFriendly(qty, agg['base_unit'] as String);
      agg['friendly_reorder'] = UnitConverter.formatFriendly(reorder, agg['base_unit'] as String);
      if (qty <= reorder) {
        lowStock.add(agg);
      }
    }

    return {
      'balances': balances,
      'summary_by_ingredient': totalsByIngredient.values.toList(),
      'low_stock_alerts': lowStock,
      'total_inventory_value_paisa': totalValuationPaisa,
    };
  }
}
