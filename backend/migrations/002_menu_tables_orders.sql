-- 002: Menu, variants, modifiers, combos, promotions, printers, tables, reservations, waitlist, shifts, orders, payments, refunds

CREATE TABLE IF NOT EXISTS printers (
  id BIGSERIAL PRIMARY KEY,
  branch_id BIGINT NOT NULL REFERENCES branches(id),
  name TEXT NOT NULL,
  role TEXT NOT NULL DEFAULT 'receipt', -- receipt | kitchen
  station TEXT NOT NULL DEFAULT 'all',  -- all | espresso_bar | hot_kitchen | bakery
  paper_width_mm INTEGER NOT NULL DEFAULT 80, -- 58 | 80
  connection_type TEXT NOT NULL DEFAULT 'network', -- network | windows_spooler | simulated
  host TEXT NOT NULL DEFAULT '127.0.0.1',
  port INTEGER NOT NULL DEFAULT 9100,
  device_name TEXT NOT NULL DEFAULT '',
  is_default BOOLEAN NOT NULL DEFAULT FALSE,
  is_active BOOLEAN NOT NULL DEFAULT TRUE,
  last_test_status TEXT NOT NULL DEFAULT 'untested',
  last_test_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS menu_categories (
  id BIGSERIAL PRIMARY KEY,
  business_id BIGINT NOT NULL REFERENCES businesses(id),
  name TEXT NOT NULL,
  sort_order INTEGER NOT NULL DEFAULT 0,
  kitchen_station TEXT NOT NULL DEFAULT 'espresso_bar',
  is_active BOOLEAN NOT NULL DEFAULT TRUE,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS menu_items (
  id BIGSERIAL PRIMARY KEY,
  business_id BIGINT NOT NULL REFERENCES businesses(id),
  category_id BIGINT NOT NULL REFERENCES menu_categories(id),
  sku TEXT NOT NULL UNIQUE,
  name TEXT NOT NULL,
  description TEXT NOT NULL DEFAULT '',
  base_price_paisa BIGINT NOT NULL,
  kitchen_station TEXT NOT NULL DEFAULT 'espresso_bar',
  is_combo BOOLEAN NOT NULL DEFAULT FALSE,
  is_sold_out BOOLEAN NOT NULL DEFAULT FALSE,
  is_active BOOLEAN NOT NULL DEFAULT TRUE,
  image_url TEXT NOT NULL DEFAULT '',
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS menu_variants (
  id BIGSERIAL PRIMARY KEY,
  menu_item_id BIGINT NOT NULL REFERENCES menu_items(id) ON DELETE CASCADE,
  name TEXT NOT NULL, -- e.g. Small, Regular, Large
  price_delta_paisa BIGINT NOT NULL DEFAULT 0,
  is_default BOOLEAN NOT NULL DEFAULT FALSE,
  is_sold_out BOOLEAN NOT NULL DEFAULT FALSE,
  UNIQUE (menu_item_id, name)
);

CREATE TABLE IF NOT EXISTS menu_modifiers (
  id BIGSERIAL PRIMARY KEY,
  business_id BIGINT NOT NULL REFERENCES businesses(id),
  group_name TEXT NOT NULL DEFAULT 'Extras',
  name TEXT NOT NULL, -- e.g. Extra Espresso Shot, Oat Milk, Whipped Cream
  price_paisa BIGINT NOT NULL DEFAULT 0,
  is_active BOOLEAN NOT NULL DEFAULT TRUE
);

CREATE TABLE IF NOT EXISTS menu_item_modifiers (
  menu_item_id BIGINT NOT NULL REFERENCES menu_items(id) ON DELETE CASCADE,
  modifier_id BIGINT NOT NULL REFERENCES menu_modifiers(id) ON DELETE CASCADE,
  PRIMARY KEY (menu_item_id, modifier_id)
);

CREATE TABLE IF NOT EXISTS combo_components (
  id BIGSERIAL PRIMARY KEY,
  combo_item_id BIGINT NOT NULL REFERENCES menu_items(id) ON DELETE CASCADE,
  component_item_id BIGINT NOT NULL REFERENCES menu_items(id),
  component_variant_id BIGINT REFERENCES menu_variants(id),
  quantity INTEGER NOT NULL DEFAULT 1
);

CREATE TABLE IF NOT EXISTS promotions (
  id BIGSERIAL PRIMARY KEY,
  business_id BIGINT NOT NULL REFERENCES businesses(id),
  code TEXT NOT NULL UNIQUE,
  name TEXT NOT NULL,
  discount_type TEXT NOT NULL DEFAULT 'percent', -- percent | fixed_paisa
  discount_value BIGINT NOT NULL DEFAULT 0, -- basis points for percent (e.g. 1000 = 10%) OR paisa for fixed
  min_order_paisa BIGINT NOT NULL DEFAULT 0,
  starts_at TIMESTAMPTZ,
  ends_at TIMESTAMPTZ,
  is_active BOOLEAN NOT NULL DEFAULT TRUE,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS dining_tables (
  id BIGSERIAL PRIMARY KEY,
  branch_id BIGINT NOT NULL REFERENCES branches(id),
  table_number TEXT NOT NULL,
  floor_area TEXT NOT NULL DEFAULT 'Main Hall',
  capacity INTEGER NOT NULL DEFAULT 4,
  status TEXT NOT NULL DEFAULT 'available', -- available | occupied | reserved | joined
  joined_with_table_id BIGINT REFERENCES dining_tables(id),
  current_order_id BIGINT,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  UNIQUE (branch_id, table_number)
);

CREATE TABLE IF NOT EXISTS reservations (
  id BIGSERIAL PRIMARY KEY,
  branch_id BIGINT NOT NULL REFERENCES branches(id),
  table_id BIGINT REFERENCES dining_tables(id),
  customer_name TEXT NOT NULL,
  customer_phone TEXT NOT NULL,
  party_size INTEGER NOT NULL,
  reserved_for TIMESTAMPTZ NOT NULL,
  notes TEXT NOT NULL DEFAULT '',
  status TEXT NOT NULL DEFAULT 'confirmed', -- confirmed | seated | completed | cancelled | no_show
  created_by_user_id BIGINT REFERENCES users(id),
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS waitlist_entries (
  id BIGSERIAL PRIMARY KEY,
  branch_id BIGINT NOT NULL REFERENCES branches(id),
  customer_name TEXT NOT NULL,
  customer_phone TEXT NOT NULL,
  party_size INTEGER NOT NULL,
  notes TEXT NOT NULL DEFAULT '',
  status TEXT NOT NULL DEFAULT 'waiting', -- waiting | seated | cancelled
  seated_table_id BIGINT REFERENCES dining_tables(id),
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  seated_at TIMESTAMPTZ
);

CREATE TABLE IF NOT EXISTS cashier_shifts (
  id BIGSERIAL PRIMARY KEY,
  branch_id BIGINT NOT NULL REFERENCES branches(id),
  register_id BIGINT NOT NULL REFERENCES registers(id),
  opened_by_user_id BIGINT NOT NULL REFERENCES users(id),
  closed_by_user_id BIGINT REFERENCES users(id),
  opened_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  closed_at TIMESTAMPTZ,
  status TEXT NOT NULL DEFAULT 'open', -- open | closed
  opening_cash_paisa BIGINT NOT NULL DEFAULT 0,
  expected_cash_paisa BIGINT NOT NULL DEFAULT 0,
  counted_cash_paisa BIGINT,
  cash_difference_paisa BIGINT,
  notes TEXT NOT NULL DEFAULT ''
);

CREATE TABLE IF NOT EXISTS shift_cash_movements (
  id BIGSERIAL PRIMARY KEY,
  shift_id BIGINT NOT NULL REFERENCES cashier_shifts(id) ON DELETE CASCADE,
  movement_type TEXT NOT NULL, -- cash_in | cash_out
  amount_paisa BIGINT NOT NULL,
  reason TEXT NOT NULL,
  actor_user_id BIGINT NOT NULL REFERENCES users(id),
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS customers (
  id BIGSERIAL PRIMARY KEY,
  business_id BIGINT NOT NULL REFERENCES businesses(id),
  full_name TEXT NOT NULL,
  phone TEXT NOT NULL UNIQUE,
  email TEXT NOT NULL DEFAULT '',
  loyalty_points INTEGER NOT NULL DEFAULT 0,
  total_visits INTEGER NOT NULL DEFAULT 0,
  total_spent_paisa BIGINT NOT NULL DEFAULT 0,
  notes TEXT NOT NULL DEFAULT '',
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS orders (
  id BIGSERIAL PRIMARY KEY,
  branch_id BIGINT NOT NULL REFERENCES branches(id),
  register_id BIGINT REFERENCES registers(id),
  shift_id BIGINT REFERENCES cashier_shifts(id),
  order_number TEXT NOT NULL UNIQUE,
  invoice_number TEXT UNIQUE,
  order_type TEXT NOT NULL DEFAULT 'dine_in', -- dine_in | takeaway | pickup | delivery
  order_source TEXT NOT NULL DEFAULT 'counter', -- counter | waiter_app | phone | online_menu
  status TEXT NOT NULL DEFAULT 'open', -- pending_review | open | held | completed | voided | refunded | partially_refunded
  table_id BIGINT REFERENCES dining_tables(id),
  guest_count INTEGER NOT NULL DEFAULT 1,
  customer_id BIGINT REFERENCES customers(id),
  customer_name TEXT NOT NULL DEFAULT '',
  customer_phone TEXT NOT NULL DEFAULT '',
  delivery_address TEXT NOT NULL DEFAULT '',
  waiter_user_id BIGINT REFERENCES users(id),
  cashier_user_id BIGINT REFERENCES users(id),
  subtotal_paisa BIGINT NOT NULL DEFAULT 0,
  discount_paisa BIGINT NOT NULL DEFAULT 0,
  discount_reason TEXT NOT NULL DEFAULT '',
  promo_code TEXT NOT NULL DEFAULT '',
  tax_rate NUMERIC(5,2) NOT NULL DEFAULT 16.00,
  tax_paisa BIGINT NOT NULL DEFAULT 0,
  total_paisa BIGINT NOT NULL DEFAULT 0,
  paid_paisa BIGINT NOT NULL DEFAULT 0,
  change_paisa BIGINT NOT NULL DEFAULT 0,
  loyalty_points_earned INTEGER NOT NULL DEFAULT 0,
  loyalty_points_redeemed INTEGER NOT NULL DEFAULT 0,
  notes TEXT NOT NULL DEFAULT '',
  idempotency_key TEXT UNIQUE,
  is_offline_origin BOOLEAN NOT NULL DEFAULT FALSE,
  business_date DATE NOT NULL DEFAULT ((NOW() AT TIME ZONE 'Asia/Karachi')::DATE),
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  completed_at TIMESTAMPTZ,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_orders_branch_date ON orders (branch_id, business_date, status);
CREATE INDEX IF NOT EXISTS idx_orders_completed ON orders (completed_at);

CREATE TABLE IF NOT EXISTS order_items (
  id BIGSERIAL PRIMARY KEY,
  order_id BIGINT NOT NULL REFERENCES orders(id) ON DELETE CASCADE,
  menu_item_id BIGINT NOT NULL REFERENCES menu_items(id),
  variant_id BIGINT REFERENCES menu_variants(id),
  item_name TEXT NOT NULL,
  variant_name TEXT NOT NULL DEFAULT '',
  quantity INTEGER NOT NULL DEFAULT 1,
  unit_price_paisa BIGINT NOT NULL,
  modifiers_price_paisa BIGINT NOT NULL DEFAULT 0,
  line_total_paisa BIGINT NOT NULL,
  modifiers_json JSONB NOT NULL DEFAULT '[]'::JSONB,
  notes TEXT NOT NULL DEFAULT '',
  guest_label TEXT NOT NULL DEFAULT 'Guest 1',
  kitchen_station TEXT NOT NULL DEFAULT 'espresso_bar',
  kitchen_status TEXT NOT NULL DEFAULT 'new', -- new | preparing | ready | served
  sent_to_kitchen_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  kitchen_updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  refunded_quantity INTEGER NOT NULL DEFAULT 0
);

CREATE INDEX IF NOT EXISTS idx_order_items_kds ON order_items (kitchen_station, kitchen_status);

CREATE TABLE IF NOT EXISTS order_payments (
  id BIGSERIAL PRIMARY KEY,
  order_id BIGINT NOT NULL REFERENCES orders(id) ON DELETE CASCADE,
  shift_id BIGINT REFERENCES cashier_shifts(id),
  payment_method TEXT NOT NULL, -- cash | card | jazzcash | easypaisa | bank_transfer | loyalty_points
  amount_paisa BIGINT NOT NULL,
  tendered_paisa BIGINT NOT NULL DEFAULT 0,
  change_paisa BIGINT NOT NULL DEFAULT 0,
  reference_no TEXT NOT NULL DEFAULT '',
  guest_label TEXT NOT NULL DEFAULT '',
  recorded_by_user_id BIGINT REFERENCES users(id),
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS order_refunds (
  id BIGSERIAL PRIMARY KEY,
  order_id BIGINT NOT NULL REFERENCES orders(id),
  refund_number TEXT NOT NULL UNIQUE,
  refund_type TEXT NOT NULL, -- full | partial | void
  amount_paisa BIGINT NOT NULL, -- pre-tax refund amount
  tax_paisa BIGINT NOT NULL,
  total_paisa BIGINT NOT NULL,
  payment_method TEXT NOT NULL DEFAULT 'cash',
  reason TEXT NOT NULL,
  restock_inventory BOOLEAN NOT NULL DEFAULT FALSE, -- prepared food does NOT auto-return by default!
  requested_by_user_id BIGINT NOT NULL REFERENCES users(id),
  approved_by_user_id BIGINT NOT NULL REFERENCES users(id),
  items_json JSONB NOT NULL DEFAULT '[]'::JSONB,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
