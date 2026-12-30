-- Migration 010: Customer retention tracking, inactive check & win-back discount offers

ALTER TABLE customers
  ADD COLUMN IF NOT EXISTS winback_discount_type TEXT NOT NULL DEFAULT '',
  ADD COLUMN IF NOT EXISTS winback_discount_value INTEGER NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS winback_discount_reason TEXT NOT NULL DEFAULT '',
  ADD COLUMN IF NOT EXISTS winback_discount_expires_at TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS winback_discount_assigned_at TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS winback_discount_assigned_by BIGINT REFERENCES users(id),
  ADD COLUMN IF NOT EXISTS last_contacted_at TIMESTAMPTZ,
  ADD COLUMN IF NOT EXISTS last_contact_note TEXT NOT NULL DEFAULT '';

CREATE INDEX IF NOT EXISTS idx_orders_customer_phone ON orders (customer_phone) WHERE customer_phone <> '';
CREATE INDEX IF NOT EXISTS idx_orders_completed_at ON orders (completed_at DESC) WHERE completed_at IS NOT NULL;
