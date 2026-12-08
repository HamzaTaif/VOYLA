-- 008_rebrand_viola_cafe.sql
-- Rebrands existing business, branch, user, promotion, and cached receipt records from VOYLA to Viola Cafe.

UPDATE businesses
SET
  name = REGEXP_REPLACE(name, 'VOYLA(\s+Caf[eé])?', 'Viola Cafe', 'gi'),
  legal_name = REGEXP_REPLACE(legal_name, 'VOYLA', 'Viola Cafe', 'gi'),
  email = REGEXP_REPLACE(email, '@voyla\.pk', '@violacafe.pk', 'gi'),
  receipt_footer = REGEXP_REPLACE(receipt_footer, 'VOYLA(\s+Caf[eé])?', 'Viola Cafe', 'gi'),
  updated_at = NOW()
WHERE name ILIKE '%voyla%'
   OR legal_name ILIKE '%voyla%'
   OR email ILIKE '%voyla%'
   OR receipt_footer ILIKE '%voyla%';

UPDATE branches
SET
  name = REGEXP_REPLACE(name, 'VOYLA(\s+Caf[eé])?', 'Viola Cafe', 'gi')
WHERE name ILIKE '%voyla%';

UPDATE users
SET
  email = REGEXP_REPLACE(email, '@voyla\.pk', '@violacafe.pk', 'gi')
WHERE email ILIKE '%@voyla.pk%';

UPDATE promotions
SET
  code = 'VIOLA10'
WHERE code = 'VOYLA10'
  AND NOT EXISTS (SELECT 1 FROM promotions p2 WHERE p2.business_id = promotions.business_id AND p2.code = 'VIOLA10');

UPDATE print_jobs
SET
  payload_text = REPLACE(
    REPLACE(
      REPLACE(payload_text, 'VOYLA CAFÉ', 'VIOLA CAFE'),
      'VOYLA CAFE', 'VIOLA CAFE'
    ),
    'VOYLA', 'Viola Cafe'
  )
WHERE payload_text ILIKE '%voyla%';
