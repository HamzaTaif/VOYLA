-- 003: Suppliers, purchases, goods received, returns, storage locations, ingredients, stock movements, recipes

CREATE TABLE IF NOT EXISTS storage_locations (
  id BIGSERIAL PRIMARY KEY,
  branch_id BIGINT NOT NULL REFERENCES branches(id),
  code TEXT NOT NULL,
  name TEXT NOT NULL, -- e.g. Main Dry Store, Walk-In Chiller, Espresso Bar Store
  is_default BOOLEAN NOT NULL DEFAULT FALSE,
  UNIQUE (branch_id, code)
);

CREATE TABLE IF NOT EXISTS ingredients (
  id BIGSERIAL PRIMARY KEY,
  business_id BIGINT NOT NULL REFERENCES businesses(id),
  sku TEXT NOT NULL UNIQUE,
  name TEXT NOT NULL,
  base_unit TEXT NOT NULL, -- g | mL | pcs
  display_unit TEXT NOT NULL, -- g | kg | mL | L | pcs
  reorder_level_base NUMERIC(14,3) NOT NULL DEFAULT 0,
  avg_cost_per_base_paisa NUMERIC(14,6) NOT NULL DEFAULT 0, -- weighted average cost in paisa per base unit (e.g. paisa per mL)
  is_active BOOLEAN NOT NULL DEFAULT TRUE,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS stock_balances (
  id BIGSERIAL PRIMARY KEY,
  branch_id BIGINT NOT NULL REFERENCES branches(id),
  storage_location_id BIGINT NOT NULL REFERENCES storage_locations(id),
  ingredient_id BIGINT NOT NULL REFERENCES ingredients(id),
  quantity_base NUMERIC(14,3) NOT NULL DEFAULT 0,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  UNIQUE (branch_id, storage_location_id, ingredient_id)
);

CREATE TABLE IF NOT EXISTS stock_movements (
  id BIGSERIAL PRIMARY KEY,
  branch_id BIGINT NOT NULL REFERENCES branches(id),
  storage_location_id BIGINT NOT NULL REFERENCES storage_locations(id),
  ingredient_id BIGINT NOT NULL REFERENCES ingredients(id),
  movement_type TEXT NOT NULL, -- opening | purchase_receipt | purchase_return | sale_deduction | refund_restock | refund_waste | transfer_out | transfer_in | department_issue | stock_count | adjustment | waste
  quantity_base NUMERIC(14,3) NOT NULL, -- positive = in, negative = out
  unit_entered TEXT NOT NULL,
  quantity_entered NUMERIC(14,3) NOT NULL,
  unit_cost_per_base_paisa NUMERIC(14,6) NOT NULL DEFAULT 0,
  total_cost_paisa BIGINT NOT NULL DEFAULT 0,
  reference_type TEXT NOT NULL DEFAULT '',
  reference_id TEXT NOT NULL DEFAULT '',
  department TEXT NOT NULL DEFAULT '',
  notes TEXT NOT NULL DEFAULT '',
  actor_user_id BIGINT REFERENCES users(id),
  idempotency_key TEXT UNIQUE,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_stock_movements_ing ON stock_movements (ingredient_id, created_at DESC);

CREATE TABLE IF NOT EXISTS recipes (
  id BIGSERIAL PRIMARY KEY,
  menu_item_id BIGINT NOT NULL REFERENCES menu_items(id) ON DELETE CASCADE,
  variant_id BIGINT REFERENCES menu_variants(id) ON DELETE CASCADE,
  yield_quantity NUMERIC(10,3) NOT NULL DEFAULT 1,
  notes TEXT NOT NULL DEFAULT '',
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE UNIQUE INDEX IF NOT EXISTS idx_recipes_item_variant
  ON recipes (menu_item_id, COALESCE(variant_id, 0));

CREATE TABLE IF NOT EXISTS recipe_ingredients (
  id BIGSERIAL PRIMARY KEY,
  recipe_id BIGINT NOT NULL REFERENCES recipes(id) ON DELETE CASCADE,
  ingredient_id BIGINT NOT NULL REFERENCES ingredients(id),
  quantity_entered NUMERIC(14,3) NOT NULL,
  unit_entered TEXT NOT NULL,
  quantity_base NUMERIC(14,3) NOT NULL,
  UNIQUE (recipe_id, ingredient_id)
);

CREATE TABLE IF NOT EXISTS suppliers (
  id BIGSERIAL PRIMARY KEY,
  business_id BIGINT NOT NULL REFERENCES businesses(id),
  code TEXT NOT NULL UNIQUE,
  name TEXT NOT NULL,
  contact_person TEXT NOT NULL DEFAULT '',
  phone TEXT NOT NULL DEFAULT '',
  email TEXT NOT NULL DEFAULT '',
  address TEXT NOT NULL DEFAULT '',
  ntn TEXT NOT NULL DEFAULT '',
  payment_terms_days INTEGER NOT NULL DEFAULT 15,
  opening_balance_paisa BIGINT NOT NULL DEFAULT 0,
  is_active BOOLEAN NOT NULL DEFAULT TRUE,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS purchase_orders (
  id BIGSERIAL PRIMARY KEY,
  branch_id BIGINT NOT NULL REFERENCES branches(id),
  supplier_id BIGINT NOT NULL REFERENCES suppliers(id),
  po_number TEXT NOT NULL UNIQUE,
  status TEXT NOT NULL DEFAULT 'draft', -- draft | ordered | partially_received | received | cancelled
  expected_date DATE,
  total_paisa BIGINT NOT NULL DEFAULT 0,
  notes TEXT NOT NULL DEFAULT '',
  created_by_user_id BIGINT REFERENCES users(id),
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS purchase_order_lines (
  id BIGSERIAL PRIMARY KEY,
  purchase_order_id BIGINT NOT NULL REFERENCES purchase_orders(id) ON DELETE CASCADE,
  ingredient_id BIGINT NOT NULL REFERENCES ingredients(id),
  quantity_entered NUMERIC(14,3) NOT NULL,
  unit_entered TEXT NOT NULL,
  quantity_base NUMERIC(14,3) NOT NULL,
  unit_price_paisa BIGINT NOT NULL,
  line_total_paisa BIGINT NOT NULL
);

CREATE TABLE IF NOT EXISTS supplier_invoices (
  id BIGSERIAL PRIMARY KEY,
  branch_id BIGINT NOT NULL REFERENCES branches(id),
  supplier_id BIGINT NOT NULL REFERENCES suppliers(id),
  purchase_order_id BIGINT REFERENCES purchase_orders(id),
  storage_location_id BIGINT NOT NULL REFERENCES storage_locations(id),
  invoice_number TEXT NOT NULL,
  voucher_number TEXT NOT NULL UNIQUE,
  invoice_date DATE NOT NULL,
  due_date DATE NOT NULL,
  subtotal_paisa BIGINT NOT NULL,
  tax_paisa BIGINT NOT NULL DEFAULT 0,
  total_paisa BIGINT NOT NULL,
  paid_paisa BIGINT NOT NULL DEFAULT 0,
  status TEXT NOT NULL DEFAULT 'posted', -- posted | partially_paid | paid | reversed
  stock_received BOOLEAN NOT NULL DEFAULT FALSE,
  received_at TIMESTAMPTZ,
  notes TEXT NOT NULL DEFAULT '',
  created_by_user_id BIGINT REFERENCES users(id),
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  -- Duplicate supplier invoice prevention!
  UNIQUE (supplier_id, invoice_number)
);

CREATE TABLE IF NOT EXISTS supplier_invoice_lines (
  id BIGSERIAL PRIMARY KEY,
  supplier_invoice_id BIGINT NOT NULL REFERENCES supplier_invoices(id) ON DELETE CASCADE,
  ingredient_id BIGINT NOT NULL REFERENCES ingredients(id),
  quantity_entered NUMERIC(14,3) NOT NULL,
  unit_entered TEXT NOT NULL,
  quantity_base NUMERIC(14,3) NOT NULL,
  unit_price_paisa BIGINT NOT NULL,
  line_total_paisa BIGINT NOT NULL
);

CREATE TABLE IF NOT EXISTS purchase_returns (
  id BIGSERIAL PRIMARY KEY,
  branch_id BIGINT NOT NULL REFERENCES branches(id),
  supplier_id BIGINT NOT NULL REFERENCES suppliers(id),
  supplier_invoice_id BIGINT REFERENCES supplier_invoices(id),
  return_number TEXT NOT NULL UNIQUE,
  return_date DATE NOT NULL,
  total_paisa BIGINT NOT NULL,
  reason TEXT NOT NULL DEFAULT '',
  created_by_user_id BIGINT REFERENCES users(id),
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
