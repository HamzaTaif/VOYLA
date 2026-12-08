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
        actor_user_id, idempotency_key
      ) VALUES (
        @bid, @slid, @iid, @mtype,
        @qbase, @uent, @qent, @ucost,
        @tcost, @rtype, @rid, @dept, @notes,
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
      WHERE oi.order_id = @oid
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
    required AuthUser actor,
  }) async {
    security.requirePermission(actor, Permissions.inventoryAdjust);
    return db.runTx((tx) async {
      final mv = await recordMovement(
        branchId: branchId,
        storageLocationId: storageLocationId,
        ingredientId: ingredientId,
        movementType: movementType,
        quantityEntered: quantity,
        unitEntered: unit,
        isInbound: isInbound,
        department: department,
        notes: notes,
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
          description: 'Inventory $movementType: $notes',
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
        after: {'quantity': quantity, 'unit': unit, 'is_inbound': isInbound, 'cost_paisa': cost},
        session: tx,
      );
      return mv;
    });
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
