-- 009: Enterprise Operations, Anti-Theft Security, KOT Violations/Replacements,
--      SadaPay, Multi-Supplier Ingredients, Categorized Wastage, Raw Material Reconciliation,
--      Safe/Petty Cash, Fingerprint Attendance, High-Value PIN Guard, and Concurrency Sequences.

-- ============================================================================
-- 1. Concurrency-safe PostgreSQL sequences (fixes document-number timing races)
-- ============================================================================
CREATE SEQUENCE IF NOT EXISTS order_number_seq START 1;
CREATE SEQUENCE IF NOT EXISTS invoice_number_seq START 1;
CREATE SEQUENCE IF NOT EXISTS refund_number_seq START 1;
CREATE SEQUENCE IF NOT EXISTS journal_voucher_seq START 1;
CREATE SEQUENCE IF NOT EXISTS po_number_seq START 1;
CREATE SEQUENCE IF NOT EXISTS supplier_voucher_seq START 1;
CREATE SEQUENCE IF NOT EXISTS return_number_seq START 1;
CREATE SEQUENCE IF NOT EXISTS supplier_payment_seq START 1;
CREATE SEQUENCE IF NOT EXISTS kot_number_seq START 1;
CREATE SEQUENCE IF NOT EXISTS safe_tx_seq START 1;
CREATE SEQUENCE IF NOT EXISTS petty_cash_seq START 1;

SELECT setval('order_number_seq', GREATEST((SELECT COUNT(*) FROM orders), 1), true);
SELECT setval('invoice_number_seq', GREATEST((SELECT COUNT(*) FROM orders WHERE invoice_number IS NOT NULL), 1), true);
SELECT setval('refund_number_seq', GREATEST((SELECT COUNT(*) FROM order_refunds), 1), true);
SELECT setval('journal_voucher_seq', GREATEST((SELECT COUNT(*) FROM journal_entries), 1), true);
SELECT setval('po_number_seq', GREATEST((SELECT COUNT(*) FROM purchase_orders), 1), true);
SELECT setval('supplier_voucher_seq', GREATEST((SELECT COUNT(*) FROM supplier_invoices), 1), true);
SELECT setval('return_number_seq', GREATEST((SELECT COUNT(*) FROM purchase_returns), 1), true);
SELECT setval('supplier_payment_seq', GREATEST((SELECT COUNT(*) FROM supplier_payments), 1), true);

-- ============================================================================
-- 2. Business security guard settings & high-value bill protection
-- ============================================================================
ALTER TABLE businesses
  ADD COLUMN IF NOT EXISTS high_value_bill_threshold_paisa BIGINT NOT NULL DEFAULT 1200000,
  ADD COLUMN IF NOT EXISTS sensitive_access_pin_hash TEXT,
  ADD COLUMN IF NOT EXISTS max_logins_per_hour_alert INTEGER NOT NULL DEFAULT 5,
  ADD COLUMN IF NOT EXISTS auto_screenshot_on_suspicious BOOLEAN NOT NULL DEFAULT TRUE;

-- ============================================================================
-- 3. Staff biometric/fingerprint enrollment, server numbers & attendance fixes
-- ============================================================================
ALTER TABLE users
  ADD COLUMN IF NOT EXISTS server_code TEXT NOT NULL DEFAULT '',
  ADD COLUMN IF NOT EXISTS fingerprint_template_id TEXT,
  ADD COLUMN IF NOT EXISTS biometric_device_uid TEXT,
  ADD COLUMN IF NOT EXISTS fingerprint_enrolled_at TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS failed_login_count INTEGER NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS locked_until TIMESTAMPTZ;

CREATE UNIQUE INDEX IF NOT EXISTS idx_users_fingerprint_template
  ON users (fingerprint_template_id) WHERE fingerprint_template_id IS NOT NULL AND fingerprint_template_id <> '';

CREATE UNIQUE INDEX IF NOT EXISTS idx_users_biometric_device_uid
  ON users (biometric_device_uid) WHERE biometric_device_uid IS NOT NULL AND biometric_device_uid <> '';

ALTER TABLE staff_attendance
  ADD COLUMN IF NOT EXISTS verification_method TEXT NOT NULL DEFAULT 'pin',
  ADD COLUMN IF NOT EXISTS biometric_confidence NUMERIC(5,2),
  ADD COLUMN IF NOT EXISTS device_id TEXT NOT NULL DEFAULT '',
  ADD COLUMN IF NOT EXISTS scheduled_start_time TEXT NOT NULL DEFAULT '',
  ADD COLUMN IF NOT EXISTS late_minutes INTEGER NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS edited_by_user_id BIGINT REFERENCES users(id),
  ADD COLUMN IF NOT EXISTS edit_reason TEXT NOT NULL DEFAULT '';

