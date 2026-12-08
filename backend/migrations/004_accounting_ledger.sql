-- 004: Chart of accounts, double-entry journal entries, vouchers, expenses, supplier payments & allocations

CREATE TABLE IF NOT EXISTS accounts (
  id BIGSERIAL PRIMARY KEY,
  business_id BIGINT NOT NULL REFERENCES businesses(id),
  code TEXT NOT NULL UNIQUE,
  name TEXT NOT NULL,
  account_type TEXT NOT NULL, -- asset | liability | equity | revenue | expense
  sub_type TEXT NOT NULL DEFAULT '', -- cash | bank | inventory | payable | tax_payable | sales | cogs | operating_expense
  is_system BOOLEAN NOT NULL DEFAULT FALSE,
  is_active BOOLEAN NOT NULL DEFAULT TRUE,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS journal_entries (
  id BIGSERIAL PRIMARY KEY,
  branch_id BIGINT NOT NULL REFERENCES branches(id),
  voucher_number TEXT NOT NULL UNIQUE,
  voucher_type TEXT NOT NULL, -- sales | refund | purchase | supplier_payment | expense | inventory_adjustment | waste | manual | reversal
  entry_date DATE NOT NULL,
  description TEXT NOT NULL,
  reference_type TEXT NOT NULL DEFAULT '',
  reference_id TEXT NOT NULL DEFAULT '',
  status TEXT NOT NULL DEFAULT 'posted', -- posted | reversed
  reversed_by_entry_id BIGINT REFERENCES journal_entries(id),
  reverses_entry_id BIGINT REFERENCES journal_entries(id),
  created_by_user_id BIGINT REFERENCES users(id),
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_journal_entries_date ON journal_entries (entry_date DESC);

CREATE TABLE IF NOT EXISTS journal_lines (
  id BIGSERIAL PRIMARY KEY,
  journal_entry_id BIGINT NOT NULL REFERENCES journal_entries(id) ON DELETE CASCADE,
  account_id BIGINT NOT NULL REFERENCES accounts(id),
  supplier_id BIGINT REFERENCES suppliers(id),
  description TEXT NOT NULL DEFAULT '',
  debit_paisa BIGINT NOT NULL DEFAULT 0,
  credit_paisa BIGINT NOT NULL DEFAULT 0,
  CHECK (debit_paisa >= 0 AND credit_paisa >= 0 AND (debit_paisa > 0 OR credit_paisa > 0))
);

CREATE INDEX IF NOT EXISTS idx_journal_lines_account ON journal_lines (account_id);
CREATE INDEX IF NOT EXISTS idx_journal_lines_supplier ON journal_lines (supplier_id);

CREATE TABLE IF NOT EXISTS supplier_payments (
  id BIGSERIAL PRIMARY KEY,
  branch_id BIGINT NOT NULL REFERENCES branches(id),
  supplier_id BIGINT NOT NULL REFERENCES suppliers(id),
  voucher_number TEXT NOT NULL UNIQUE,
  payment_date DATE NOT NULL,
  payment_account_id BIGINT NOT NULL REFERENCES accounts(id), -- cash or bank account
  payment_method TEXT NOT NULL DEFAULT 'bank_transfer', -- cash | bank_transfer | cheque | jazzcash | easypaisa
  reference_no TEXT NOT NULL DEFAULT '',
  total_paisa BIGINT NOT NULL,
  notes TEXT NOT NULL DEFAULT '',
  journal_entry_id BIGINT REFERENCES journal_entries(id),
  created_by_user_id BIGINT REFERENCES users(id),
  idempotency_key TEXT UNIQUE,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS supplier_payment_allocations (
  id BIGSERIAL PRIMARY KEY,
  supplier_payment_id BIGINT NOT NULL REFERENCES supplier_payments(id) ON DELETE CASCADE,
  supplier_invoice_id BIGINT NOT NULL REFERENCES supplier_invoices(id),
  allocated_paisa BIGINT NOT NULL CHECK (allocated_paisa > 0)
);

CREATE TABLE IF NOT EXISTS expenses (
  id BIGSERIAL PRIMARY KEY,
  branch_id BIGINT NOT NULL REFERENCES branches(id),
  voucher_number TEXT NOT NULL UNIQUE,
  expense_date DATE NOT NULL,
  expense_account_id BIGINT NOT NULL REFERENCES accounts(id),
  payment_account_id BIGINT NOT NULL REFERENCES accounts(id),
  amount_paisa BIGINT NOT NULL CHECK (amount_paisa > 0),
  payee TEXT NOT NULL DEFAULT '',
  description TEXT NOT NULL,
  journal_entry_id BIGINT REFERENCES journal_entries(id),
  created_by_user_id BIGINT REFERENCES users(id),
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);
