/*
# Deposits by UPI ID

Each add-money request now remembers which of our UPI IDs the player was
shown (and so paid to): add_funds_requests.paid_to_upi.

1. New requests: a BEFORE INSERT trigger copies the current merchant_upi_id
   setting into paid_to_upi, so request_add_funds() does not change.
2. Old requests are filled in from the UPI change history:
   - the last merchant_upi_id change logged (admin_action_log 'set_setting')
     at or before the request was made, otherwise
   - the current UPI ID, if the request was made after it was last saved.
   Requests older than any known UPI stay NULL ("Not recorded").
3. admin_deposits_by_upi(from, to): one row per UPI ID for requests created
   between the two IST dates, with approved / pending / rejected totals.
4. The Requests tab search (admin_list_add_funds and admin_request_totals)
   also matches paid_to_upi, so searching a UPI ID filters the list and its
   totals to that UPI.
*/

-- 1. Column and trigger ------------------------------------------------------------
ALTER TABLE public.add_funds_requests ADD COLUMN IF NOT EXISTS paid_to_upi text;

CREATE OR REPLACE FUNCTION public.add_funds_set_paid_to_upi()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
  IF NEW.paid_to_upi IS NULL THEN
    SELECT nullif(trim(value), '') INTO NEW.paid_to_upi
    FROM public.app_settings WHERE key = 'merchant_upi_id';
  END IF;
  RETURN NEW;
END;
$$;
REVOKE EXECUTE ON FUNCTION public.add_funds_set_paid_to_upi() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS add_funds_set_paid_to_upi ON public.add_funds_requests;
CREATE TRIGGER add_funds_set_paid_to_upi
  BEFORE INSERT ON public.add_funds_requests
  FOR EACH ROW EXECUTE FUNCTION public.add_funds_set_paid_to_upi();

-- 2. Backfill ------------------------------------------------------------------------
UPDATE public.add_funds_requests a
SET paid_to_upi = (
  SELECT l.metadata->>'value'
  FROM public.admin_action_log l
  WHERE l.action = 'set_setting'
    AND l.metadata->>'key' = 'merchant_upi_id'
    AND l.created_at <= a.created_at
  ORDER BY l.created_at DESC, l.id DESC
  LIMIT 1
)
WHERE a.paid_to_upi IS NULL;

UPDATE public.add_funds_requests a
SET paid_to_upi = s.value
FROM public.app_settings s
WHERE a.paid_to_upi IS NULL
  AND s.key = 'merchant_upi_id'
  AND nullif(trim(s.value), '') IS NOT NULL
  AND (s.updated_at IS NULL OR a.created_at >= s.updated_at);

CREATE INDEX IF NOT EXISTS add_funds_requests_created_at_idx
  ON public.add_funds_requests (created_at);