-- Close any duplicate open attendance rows before adding partial unique index
WITH ranked AS (
  SELECT id, ROW_NUMBER() OVER (PARTITION BY user_id ORDER BY id DESC) AS rn
  FROM staff_attendance
  WHERE status = 'clocked_in'
)
UPDATE staff_attendance
SET status = 'clocked_out',
    clock_out_at = COALESCE(clock_out_at, NOW()),
    worked_minutes = GREATEST(1, EXTRACT(EPOCH FROM (COALESCE(clock_out_at, NOW()) - clock_in_at))::INTEGER / 60)
WHERE id IN (SELECT id FROM ranked WHERE rn > 1);

CREATE UNIQUE INDEX IF NOT EXISTS idx_attendance_one_open_per_user
  ON staff_attendance (user_id) WHERE status = 'clocked_in';

-- ============================================================================
-- 4. Orders & Order Items: Server No, Punch Comment, KOT Print & Violations
-- ============================================================================
ALTER TABLE orders
  ADD COLUMN IF NOT EXISTS server_no TEXT NOT NULL DEFAULT '',
  ADD COLUMN IF NOT EXISTS punch_comment TEXT NOT NULL DEFAULT '',
  ADD COLUMN IF NOT EXISTS high_value_pin_verified BOOLEAN NOT NULL DEFAULT FALSE,
  ADD COLUMN IF NOT EXISTS high_value_verified_by BIGINT REFERENCES users(id);

ALTER TABLE order_items
  ADD COLUMN IF NOT EXISTS kot_printed BOOLEAN NOT NULL DEFAULT FALSE,
  ADD COLUMN IF NOT EXISTS kot_printed_at TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS kot_number TEXT NOT NULL DEFAULT '',
  ADD COLUMN IF NOT EXISTS item_status TEXT NOT NULL DEFAULT 'active',
  ADD COLUMN IF NOT EXISTS violation_type TEXT NOT NULL DEFAULT '',
  ADD COLUMN IF NOT EXISTS violation_reason TEXT NOT NULL DEFAULT '',
  ADD COLUMN IF NOT EXISTS violated_by_user_id BIGINT REFERENCES users(id),
  ADD COLUMN IF NOT EXISTS violation_approved_by BIGINT REFERENCES users(id),
  ADD COLUMN IF NOT EXISTS replaced_by_item_id BIGINT REFERENCES order_items(id);

