-- 006: KPRA RIMS invoices & credit notes, printer jobs, offline sync conflicts

CREATE TABLE IF NOT EXISTS kpra_invoices (
  id BIGSERIAL PRIMARY KEY,
  branch_id BIGINT NOT NULL REFERENCES branches(id),
  order_id BIGINT NOT NULL UNIQUE REFERENCES orders(id),
  invoice_no TEXT NOT NULL,
  pos_id TEXT NOT NULL,
  ntn TEXT NOT NULL,
  route_mode TEXT NOT NULL, -- windows_utility | direct_api | simulator
  endpoint_url TEXT NOT NULL,
  amount_paisa BIGINT NOT NULL,
  tax_rate NUMERIC(5,2) NOT NULL,
  tax_amount_paisa BIGINT NOT NULL,
  total_amount_paisa BIGINT NOT NULL,
  payment_mode INTEGER NOT NULL DEFAULT 1, -- 1 = cash, 2 = card
  date_time_pkt TEXT NOT NULL, -- YYYY-MM-DD HH:MM:SS
  qr_verification_url TEXT NOT NULL,
  status TEXT NOT NULL DEFAULT 'pending', -- pending | submitted | failed
  kpra_transaction_id TEXT,
  http_status INTEGER,
  response_message TEXT NOT NULL DEFAULT '',
  response_json JSONB,
  attempt_count INTEGER NOT NULL DEFAULT 0,
  next_retry_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  last_attempt_at TIMESTAMPTZ,
  submitted_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  UNIQUE (pos_id, invoice_no)
);

CREATE INDEX IF NOT EXISTS idx_kpra_invoices_status ON kpra_invoices (status, next_retry_at);

CREATE TABLE IF NOT EXISTS kpra_credit_notes (
  id BIGSERIAL PRIMARY KEY,
  branch_id BIGINT NOT NULL REFERENCES branches(id),
  order_id BIGINT NOT NULL REFERENCES orders(id),
  order_refund_id BIGINT NOT NULL UNIQUE REFERENCES order_refunds(id),
  invoice_no TEXT NOT NULL,
  credit_note_no TEXT NOT NULL,
  pos_id TEXT NOT NULL,
  ntn TEXT NOT NULL,
  note_type TEXT NOT NULL, -- full | partial
  reason TEXT NOT NULL DEFAULT '',
  amount_paisa BIGINT NOT NULL,
  tax_rate NUMERIC(5,2) NOT NULL,
  tax_amount_paisa BIGINT NOT NULL,
  total_amount_paisa BIGINT NOT NULL,
  note_date_pkt TEXT NOT NULL,
  endpoint_url TEXT NOT NULL,
  status TEXT NOT NULL DEFAULT 'pending', -- pending | submitted | failed
  kpra_credit_note_id TEXT,
  kpra_transaction_id TEXT,
  http_status INTEGER,
  response_message TEXT NOT NULL DEFAULT '',
  response_json JSONB,
  attempt_count INTEGER NOT NULL DEFAULT 0,
  next_retry_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  last_attempt_at TIMESTAMPTZ,
  submitted_at TIMESTAMPTZ,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  UNIQUE (pos_id, credit_note_no)
);

CREATE TABLE IF NOT EXISTS print_jobs (
  id BIGSERIAL PRIMARY KEY,
  branch_id BIGINT NOT NULL REFERENCES branches(id),
  printer_id BIGINT REFERENCES printers(id),
  order_id BIGINT REFERENCES orders(id),
  job_type TEXT NOT NULL, -- customer_receipt | kitchen_ticket | test_print | shift_report
  paper_width_mm INTEGER NOT NULL DEFAULT 80,
  payload_text TEXT NOT NULL,
  status TEXT NOT NULL DEFAULT 'queued', -- queued | printed | failed
  error_message TEXT NOT NULL DEFAULT '',
  attempt_count INTEGER NOT NULL DEFAULT 0,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  printed_at TIMESTAMPTZ
);

CREATE TABLE IF NOT EXISTS offline_sync_conflicts (
  id BIGSERIAL PRIMARY KEY,
  branch_id BIGINT NOT NULL REFERENCES branches(id),
  register_id BIGINT REFERENCES registers(id),
  client_idempotency_key TEXT NOT NULL,
  conflict_type TEXT NOT NULL, -- price_mismatch | sold_out_item | duplicate_invoice | validation_error
  summary TEXT NOT NULL,
  payload_json JSONB NOT NULL,
  status TEXT NOT NULL DEFAULT 'open', -- open | resolved | ignored
  resolved_by_user_id BIGINT REFERENCES users(id),
  resolution_note TEXT NOT NULL DEFAULT '',
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  resolved_at TIMESTAMPTZ
);