-- 3. Totals per UPI ID -----------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.admin_deposits_by_upi(
  p_from date DEFAULT NULL,
  p_to date DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_result jsonb;
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Not authenticated'; END IF;
  IF NOT public.is_current_user_admin() THEN RAISE EXCEPTION 'Only the admin can see deposits by UPI ID'; END IF;
  IF p_from IS NOT NULL AND p_to IS NOT NULL AND p_from > p_to THEN
    RAISE EXCEPTION 'Start date must not be after end date';
  END IF;

  SELECT COALESCE(jsonb_agg(row_json ORDER BY approved_amount DESC, upi NULLS LAST), '[]'::jsonb)
  INTO v_result
  FROM (
    SELECT
      a.paid_to_upi AS upi,
      COALESCE(SUM(a.amount) FILTER (WHERE a.status = 'approved'), 0)::bigint AS approved_amount,
      jsonb_build_object(
        'upi', a.paid_to_upi,
        'approved_amount', COALESCE(SUM(a.amount) FILTER (WHERE a.status = 'approved'), 0)::bigint,
        'approved_count', COUNT(*) FILTER (WHERE a.status = 'approved'),
        'pending_amount', COALESCE(SUM(a.amount) FILTER (WHERE a.status = 'pending'), 0)::bigint,
        'pending_count', COUNT(*) FILTER (WHERE a.status = 'pending'),
        'rejected_amount', COALESCE(SUM(a.amount) FILTER (WHERE a.status = 'rejected'), 0)::bigint,
        'rejected_count', COUNT(*) FILTER (WHERE a.status = 'rejected'),
        'last_deposit_at', MAX(a.created_at)
      ) AS row_json
    FROM public.add_funds_requests a
    WHERE (p_from IS NULL OR (a.created_at AT TIME ZONE 'Asia/Kolkata')::date >= p_from)
      AND (p_to IS NULL OR (a.created_at AT TIME ZONE 'Asia/Kolkata')::date <= p_to)
    GROUP BY a.paid_to_upi
  ) grouped;

  RETURN v_result;
END;
$$;
REVOKE EXECUTE ON FUNCTION public.admin_deposits_by_upi(date, date) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_deposits_by_upi(date, date) TO authenticated;

-- 4. Search also matches the UPI ID ----------------------------------------------------
CREATE OR REPLACE FUNCTION public.admin_list_add_funds(
  p_limit integer DEFAULT 50,
  p_offset integer DEFAULT 0,
  p_status text DEFAULT NULL,
  p_from date DEFAULT NULL,
  p_to date DEFAULT NULL,
  p_search text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_result jsonb;
  v_search text := lower(trim(COALESCE(p_search, '')));
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Not authenticated'; END IF;
  IF NOT public.is_current_user_admin() THEN RAISE EXCEPTION 'Only the admin can list add-funds requests'; END IF;
  IF p_limit IS NULL OR p_limit < 1 OR p_limit > 100 OR p_offset IS NULL OR p_offset < 0 THEN
    RAISE EXCEPTION 'Invalid pagination arguments';
  END IF;
  IF p_status IS NOT NULL AND p_status NOT IN ('pending', 'approved', 'rejected') THEN
    RAISE EXCEPTION 'Invalid add-funds status';
  END IF;
  IF p_from IS NOT NULL AND p_to IS NOT NULL AND p_from > p_to THEN
    RAISE EXCEPTION 'Start date must not be after end date';
  END IF;
  SELECT COALESCE(jsonb_agg(request_row ORDER BY created_at DESC, request_id DESC), '[]'::jsonb)
  INTO v_result
  FROM (
    SELECT jsonb_build_object(
      'id', a.id, 'user_id', a.user_id, 'amount', a.amount, 'status', a.status,
      'payment_ref', a.payment_ref, 'screenshot_path', a.screenshot_path,
      'screenshot_removed_at', a.screenshot_removed_at,
      'created_at', a.created_at, 'processed_at', a.processed_at,
      'reject_reason', a.reject_reason, 'user_name', p.display_name,
      'paid_to_upi', a.paid_to_upi
    ) AS request_row, a.created_at, a.id AS request_id
    FROM public.add_funds_requests a
    JOIN public.profiles p ON p.id = a.user_id
    WHERE (p_status IS NULL OR a.status = p_status)
      AND (p_from IS NULL OR (a.created_at AT TIME ZONE 'Asia/Kolkata')::date >= p_from)
      AND (p_to IS NULL OR (a.created_at AT TIME ZONE 'Asia/Kolkata')::date <= p_to)
      AND (v_search = '' OR lower(p.display_name) LIKE '%' || v_search || '%'
           OR lower(a.payment_ref) LIKE '%' || v_search || '%'
           OR lower(COALESCE(a.paid_to_upi, '')) LIKE '%' || v_search || '%')
    ORDER BY a.created_at DESC, a.id DESC
    LIMIT p_limit OFFSET p_offset
  ) page;
  RETURN v_result;
END;
$$;
REVOKE EXECUTE ON FUNCTION public.admin_list_add_funds(integer, integer, text, date, date, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_list_add_funds(integer, integer, text, date, date, text) TO authenticated;

CREATE OR REPLACE FUNCTION public.admin_request_totals(
  p_kind text,
  p_from date DEFAULT NULL,
  p_to date DEFAULT NULL,
  p_search text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_result jsonb;
  v_search text := lower(trim(COALESCE(p_search, '')));
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Not authenticated'; END IF;
  IF NOT public.is_current_user_admin() THEN RAISE EXCEPTION 'Only the admin can see request totals'; END IF;
  IF p_kind IS NULL OR p_kind NOT IN ('add_funds', 'withdrawals') THEN
    RAISE EXCEPTION 'Invalid request kind';
  END IF;
  IF p_from IS NOT NULL AND p_to IS NOT NULL AND p_from > p_to THEN
    RAISE EXCEPTION 'Start date must not be after end date';
  END IF;

  WITH rows AS (
    SELECT a.status, a.amount::bigint AS amount
    FROM public.add_funds_requests a
    JOIN public.profiles p ON p.id = a.user_id
    WHERE p_kind = 'add_funds'
      AND (p_from IS NULL OR (a.created_at AT TIME ZONE 'Asia/Kolkata')::date >= p_from)
      AND (p_to IS NULL OR (a.created_at AT TIME ZONE 'Asia/Kolkata')::date <= p_to)
      AND (v_search = '' OR lower(p.display_name) LIKE '%' || v_search || '%'
           OR lower(a.payment_ref) LIKE '%' || v_search || '%'
           OR lower(COALESCE(a.paid_to_upi, '')) LIKE '%' || v_search || '%')
    UNION ALL
    SELECT w.status, w.amount::bigint
    FROM public.withdrawals w
    JOIN public.profiles p ON p.id = w.user_id
    WHERE p_kind = 'withdrawals'
      AND (p_from IS NULL OR (w.created_at AT TIME ZONE 'Asia/Kolkata')::date >= p_from)
      AND (p_to IS NULL OR (w.created_at AT TIME ZONE 'Asia/Kolkata')::date <= p_to)
      AND (v_search = '' OR lower(p.display_name) LIKE '%' || v_search || '%')
  )
  SELECT jsonb_build_object(
    'approved_amount', COALESCE(SUM(amount) FILTER (WHERE status = 'approved'), 0),
    'approved_count', COUNT(*) FILTER (WHERE status = 'approved'),
    'pending_amount', COALESCE(SUM(amount) FILTER (WHERE status = 'pending'), 0),
    'pending_count', COUNT(*) FILTER (WHERE status = 'pending'),
    'rejected_amount', COALESCE(SUM(amount) FILTER (WHERE status = 'rejected'), 0),
    'rejected_count', COUNT(*) FILTER (WHERE status = 'rejected')
  )
  INTO v_result
  FROM rows;

  RETURN v_result;
END;
$$;
REVOKE EXECUTE ON FUNCTION public.admin_request_totals(text, date, date, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_request_totals(text, date, date, text) TO authenticated;
