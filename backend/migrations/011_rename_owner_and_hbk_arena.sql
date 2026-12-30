-- 011_rename_owner_and_hbk_arena.sql
-- Updates the default Owner/Manager display names and renames the main Peshawar branch to HBK Arena.

UPDATE branches
SET name = 'Viola Cafe HBK Arena',
    address = 'HBK Arena, Peshawar',
    updated_at = NOW()
WHERE code = 'PSH-MAIN' OR name ILIKE '%University Town%';

UPDATE users
SET full_name = 'Owner',
    updated_at = NOW()
WHERE username = 'owner' OR full_name ILIKE '%Hamza Khan%';

UPDATE users
SET full_name = 'Manager',
    updated_at = NOW()
WHERE username = 'manager' OR full_name = 'Bilal Afridi (Manager)';