CREATE TABLE IF NOT EXISTS order_item_violations (
  id BIGSERIAL PRIMARY KEY,
  branch_id BIGINT NOT NULL REFERENCES branches(id),
  order_id BIGINT NOT NULL REFERENCES orders(id) ON DELETE CASCADE,
  order_item_id BIGINT NOT NULL REFERENCES order_items(id) ON DELETE CASCADE,
  menu_item_id BIGINT NOT NULL REFERENCES menu_items(id),
  variant_id BIGINT REFERENCES menu_variants(id),
  item_name TEXT NOT NULL,
  quantity_violated INTEGER NOT NULL DEFAULT 1,
  item_value_paisa BIGINT NOT NULL DEFAULT 0,
  kot_was_printed BOOLEAN NOT NULL DEFAULT FALSE,
  made_status TEXT NOT NULL DEFAULT 'unmade', -- made | unmade
  comment TEXT NOT NULL,
  replacement_order_item_id BIGINT REFERENCES order_items(id),
  replacement_item_name TEXT NOT NULL DEFAULT '',
  wasted_ingredients_json JSONB NOT NULL DEFAULT '[]'::JSONB,
  waste_cost_paisa BIGINT NOT NULL DEFAULT 0,
  actor_user_id BIGINT NOT NULL REFERENCES users(id),
  approved_by_user_id BIGINT REFERENCES users(id),
  business_date DATE NOT NULL DEFAULT ((NOW() AT TIME ZONE 'Asia/Karachi')::DATE),
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_violations_branch_date
  ON order_item_violations (branch_id, business_date DESC);

-- ============================================================================
-- 5. Multi-Supplier per Ingredient, Categorized Wastage & Raw Material Tracking
-- ============================================================================
CREATE TABLE IF NOT EXISTS ingredient_suppliers (
  id BIGSERIAL PRIMARY KEY,
  ingredient_id BIGINT NOT NULL REFERENCES ingredients(id) ON DELETE CASCADE,
  supplier_id BIGINT NOT NULL REFERENCES suppliers(id) ON DELETE CASCADE,
  supplier_sku TEXT NOT NULL DEFAULT '',
  unit_price_paisa BIGINT NOT NULL DEFAULT 0,
  unit_entered TEXT NOT NULL DEFAULT 'kg',
  pack_size_base NUMERIC(14,3) NOT NULL DEFAULT 1000,
  lead_time_days INTEGER NOT NULL DEFAULT 1,
  is_preferred BOOLEAN NOT NULL DEFAULT FALSE,
  quality_rating NUMERIC(3,1) NOT NULL DEFAULT 5.0,
  notes TEXT NOT NULL DEFAULT '',
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  UNIQUE (ingredient_id, supplier_id)
);

CREATE INDEX IF NOT EXISTS idx_ing_suppliers_ing ON ingredient_suppliers (ingredient_id);
CREATE INDEX IF NOT EXISTS idx_ing_suppliers_sup ON ingredient_suppliers (supplier_id);

ALTER TABLE stock_movements
  ADD COLUMN IF NOT EXISTS waste_source TEXT NOT NULL DEFAULT '',
  ADD COLUMN IF NOT EXISTS supplier_id BIGINT REFERENCES suppliers(id),
  ADD COLUMN IF NOT EXISTS raw_quantity_base NUMERIC(14,3),
  ADD COLUMN IF NOT EXISTS ready_quantity_base NUMERIC(14,3);

CREATE TABLE IF NOT EXISTS raw_material_requisitions (
  id BIGSERIAL PRIMARY KEY,
  branch_id BIGINT NOT NULL REFERENCES branches(id),
  business_date DATE NOT NULL DEFAULT ((NOW() AT TIME ZONE 'Asia/Karachi')::DATE),
  ingredient_id BIGINT NOT NULL REFERENCES ingredients(id),
  storage_location_id BIGINT NOT NULL REFERENCES storage_locations(id),
  department TEXT NOT NULL DEFAULT 'Kitchen',
  issued_quantity_base NUMERIC(14,3) NOT NULL,
  unit_entered TEXT NOT NULL,
  issued_quantity_entered NUMERIC(14,3) NOT NULL,
  closing_counted_base NUMERIC(14,3),
  unit_cost_per_base_paisa NUMERIC(14,6) NOT NULL DEFAULT 0,
  notes TEXT NOT NULL DEFAULT '',
  issued_by_user_id BIGINT REFERENCES users(id),
  closed_by_user_id BIGINT REFERENCES users(id),
  closed_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_raw_req_branch_date
  ON raw_material_requisitions (branch_id, business_date DESC);

-- ============================================================================
-- 6. Safe Account, Open/End Shift Channels & Real-Time Petty Cash ("Patty Chat")
-- ============================================================================
CREATE TABLE IF NOT EXISTS safe_transactions (
  id BIGSERIAL PRIMARY KEY,
  branch_id BIGINT NOT NULL REFERENCES branches(id),
  tx_number TEXT NOT NULL UNIQUE,
  tx_type TEXT NOT NULL, -- deposit_from_till | owner_deposit | owner_withdrawal | bank_deposit | expense_payout
  amount_paisa BIGINT NOT NULL CHECK (amount_paisa > 0),
  payment_channel TEXT NOT NULL DEFAULT 'cash',
  shift_id BIGINT REFERENCES cashier_shifts(id),
  reason TEXT NOT NULL,
  actor_user_id BIGINT NOT NULL REFERENCES users(id),
  approved_by_user_id BIGINT REFERENCES users(id),
  business_date DATE NOT NULL DEFAULT ((NOW() AT TIME ZONE 'Asia/Karachi')::DATE),
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_safe_tx_branch_date
  ON safe_transactions (branch_id, business_date DESC);

CREATE TABLE IF NOT EXISTS petty_cash_advances (
  id BIGSERIAL PRIMARY KEY,
  branch_id BIGINT NOT NULL REFERENCES branches(id),
  shift_id BIGINT REFERENCES cashier_shifts(id),
  advance_number TEXT NOT NULL UNIQUE,
  taken_by_name TEXT NOT NULL,
  taken_by_user_id BIGINT REFERENCES users(id),
  purpose TEXT NOT NULL,
  cash_taken_paisa BIGINT NOT NULL CHECK (cash_taken_paisa > 0),
  actual_spent_paisa BIGINT,
  change_returned_paisa BIGINT,
  status TEXT NOT NULL DEFAULT 'pending_settlement', -- pending_settlement | settled | disputed
  receipt_note TEXT NOT NULL DEFAULT '',
  taken_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  settled_at TIMESTAMPTZ,
  settled_by_user_id BIGINT REFERENCES users(id)
);

CREATE INDEX IF NOT EXISTS idx_petty_cash_status
  ON petty_cash_advances (branch_id, status, taken_at DESC);

ALTER TABLE cashier_shifts
  ADD COLUMN IF NOT EXISTS sadapay_sales_paisa BIGINT NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS card_sales_paisa BIGINT NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS safe_transfers_paisa BIGINT NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS pending_petty_cash_paisa BIGINT NOT NULL DEFAULT 0;

-- ============================================================================
-- 7. Security Center: Login Logs, Anti-Theft Incidents, Auto Screenshots, Hash Chain
-- ============================================================================
CREATE TABLE IF NOT EXISTS user_login_logs (
  id BIGSERIAL PRIMARY KEY,
  business_id BIGINT REFERENCES businesses(id),
  branch_id BIGINT REFERENCES branches(id),
  user_id BIGINT REFERENCES users(id),
  username_attempted TEXT NOT NULL DEFAULT '',
  event_type TEXT NOT NULL, -- login_success | login_failed | logout | pin_verify_success | pin_verify_failed | high_value_access
  ip_address TEXT NOT NULL DEFAULT '',
  device_info TEXT NOT NULL DEFAULT '',
  is_suspicious BOOLEAN NOT NULL DEFAULT FALSE,
  suspicious_reason TEXT NOT NULL DEFAULT '',
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_login_logs_user_created
  ON user_login_logs (user_id, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_login_logs_created
  ON user_login_logs (created_at DESC);

CREATE TABLE IF NOT EXISTS security_incidents (
  id BIGSERIAL PRIMARY KEY,
  branch_id BIGINT REFERENCES branches(id),
  actor_user_id BIGINT REFERENCES users(id),
  actor_username TEXT NOT NULL DEFAULT '',
  incident_type TEXT NOT NULL,
  severity TEXT NOT NULL DEFAULT 'high', -- low | medium | high | critical
  title TEXT NOT NULL,
  description TEXT NOT NULL DEFAULT '',
  route_name TEXT NOT NULL DEFAULT '',
  entity_type TEXT NOT NULL DEFAULT '',
  entity_id TEXT NOT NULL DEFAULT '',
  amount_paisa BIGINT NOT NULL DEFAULT 0,
  metadata_json JSONB NOT NULL DEFAULT '{}'::JSONB,
  screenshot_base64 TEXT,
  is_reviewed BOOLEAN NOT NULL DEFAULT FALSE,
  reviewed_by_user_id BIGINT REFERENCES users(id),
  reviewed_at TIMESTAMPTZ,
  prev_hash TEXT NOT NULL DEFAULT '',
  entry_hash TEXT NOT NULL DEFAULT '',
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_security_incidents_created
  ON security_incidents (created_at DESC);

ALTER TABLE audit_logs
  ADD COLUMN IF NOT EXISTS prev_hash TEXT NOT NULL DEFAULT '',
  ADD COLUMN IF NOT EXISTS entry_hash TEXT NOT NULL DEFAULT '';

-- ============================================================================
-- 8. KPRA Payment Channel Breakdown & Additional Chart of Accounts
-- ============================================================================
ALTER TABLE kpra_invoices
  ADD COLUMN IF NOT EXISTS payment_channel TEXT NOT NULL DEFAULT 'cash',
  ADD COLUMN IF NOT EXISTS payment_breakdown_json JSONB NOT NULL DEFAULT '[]'::JSONB;

-- Backfill existing KPRA invoices with actual payment channel from order_payments
UPDATE kpra_invoices ki
SET payment_channel = COALESCE((
  SELECT CASE
    WHEN COUNT(DISTINCT op.payment_method) > 1 THEN 'split'
    ELSE MIN(op.payment_method)
  END
  FROM order_payments op
  WHERE op.order_id = ki.order_id
), CASE WHEN ki.payment_mode = 2 THEN 'card' ELSE 'cash' END)
WHERE ki.payment_channel = 'cash' AND EXISTS (
  SELECT 1 FROM order_payments op WHERE op.order_id = ki.order_id AND op.payment_method <> 'cash'
);

-- Add Safe Vault Cash (1015) and SadaPay Account (1035) to Chart of Accounts
INSERT INTO accounts (business_id, code, name, account_type, sub_type, is_system)
SELECT id, '1015', 'Safe / Vault Cash', 'asset', 'cash', TRUE FROM businesses
ON CONFLICT (code) DO NOTHING;

INSERT INTO accounts (business_id, code, name, account_type, sub_type, is_system)
SELECT id, '1035', 'SadaPay Account', 'asset', 'bank', TRUE FROM businesses
ON CONFLICT (code) DO NOTHING;
