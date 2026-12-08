-- 007: Owner + Manager deployment.
-- * Per-manager permission list assigned by the Owner (NULL = role default).
-- * Legacy staff roles are switched to inactive (records are kept, sign-in is blocked).
ALTER TABLE users ADD COLUMN IF NOT EXISTS permissions JSONB;

UPDATE users
SET is_active = FALSE, updated_at = NOW()
WHERE role NOT IN ('owner', 'manager') AND is_active = TRUE;

-- Seeded demo bills (bin/demo_history.dart) are flagged so previews can label them.
ALTER TABLE orders ADD COLUMN IF NOT EXISTS is_demo BOOLEAN NOT NULL DEFAULT FALSE;
