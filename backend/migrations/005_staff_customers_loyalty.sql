-- 005: Staff attendance, clock-in/out, scheduled shifts, loyalty transactions

CREATE TABLE IF NOT EXISTS staff_attendance (
  id BIGSERIAL PRIMARY KEY,
  branch_id BIGINT NOT NULL REFERENCES branches(id),
  user_id BIGINT NOT NULL REFERENCES users(id),
  business_date DATE NOT NULL DEFAULT ((NOW() AT TIME ZONE 'Asia/Karachi')::DATE),
  clock_in_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  clock_out_at TIMESTAMPTZ,
  worked_minutes INTEGER NOT NULL DEFAULT 0,
  status TEXT NOT NULL DEFAULT 'clocked_in', -- clocked_in | clocked_out
  notes TEXT NOT NULL DEFAULT ''
);

CREATE INDEX IF NOT EXISTS idx_attendance_user_date ON staff_attendance (user_id, business_date DESC);

CREATE TABLE IF NOT EXISTS staff_scheduled_shifts (
  id BIGSERIAL PRIMARY KEY,
  branch_id BIGINT NOT NULL REFERENCES branches(id),
  user_id BIGINT NOT NULL REFERENCES users(id),
  shift_date DATE NOT NULL,
  start_time TEXT NOT NULL, -- e.g. 08:00
  end_time TEXT NOT NULL,   -- e.g. 16:00
  role_label TEXT NOT NULL DEFAULT '',
  notes TEXT NOT NULL DEFAULT '',
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS loyalty_transactions (
  id BIGSERIAL PRIMARY KEY,
  customer_id BIGINT NOT NULL REFERENCES customers(id) ON DELETE CASCADE,
  order_id BIGINT REFERENCES orders(id),
  transaction_type TEXT NOT NULL, -- earn | redeem | adjust | promo_bonus
  points_delta INTEGER NOT NULL, -- positive for earn, negative for redeem
  balance_after INTEGER NOT NULL,
  description TEXT NOT NULL DEFAULT '',
  actor_user_id BIGINT REFERENCES users(id),
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_loyalty_tx_customer ON loyalty_transactions (customer_id, created_at DESC);
