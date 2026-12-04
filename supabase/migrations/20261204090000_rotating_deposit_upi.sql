/*
# Rotating deposit UPI IDs (per user)

The owner keeps a short ordered list of UPI IDs (up to 10), each on or off.
Each player is shown the next active ID after the one their last deposit
request was paid to, wrapping round to the start:

  list: 1 A, 2 B, 3 C (off), 4 D
  last paid to B -> shown D (C is off) -> next time A -> then B ...

A player with no earlier deposit, or whose last ID has since been removed,
starts at a point taken from their user ID, so new players are spread over
the list rather than all starting on the first ID.

Only a submitted request moves the player on: opening Add Money again without
submitting shows the same ID. Rejected requests still count.

1. deposit_upi_ids table, filled from the current merchant_upi_id setting.
2. next_deposit_upi(uid) (internal) and get_my_deposit_upi() for the app.
3. admin_list_deposit_upis() (any admin) and admin_save_deposit_upis(list)
   (owner only). Saving also keeps the merchant_upi_id setting equal to the
   first active ID, for app versions still open in a browser that read it.
4. request_add_funds() takes the UPI ID the player was shown (p_upi_id) and
   stores it in paid_to_upi. It must be in the list (on or off: a player may
   have paid just before an ID was turned off). Without p_upi_id (older app
   versions) the existing trigger stores the merchant_upi_id setting, which
   is what those versions show.
*/

