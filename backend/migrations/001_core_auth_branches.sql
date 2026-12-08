-- 001: Core multi-branch business, registers, users, RBAC, manager approvals, audit trail, settings

CREATE TABLE IF NOT EXISTS schema_migrations (
  version TEXT PRIMARY KEY,
  applied_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS businesses (
  id BIGSERIAL PRIMARY KEY,
  name TEXT NOT NULL,
  legal_name TEXT NOT NULL,
  ntn TEXT NOT NULL DEFAULT '',
  strn TEXT NOT NULL DEFAULT '',
  phone TEXT NOT NULL DEFAULT '',
  email TEXT NOT NULL DEFAULT '',
  currency_code TEXT NOT NULL DEFAULT 'PKR',
  timezone TEXT NOT NULL DEFAULT 'Asia/Karachi',
  default_tax_rate NUMERIC(5,2) NOT NULL DEFAULT 16.00,
  loyalty_earn_pkr_per_point INTEGER NOT NULL DEFAULT 100,
  loyalty_redeem_pkr_per_point INTEGER NOT NULL DEFAULT 1,
  receipt_header TEXT NOT NULL DEFAULT '',
  receipt_footer TEXT NOT NULL DEFAULT 'Thank you for visiting Viola Cafe!',
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS branches (
  id BIGSERIAL PRIMARY KEY,
  business_id BIGINT NOT NULL REFERENCES businesses(id),
  code TEXT NOT NULL UNIQUE,
  name TEXT NOT NULL,
  address TEXT NOT NULL DEFAULT '',
  city TEXT NOT NULL DEFAULT 'Peshawar',
  phone TEXT NOT NULL DEFAULT '',
  tax_rate NUMERIC(5,2) NOT NULL DEFAULT 16.00,
  -- KPRA RIMS protected branch configuration (route through ONE path)
  kpra_enabled BOOLEAN NOT NULL DEFAULT TRUE,
  kpra_route_mode TEXT NOT NULL DEFAULT 'windows_utility', -- windows_utility | direct_api | simulator
  kpra_ntn TEXT NOT NULL DEFAULT '',
  kpra_pos_id TEXT NOT NULL DEFAULT '',
  kpra_api_key TEXT NOT NULL DEFAULT '',
  kpra_utility_url TEXT NOT NULL DEFAULT 'http://localhost:3000/api/invoice',
  kpra_direct_url TEXT NOT NULL DEFAULT 'https://kpra.gov.pk/api/rims-integration',
  kpra_credit_note_url TEXT NOT NULL DEFAULT 'https://kpra.gov.pk/api/kpra-credit-note',
  is_active BOOLEAN NOT NULL DEFAULT TRUE,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS registers (
  id BIGSERIAL PRIMARY KEY,
  branch_id BIGINT NOT NULL REFERENCES branches(id),
  code TEXT NOT NULL,
  name TEXT NOT NULL,
  receipt_printer_id BIGINT,
  is_active BOOLEAN NOT NULL DEFAULT TRUE,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  UNIQUE (branch_id, code)
);

CREATE TABLE IF NOT EXISTS users (
  id BIGSERIAL PRIMARY KEY,
  business_id BIGINT NOT NULL REFERENCES businesses(id),
  branch_id BIGINT REFERENCES branches(id),
  username TEXT NOT NULL UNIQUE,
  email TEXT NOT NULL UNIQUE,
  full_name TEXT NOT NULL,
  phone TEXT NOT NULL DEFAULT '',
  role TEXT NOT NULL, -- owner | manager | cashier | waiter | kitchen | purchasing | accountant
  password_hash TEXT NOT NULL,
  approval_pin_hash TEXT, -- manager/owner PIN for quick till approvals
  hourly_rate_paisa BIGINT NOT NULL DEFAULT 0,
  is_active BOOLEAN NOT NULL DEFAULT TRUE,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS audit_logs (
  id BIGSERIAL PRIMARY KEY,
  branch_id BIGINT REFERENCES branches(id),
  actor_user_id BIGINT REFERENCES users(id),
  approved_by_user_id BIGINT REFERENCES users(id),
  action TEXT NOT NULL,
  entity_type TEXT NOT NULL,
  entity_id TEXT NOT NULL,
  reason TEXT NOT NULL DEFAULT '',
  before_json JSONB,
  after_json JSONB,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_audit_logs_created ON audit_logs (created_at DESC);
CREATE INDEX IF NOT EXISTS idx_audit_logs_entity ON audit_logs (entity_type, entity_id);
