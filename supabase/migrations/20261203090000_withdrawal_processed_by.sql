-- Show which admin approved or rejected each withdrawal in the admin list.
-- admin_process_withdrawal already writes the acting admin to
-- admin_action_log with metadata.withdrawal_id, so we read it from there:
-- this works for past withdrawals too, with no change to the withdrawals table.

CREATE INDEX IF NOT EXISTS admin_action_log_withdrawal_id_idx
  ON public.admin_action_log ((metadata->>'withdrawal_id'))
  WHERE action IN ('approve_withdrawal', 'reject_withdrawal');

CREATE OR REPLACE FUNCTION public.admin_list_withdrawals(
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
  IF NOT public.is_current_user_admin() THEN RAISE EXCEPTION 'Only the admin can list withdrawals'; END IF;
  IF p_limit IS NULL OR p_limit < 1 OR p_limit > 100 OR p_offset IS NULL OR p_offset < 0 THEN
    RAISE EXCEPTION 'Invalid pagination arguments';
  END IF;
  IF p_status IS NOT NULL AND p_status NOT IN ('pending', 'approved', 'rejected') THEN
    RAISE EXCEPTION 'Invalid withdrawal status';
  END IF;
  IF p_from IS NOT NULL AND p_to IS NOT NULL AND p_from > p_to THEN
    RAISE EXCEPTION 'Start date must not be after end date';
  END IF;
  SELECT COALESCE(jsonb_agg(request_row ORDER BY created_at DESC, request_id DESC), '[]'::jsonb)
  INTO v_result
  FROM (
    SELECT jsonb_build_object(
      'id', w.id, 'user_id', w.user_id, 'amount', w.amount, 'status', w.status,
      'upi_id', w.upi_id, 'created_at', w.created_at, 'processed_at', w.processed_at,
      'reject_reason', w.reject_reason, 'user_name', p.display_name,
      'processed_by_name', (
        SELECT ap.display_name
        FROM public.admin_action_log l
        JOIN public.profiles ap ON ap.id = l.actor_id
        WHERE l.metadata->>'withdrawal_id' = w.id::text
          AND l.action IN ('approve_withdrawal', 'reject_withdrawal')
        ORDER BY l.created_at DESC
        LIMIT 1
      )
    ) AS request_row, w.created_at, w.id AS request_id
    FROM public.withdrawals w
    JOIN public.profiles p ON p.id = w.user_id
    WHERE (p_status IS NULL OR w.status = p_status)
      AND (p_from IS NULL OR (w.created_at AT TIME ZONE 'Asia/Kolkata')::date >= p_from)
      AND (p_to IS NULL OR (w.created_at AT TIME ZONE 'Asia/Kolkata')::date <= p_to)
      AND (v_search = '' OR lower(p.display_name) LIKE '%' || v_search || '%')
    ORDER BY w.created_at DESC, w.id DESC
    LIMIT p_limit OFFSET p_offset
  ) page;
  RETURN v_result;
END;
$$;