-- 1. The list ---------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.deposit_upi_ids (
  upi_id text PRIMARY KEY CHECK (upi_id ~ '^[A-Za-z0-9._-]{2,255}@[A-Za-z]{2,64}$'),
  position integer NOT NULL CHECK (position > 0),
  active boolean NOT NULL DEFAULT true,
  updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS deposit_upi_ids_lower_idx ON public.deposit_upi_ids (lower(upi_id));
ALTER TABLE public.deposit_upi_ids ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.deposit_upi_ids FROM PUBLIC, anon, authenticated;

INSERT INTO public.deposit_upi_ids (upi_id, position, active)
SELECT trim(value), 1, true
FROM public.app_settings
WHERE key = 'merchant_upi_id'
  AND trim(value) ~ '^[A-Za-z0-9._-]{2,255}@[A-Za-z]{2,64}$'
  AND NOT EXISTS (SELECT 1 FROM public.deposit_upi_ids);

ALTER TABLE public.admin_action_log
  DROP CONSTRAINT IF EXISTS admin_action_log_action_check;
ALTER TABLE public.admin_action_log
  ADD CONSTRAINT admin_action_log_action_check
  CHECK (action IN (
    'ban', 'unban', 'grant_admin', 'revoke_admin',
    'adjust_points', 'adjust_wallet',
    'approve_withdrawal', 'reject_withdrawal',
    'approve_add_funds', 'reject_add_funds',
    'post_open_result', 'post_close_result', 'set_setting',
    'close_support_ticket', 'add_blocked_domain',
    'set_holiday', 'end_holiday',
    'set_sport_settings', 'void_sport_event', 'settle_sport_event',
    'verify_email',
    'save_partner', 'pause_partner', 'assign_player_partner', 'partner_week_paid',
    'remove_partner', 'save_partner_levels',
    'set_deposit_upis'
  ));

CREATE INDEX IF NOT EXISTS add_funds_requests_user_created_idx
  ON public.add_funds_requests (user_id, created_at DESC);

-- 2. Picking the next ID ------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.next_deposit_upi(p_uid uuid)
RETURNS text
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_active integer;
  v_last text;
  v_last_position integer;
  v_result text;
BEGIN
  SELECT count(*) INTO v_active FROM public.deposit_upi_ids WHERE active;
  IF v_active = 0 THEN RETURN NULL; END IF;

  SELECT paid_to_upi INTO v_last
  FROM public.add_funds_requests
  WHERE user_id = p_uid AND paid_to_upi IS NOT NULL
  ORDER BY created_at DESC, id DESC
  LIMIT 1;

  IF v_last IS NOT NULL THEN
    SELECT position INTO v_last_position
    FROM public.deposit_upi_ids WHERE lower(upi_id) = lower(v_last);
  END IF;

  IF v_last_position IS NOT NULL THEN
    -- The first active ID after the last one; wrap round to the start.
    SELECT upi_id INTO v_result
    FROM public.deposit_upi_ids
    WHERE active
    ORDER BY (position <= v_last_position), position
    LIMIT 1;
    RETURN v_result;
  END IF;

  -- No usable history: a starting point that depends on the user ID.
  SELECT upi_id INTO v_result
  FROM public.deposit_upi_ids
  WHERE active
  ORDER BY position
  OFFSET (('x' || substr(md5(p_uid::text), 1, 7))::bit(28)::integer % v_active)
  LIMIT 1;
  RETURN v_result;
END;
$$;
REVOKE EXECUTE ON FUNCTION public.next_deposit_upi(uuid) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.get_my_deposit_upi()
RETURNS text
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Not authenticated'; END IF;
  RETURN public.next_deposit_upi(auth.uid());
END;
$$;
REVOKE EXECUTE ON FUNCTION public.get_my_deposit_upi() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_my_deposit_upi() TO authenticated;

-- 3. Admin ------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.admin_list_deposit_upis()
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
  IF NOT public.is_current_user_admin() THEN RAISE EXCEPTION 'Admin only'; END IF;
  RETURN COALESCE((
    SELECT jsonb_agg(jsonb_build_object('upi_id', upi_id, 'active', active, 'updated_at', updated_at)
                     ORDER BY position)
    FROM public.deposit_upi_ids
  ), '[]'::jsonb);
END;
$$;
REVOKE EXECUTE ON FUNCTION public.admin_list_deposit_upis() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_list_deposit_upis() TO authenticated;

-- p_upis: [{"upi_id": "a@ybl", "active": true}, ...] in rotation order.
CREATE OR REPLACE FUNCTION public.admin_save_deposit_upis(p_upis jsonb)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_before jsonb;
  v_item jsonb;
  v_upi text;
  v_position integer := 0;
  v_first_active text;
BEGIN
  PERFORM public.require_owner();
  IF p_upis IS NULL OR jsonb_typeof(p_upis) <> 'array' THEN RAISE EXCEPTION 'UPI list is required'; END IF;
  IF jsonb_array_length(p_upis) = 0 THEN RAISE EXCEPTION 'Add at least one UPI ID'; END IF;
  IF jsonb_array_length(p_upis) > 10 THEN RAISE EXCEPTION 'You can add at most 10 UPI IDs'; END IF;

  v_before := public.admin_list_deposit_upis();
  -- Serialise saves.
  LOCK TABLE public.deposit_upi_ids IN SHARE ROW EXCLUSIVE MODE;
  DELETE FROM public.deposit_upi_ids;

  FOR v_item IN SELECT value FROM jsonb_array_elements(p_upis)
  LOOP
    v_position := v_position + 1;
    v_upi := trim(COALESCE(v_item->>'upi_id', ''));
    IF v_upi !~ '^[A-Za-z0-9._-]{2,255}@[A-Za-z]{2,64}$' THEN
      RAISE EXCEPTION 'UPI ID must use the format username@provider: %', v_upi;
    END IF;
    IF EXISTS (SELECT 1 FROM public.deposit_upi_ids WHERE lower(upi_id) = lower(v_upi)) THEN
      RAISE EXCEPTION 'UPI ID is listed twice: %', v_upi;
    END IF;
    INSERT INTO public.deposit_upi_ids (upi_id, position, active)
    VALUES (v_upi, v_position, COALESCE((v_item->>'active')::boolean, true));
  END LOOP;

  SELECT upi_id INTO v_first_active FROM public.deposit_upi_ids WHERE active ORDER BY position LIMIT 1;
  IF v_first_active IS NULL THEN RAISE EXCEPTION 'At least one UPI ID must be on'; END IF;

  INSERT INTO public.app_settings (key, value, updated_by)
  VALUES ('merchant_upi_id', v_first_active, v_uid)
  ON CONFLICT (key) DO UPDATE SET value = EXCLUDED.value, updated_by = v_uid, updated_at = now();

  INSERT INTO public.admin_action_log (actor_id, action, metadata)
  VALUES (v_uid, 'set_deposit_upis', jsonb_build_object('before', v_before, 'after', p_upis));

  RETURN public.admin_list_deposit_upis();
END;
$$;
REVOKE EXECUTE ON FUNCTION public.admin_save_deposit_upis(jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_save_deposit_upis(jsonb) TO authenticated;

-- 4. request_add_funds with the UPI ID shown -------------------------------------
-- Copied from 20261111140000_require_payment_screenshot.sql; changes are
-- p_upi_id, the check on it, and paid_to_upi in the INSERT.
DROP FUNCTION IF EXISTS public.request_add_funds(integer, text, text);

CREATE OR REPLACE FUNCTION public.request_add_funds(
  p_amount integer,
  p_payment_ref text,
  p_screenshot_path text DEFAULT NULL,
  p_upi_id text DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_uid uuid;
  v_banned boolean;
  v_terms_accepted_at timestamptz;
  v_existing_pending integer;
  v_limits public.user_limits%ROWTYPE;
  v_today_deposits bigint;
  v_day_start timestamptz;
  v_max_add_funds integer;
  v_paid_to text;
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Not authenticated'; END IF;
  v_uid := auth.uid();
  v_max_add_funds := (public.internal_rule_constants()->>'maximum_add_funds')::integer;
  PERFORM 1 FROM public.profiles WHERE id = v_uid FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Profile not found'; END IF;
  SELECT is_banned, terms_accepted_at INTO v_banned, v_terms_accepted_at
  FROM public.profiles WHERE id = v_uid;
  IF v_terms_accepted_at IS NULL THEN RAISE EXCEPTION 'Please accept the Terms and Privacy Policy first.'; END IF;
  IF COALESCE(v_banned, false) THEN RAISE EXCEPTION 'Your account is banned. Contact support.'; END IF;
  IF p_amount IS NULL OR p_amount <= 0 THEN RAISE EXCEPTION 'Amount must be a positive whole number'; END IF;
  IF p_amount > v_max_add_funds THEN
    RAISE EXCEPTION 'Maximum add-funds amount is %', v_max_add_funds;
  END IF;
  IF p_payment_ref IS NULL OR trim(p_payment_ref) !~ '^[0-9A-Za-z]{8,30}$' THEN
    RAISE EXCEPTION 'Payment reference must be 8 to 30 letters or numbers';
  END IF;
  IF p_screenshot_path IS NOT NULL AND (
       p_screenshot_path NOT LIKE v_uid::text || '/%'
       OR (storage.foldername(p_screenshot_path))[1] IS DISTINCT FROM v_uid::text
     ) THEN RAISE EXCEPTION 'Invalid screenshot path'; END IF;
  -- The UPI ID the player was shown must be one of ours (on or off).
  IF p_upi_id IS NOT NULL AND trim(p_upi_id) <> '' THEN
    SELECT upi_id INTO v_paid_to FROM public.deposit_upi_ids WHERE lower(upi_id) = lower(trim(p_upi_id));
    IF v_paid_to IS NULL THEN
      RAISE EXCEPTION 'This UPI ID is no longer in use.';
    END IF;
  END IF;
  PERFORM public.apply_pending_user_limits(v_uid);
  SELECT * INTO v_limits FROM public.user_limits WHERE user_id = v_uid;
  IF v_limits.self_excluded_until > now() THEN
    RAISE EXCEPTION 'Deposits are unavailable until your self-exclusion ends on %.', v_limits.self_excluded_until;
  END IF;
  IF v_limits.daily_deposit_limit IS NOT NULL THEN
    v_day_start := ((now() AT TIME ZONE 'Asia/Kolkata')::date::timestamp AT TIME ZONE 'Asia/Kolkata');
    SELECT COALESCE(SUM(amount), 0) INTO v_today_deposits
    FROM public.add_funds_requests
    WHERE user_id = v_uid AND status IN ('approved', 'pending') AND created_at >= v_day_start;
    IF v_today_deposits + p_amount > v_limits.daily_deposit_limit THEN
      RAISE EXCEPTION 'Daily deposit limit reached. Limit: % points; today: % points.',
        v_limits.daily_deposit_limit, v_today_deposits;
    END IF;
  END IF;
  SELECT count(*) INTO v_existing_pending FROM public.add_funds_requests
  WHERE user_id = v_uid AND status = 'pending';
  IF v_existing_pending > 0 THEN
    RAISE EXCEPTION 'You already have a pending add-funds request. Wait for it to be processed.';
  END IF;
  -- R8: the same UTR as a pending or approved request (case-insensitive).
  IF EXISTS (
    SELECT 1 FROM public.add_funds_requests
    WHERE lower(payment_ref) = lower(trim(p_payment_ref)) AND status <> 'rejected'
  ) THEN RAISE EXCEPTION 'This payment reference has already been used.'; END IF;
  -- A payment screenshot is required, and it must be a file this user really
  -- uploaded to the payment-screenshots bucket (the path was validated above).
  IF p_screenshot_path IS NULL OR trim(p_screenshot_path) = '' THEN
    RAISE EXCEPTION 'Please upload a screenshot of your payment.';
  END IF;
  IF EXISTS (
    SELECT 1 FROM public.add_funds_requests WHERE screenshot_path = p_screenshot_path
  ) THEN RAISE EXCEPTION 'This screenshot has already been used for another request.'; END IF;
  IF NOT EXISTS (
    SELECT 1 FROM storage.objects o
    WHERE o.bucket_id = 'payment-screenshots' AND o.name = p_screenshot_path
  ) THEN
    RAISE EXCEPTION 'We could not find your payment screenshot. Please upload it again.';
  END IF;
  -- paid_to_upi NULL (older app versions): the trigger fills in merchant_upi_id.
  INSERT INTO public.add_funds_requests (user_id, amount, status, payment_ref, screenshot_path, paid_to_upi)
  VALUES (v_uid, p_amount, 'pending', trim(p_payment_ref), p_screenshot_path, v_paid_to);
  RETURN jsonb_build_object('status', 'pending', 'amount', p_amount);
END;
$$;
REVOKE EXECUTE ON FUNCTION public.request_add_funds(integer, text, text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.request_add_funds(integer, text, text, text) TO authenticated;
