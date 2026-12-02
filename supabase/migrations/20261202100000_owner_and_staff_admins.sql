/*
# Owner and staff admins

Until now every admin could do everything, including removing another admin.
Now there is one owner. Other admins are staff.

Staff can still: approve or reject deposits and withdrawals, post Matka
results (and preview them), mark a partner's week paid, answer support
tickets, clean up old payment screenshots, send themselves a test push, and
see every admin screen's data.

Only the owner can (each function below starts with require_owner()):
  make or remove admins, adjust balances, ban or unban, verify emails,
  change app settings (including the Auto results switch), set game holidays,
  block email domains, change sports settings, settle or void sports events,
  and manage partners (add, pause, remove, share percent, levels, assign
  players).

The owner can never lose admin rights, so no other admin can lock them out.

1. profiles.is_owner (at most one; the owner is always an admin).
2. require_owner(), is_current_user_owner().
3. The owner-only functions, copied from production with only the
   require_owner() line added (and, in admin_set_admin, the owner guard).
*/

-- ---------------------------------------------------------------------------
-- 1. Who is the owner
-- ---------------------------------------------------------------------------
ALTER TABLE public.profiles ADD COLUMN IF NOT EXISTS is_owner boolean NOT NULL DEFAULT false;

ALTER TABLE public.profiles DROP CONSTRAINT IF EXISTS profiles_owner_is_admin;
ALTER TABLE public.profiles
  ADD CONSTRAINT profiles_owner_is_admin CHECK (NOT is_owner OR is_admin);

CREATE UNIQUE INDEX IF NOT EXISTS profiles_single_owner ON public.profiles ((true)) WHERE is_owner;

UPDATE public.profiles SET is_owner = true
WHERE id = '82373051-16a9-4313-9641-1ac317f9635f';

DO $check$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM public.profiles WHERE is_owner) THEN
    RAISE EXCEPTION 'Owner account not found; nothing changed';
  END IF;
END;
$check$;

-- ---------------------------------------------------------------------------
-- 2. Checks
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.is_current_user_owner()
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
  SELECT COALESCE(
    (SELECT is_owner AND is_admin FROM public.profiles WHERE id = auth.uid()),
    false
  );
$$;
REVOKE EXECUTE ON FUNCTION public.is_current_user_owner() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.is_current_user_owner() TO authenticated;

CREATE OR REPLACE FUNCTION public.require_owner()
RETURNS void
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
  IF NOT public.is_current_user_owner() THEN
    RAISE EXCEPTION 'Only the owner can do this';
  END IF;
END;
$$;
REVOKE EXECUTE ON FUNCTION public.require_owner() FROM PUBLIC, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 3. Owner-only functions
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.admin_add_blocked_domain(p_domain text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_uid uuid;
  v_domain text;
BEGIN
  -- Owner-only (20261202100000_owner_and_staff_admins.sql)
  PERFORM public.require_owner();
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Not authenticated'; END IF;
  v_uid := auth.uid();
  IF NOT public.is_current_user_admin() THEN RAISE EXCEPTION 'Admin only'; END IF;
  v_domain := lower(btrim(p_domain));
  IF v_domain IS NULL OR v_domain !~ '^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?(\.[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?)*$' THEN
    RAISE EXCEPTION 'Invalid email domain';
  END IF;
  INSERT INTO public.blocked_email_domains (domain)
  VALUES (v_domain)
  ON CONFLICT (domain) DO NOTHING;
  INSERT INTO public.admin_action_log (actor_id, action, metadata)
  VALUES (v_uid, 'add_blocked_domain', jsonb_build_object('domain', v_domain));
  RETURN jsonb_build_object('domain', v_domain);
END;
$function$;

CREATE OR REPLACE FUNCTION public.admin_adjust_points(p_user_id uuid, p_delta integer, p_reason text, p_target text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_uid uuid;
  v_new_balance integer;
  v_ledger_reason text;
  v_max_adjustment CONSTANT integer := 10000;
BEGIN
  -- Owner-only (20261202100000_owner_and_staff_admins.sql)
  PERFORM public.require_owner();
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;
  v_uid := auth.uid();

  IF NOT public.is_current_user_admin() THEN
    RAISE EXCEPTION 'Only the admin can adjust balances';
  END IF;
  IF p_user_id IS NULL THEN
    RAISE EXCEPTION 'User ID is required';
  END IF;
  IF p_user_id = v_uid THEN
    RAISE EXCEPTION 'You cannot adjust your own balance';
  END IF;
  IF p_delta IS NULL OR p_delta = 0 THEN
    RAISE EXCEPTION 'Delta cannot be zero';
  END IF;
  IF abs(p_delta::bigint) > v_max_adjustment THEN
    RAISE EXCEPTION 'Balance adjustment cannot exceed % in either direction', v_max_adjustment;
  END IF;
  IF p_target IS NULL OR p_target NOT IN ('points', 'wallet') THEN
    RAISE EXCEPTION 'Target must be points or wallet';
  END IF;
  IF p_reason IS NULL OR length(trim(p_reason)) < 5 THEN
    RAISE EXCEPTION 'Reason must be at least 5 characters';
  END IF;

  v_ledger_reason := CASE
    WHEN p_target = 'points' THEN 'admin_adjust_points'
    ELSE 'admin_adjust_wallet'
  END;

  IF p_target = 'points' THEN
    UPDATE public.profiles
    SET points = points + p_delta
    WHERE id = p_user_id
    RETURNING points INTO v_new_balance;
  ELSE
    UPDATE public.profiles
    SET wallet = wallet + p_delta
    WHERE id = p_user_id
    RETURNING wallet INTO v_new_balance;
  END IF;

  IF v_new_balance IS NULL THEN
    RAISE EXCEPTION 'User not found';
  END IF;
  IF v_new_balance < 0 THEN
    RAISE EXCEPTION 'Adjustment would make balance negative (result: %)', v_new_balance;
  END IF;

  INSERT INTO public.point_ledger (user_id, delta, reason, metadata)
  VALUES (
    p_user_id,
    p_delta,
    v_ledger_reason,
    jsonb_build_object('target', p_target)
  );

  INSERT INTO public.admin_action_log (
    actor_id, target_user_id, action, amount, metadata
  )
  VALUES (
    v_uid,
    p_user_id,
    CASE WHEN p_target = 'points' THEN 'adjust_points' ELSE 'adjust_wallet' END,
    p_delta,
    jsonb_build_object('reason', trim(p_reason), 'new_balance', v_new_balance)
  );

  RETURN jsonb_build_object(
    'user_id', p_user_id,
    'new_balance', v_new_balance,
    'delta', p_delta,
    'target', p_target
  );
END;
$function$;

CREATE OR REPLACE FUNCTION public.admin_assign_player_partner(p_lookup text, p_partner_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_player uuid;
BEGIN
  -- Owner-only (20261202100000_owner_and_staff_admins.sql)
  PERFORM public.require_owner();
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Not authenticated'; END IF;
  IF NOT public.is_current_user_admin() THEN RAISE EXCEPTION 'Admin only'; END IF;
  v_player := public.admin_find_user(p_lookup);
  IF (SELECT is_admin FROM public.profiles WHERE id = v_player) THEN
    RAISE EXCEPTION 'An admin account cannot be a partner''s player';
  END IF;
  IF p_partner_id IS NOT NULL THEN
    IF NOT EXISTS (SELECT 1 FROM public.partners WHERE user_id = p_partner_id) THEN
      RAISE EXCEPTION 'Partner not found';
    END IF;
    IF p_partner_id = v_player THEN RAISE EXCEPTION 'A partner cannot be their own player'; END IF;
  END IF;
  IF EXISTS (SELECT 1 FROM public.partners WHERE user_id = v_player) THEN
    RAISE EXCEPTION 'That account is a partner';
  END IF;
  UPDATE public.profiles SET partner_id = p_partner_id WHERE id = v_player;
  INSERT INTO public.admin_action_log (actor_id, action, metadata)
  VALUES (auth.uid(), 'assign_player_partner', jsonb_build_object('player_id', v_player, 'partner_id', p_partner_id));
  RETURN jsonb_build_object('player_id', v_player,
    'player_name', (SELECT display_name FROM public.profiles WHERE id = v_player),
    'partner_id', p_partner_id);
END;
$function$;

CREATE OR REPLACE FUNCTION public.admin_mark_email_verified(p_user_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_uid uuid;
  v_verified_at timestamptz;
  v_was_verified boolean;
BEGIN
  -- Owner-only (20261202100000_owner_and_staff_admins.sql)
  PERFORM public.require_owner();
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Not authenticated'; END IF;
  v_uid := auth.uid();
  IF NOT public.is_current_user_admin() THEN RAISE EXCEPTION 'Admin only'; END IF;
  IF p_user_id IS NULL THEN RAISE EXCEPTION 'User ID is required'; END IF;
  SELECT email_verified_at IS NOT NULL INTO v_was_verified
  FROM public.profiles WHERE id = p_user_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'User not found'; END IF;
  UPDATE public.profiles
  SET email_verified_at = COALESCE(email_verified_at, now())
  WHERE id = p_user_id
  RETURNING email_verified_at INTO v_verified_at;
  IF NOT v_was_verified THEN
    INSERT INTO public.admin_action_log (actor_id, target_user_id, action, metadata)
    VALUES (v_uid, p_user_id, 'verify_email', '{}'::jsonb);
  END IF;
  RETURN jsonb_build_object('email_verified_at', v_verified_at);
END;
$function$;

CREATE OR REPLACE FUNCTION public.admin_pause_partner(p_user_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
BEGIN
  -- Owner-only (20261202100000_owner_and_staff_admins.sql)
  PERFORM public.require_owner();
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Not authenticated'; END IF;
  IF NOT public.is_current_user_admin() THEN RAISE EXCEPTION 'Admin only'; END IF;
  PERFORM public.close_partner_weeks();
  UPDATE public.partners SET active = false, paused_at = now(), updated_at = now()
  WHERE user_id = p_user_id AND active;
  IF NOT FOUND THEN RAISE EXCEPTION 'Partner not found or already paused'; END IF;
  INSERT INTO public.admin_action_log (actor_id, action, metadata)
  VALUES (auth.uid(), 'pause_partner', jsonb_build_object('user_id', p_user_id));
  RETURN jsonb_build_object('user_id', p_user_id, 'active', false);
END;
$function$;

CREATE OR REPLACE FUNCTION public.admin_remove_partner(p_user_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_partner public.partners%ROWTYPE;
  v_due bigint;
  v_players integer;
  v_paid jsonb;
  v_paid_total bigint;
BEGIN
  -- Owner-only (20261202100000_owner_and_staff_admins.sql)
  PERFORM public.require_owner();
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Not authenticated'; END IF;
  IF NOT public.is_current_user_admin() THEN RAISE EXCEPTION 'Admin only'; END IF;
  -- Close finished weeks first, so a week that just ended is checked for money owed.
  PERFORM public.close_partner_weeks();
  SELECT * INTO v_partner FROM public.partners WHERE user_id = p_user_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Partner not found'; END IF;

  SELECT COALESCE(SUM(share), 0) INTO v_due
  FROM public.partner_weeks WHERE partner_id = p_user_id AND status = 'due';
  IF v_due > 0 THEN
    RAISE EXCEPTION 'You still owe this partner ₹% for finished weeks. Pay and mark those weeks paid first.', v_due;
  END IF;

  SELECT count(*) INTO v_players
  FROM public.profiles WHERE partner_id = p_user_id AND id <> p_user_id AND NOT is_admin;

  SELECT COALESCE(jsonb_agg(jsonb_build_object(
      'week_start', w.week_start, 'share', w.share, 'share_percent', w.share_percent,
      'paid_at', w.paid_at, 'paid_utr', w.paid_utr
    ) ORDER BY w.week_start), '[]'::jsonb),
    COALESCE(SUM(w.share), 0)
  INTO v_paid, v_paid_total
  FROM public.partner_weeks w WHERE w.partner_id = p_user_id AND w.status = 'paid';

  DELETE FROM public.partner_weeks WHERE partner_id = p_user_id;
  -- profiles.partner_id is ON DELETE SET NULL: their players are untagged here.
  DELETE FROM public.partners WHERE user_id = p_user_id;

  INSERT INTO public.admin_action_log (actor_id, action, metadata)
  VALUES (auth.uid(), 'remove_partner', jsonb_build_object(
    'user_id', p_user_id,
    'share_percent', v_partner.share_percent,
    'was_active', v_partner.active,
    'first_week', v_partner.first_week,
    'partner_since', v_partner.created_at,
    'payout_upi', v_partner.payout_upi,
    'players_untagged', v_players,
    'paid_total', v_paid_total,
    'paid_weeks', v_paid
  ));
  RETURN jsonb_build_object('user_id', p_user_id, 'players_untagged', v_players, 'paid_total', v_paid_total);
END;
$function$;

CREATE OR REPLACE FUNCTION public.admin_save_partner(p_lookup text, p_share_percent integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_uid uuid := auth.uid();
  v_user uuid;
  v_existing public.partners%ROWTYPE;
  v_tagged integer := 0;
  v_last_week date;
  v_last_carry bigint;
  v_from date;
  v_to date;
BEGIN
  -- Owner-only (20261202100000_owner_and_staff_admins.sql)
  PERFORM public.require_owner();
  IF v_uid IS NULL THEN RAISE EXCEPTION 'Not authenticated'; END IF;
  IF NOT public.is_current_user_admin() THEN RAISE EXCEPTION 'Admin only'; END IF;
  IF p_share_percent IS NOT NULL AND (p_share_percent < 1 OR p_share_percent > 100) THEN
    RAISE EXCEPTION 'Fixed share must be a whole number from 1 to 100 (leave it empty to use the levels)';
  END IF;
  v_user := public.admin_find_user(p_lookup);
  IF (SELECT is_admin FROM public.profiles WHERE id = v_user) THEN
    RAISE EXCEPTION 'An admin account cannot be a partner';
  END IF;
  -- Close finished weeks first, so a new share only applies from now on.
  PERFORM public.close_partner_weeks();
  SELECT * INTO v_existing FROM public.partners WHERE user_id = v_user FOR UPDATE;
  IF FOUND THEN
    IF NOT v_existing.active THEN
      -- Turned back on: the finished weeks while paused earn nothing, and any
      -- carried loss stays carried (a pause never wipes it).
      SELECT week_start, carry_out INTO v_last_week, v_last_carry
      FROM public.partner_weeks WHERE partner_id = v_user ORDER BY week_start DESC LIMIT 1;
      v_from := COALESCE(v_last_week + 7, v_existing.first_week);
      v_to := public.partner_last_closed_week();
      v_last_carry := COALESCE(v_last_carry, 0);
      IF v_from <= v_to THEN
        INSERT INTO public.partner_weeks (partner_id, week_start, bets, wins, bonuses, net, carry_in,
          share_percent, share, carry_out, status)
        SELECT v_user, g::date, 0, 0, 0, 0, v_last_carry,
          public.partner_percent_for(p_share_percent, 0), 0, v_last_carry, 'nothing_due'
        FROM generate_series(v_from::timestamp, v_to::timestamp, interval '7 days') AS g
        ON CONFLICT (partner_id, week_start) DO NOTHING;
      END IF;
    END IF;
    UPDATE public.partners
    SET share_percent = p_share_percent, active = true, paused_at = NULL, updated_at = now()
    WHERE user_id = v_user;
  ELSE
    INSERT INTO public.partners (user_id, share_percent, first_week)
    VALUES (v_user, p_share_percent, public.partner_week_of((now() AT TIME ZONE 'Asia/Kolkata')::date));
    -- Players they had already invited, who have no partner yet.
    UPDATE public.profiles SET partner_id = v_user
    WHERE referred_by = v_user AND partner_id IS NULL AND id <> v_user AND NOT is_admin;
    GET DIAGNOSTICS v_tagged = ROW_COUNT;
  END IF;
  -- A partner is never their own player.
  UPDATE public.profiles SET partner_id = NULL WHERE id = v_user;
  INSERT INTO public.admin_action_log (actor_id, action, metadata)
  VALUES (v_uid, 'save_partner', jsonb_build_object('user_id', v_user, 'share_percent', p_share_percent, 'tagged_players', v_tagged));
  RETURN jsonb_build_object('user_id', v_user, 'share_percent', p_share_percent, 'tagged_players', v_tagged);
END;
$function$;

CREATE OR REPLACE FUNCTION public.admin_save_partner_levels(p_levels jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_item jsonb;
  v_min bigint;
  v_percent integer;
  v_prev bigint := -1;
  v_count integer := 0;
  v_old jsonb;
BEGIN
  -- Owner-only (20261202100000_owner_and_staff_admins.sql)
  PERFORM public.require_owner();
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Not authenticated'; END IF;
  IF NOT public.is_current_user_admin() THEN RAISE EXCEPTION 'Admin only'; END IF;
  IF p_levels IS NULL OR jsonb_typeof(p_levels) <> 'array' OR jsonb_array_length(p_levels) = 0 THEN
    RAISE EXCEPTION 'Add at least one level';
  END IF;
  IF jsonb_array_length(p_levels) > 10 THEN RAISE EXCEPTION 'At most 10 levels'; END IF;
  FOR v_item IN SELECT value FROM jsonb_array_elements(p_levels) LOOP
    BEGIN
      v_min := (v_item->>'min_profit')::bigint;
      v_percent := (v_item->>'percent')::integer;
    EXCEPTION WHEN others THEN
      RAISE EXCEPTION 'Each level needs a whole-rupee profit amount and a whole percent';
    END;
    IF v_min IS NULL OR v_percent IS NULL THEN
      RAISE EXCEPTION 'Each level needs a whole-rupee profit amount and a whole percent';
    END IF;
    IF v_count = 0 AND v_min <> 0 THEN RAISE EXCEPTION 'The first level must start at ₹0'; END IF;
    IF v_min <= v_prev THEN RAISE EXCEPTION 'Each level must start at a higher profit than the one before'; END IF;
    IF v_percent < 1 OR v_percent > 100 THEN RAISE EXCEPTION 'Each percent must be from 1 to 100'; END IF;
    v_prev := v_min;
    v_count := v_count + 1;
  END LOOP;

  -- Close finished weeks first, so the new levels only apply from this week on.
  PERFORM public.close_partner_weeks();
  v_old := public.partner_levels_json();
  DELETE FROM public.partner_levels WHERE true;
  INSERT INTO public.partner_levels (min_profit, percent)
  SELECT (value->>'min_profit')::bigint, (value->>'percent')::integer FROM jsonb_array_elements(p_levels);

  INSERT INTO public.admin_action_log (actor_id, action, metadata)
  VALUES (auth.uid(), 'save_partner_levels', jsonb_build_object('old', v_old, 'new', public.partner_levels_json()));
  RETURN public.partner_levels_json();
END;
$function$;

CREATE OR REPLACE FUNCTION public.admin_set_admin(p_user_id uuid, p_is_admin boolean)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_uid uuid;
  v_was_admin boolean;
  v_name text;
  v_admin_count bigint;
BEGIN
  -- Owner-only (20261202100000_owner_and_staff_admins.sql)
  PERFORM public.require_owner();
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;
  v_uid := auth.uid();
  IF p_user_id IS NULL OR p_is_admin IS NULL THEN
    RAISE EXCEPTION 'User ID and admin status are required';
  END IF;

  PERFORM pg_advisory_xact_lock(724102, 1);
  IF NOT public.is_current_user_admin() THEN
    RAISE EXCEPTION 'Only the admin can manage admin roles';
  END IF;

  SELECT is_admin, display_name
  INTO v_was_admin, v_name
  FROM public.profiles
  WHERE id = p_user_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'User not found';
  END IF;

  IF v_was_admin AND NOT p_is_admin THEN
    SELECT count(*) INTO v_admin_count
    FROM public.profiles
    WHERE is_admin;
    IF v_admin_count <= 1 THEN
      RAISE EXCEPTION 'Cannot remove the last administrator';
    END IF;
  END IF;

  IF NOT p_is_admin AND EXISTS (SELECT 1 FROM public.profiles WHERE id = p_user_id AND is_owner) THEN
    RAISE EXCEPTION 'The owner always stays an admin';
  END IF;

  UPDATE public.profiles
  SET is_admin = p_is_admin
  WHERE id = p_user_id;

  INSERT INTO public.admin_action_log (actor_id, target_user_id, action, metadata)
  VALUES (
    v_uid,
    p_user_id,
    CASE WHEN p_is_admin THEN 'grant_admin' ELSE 'revoke_admin' END,
    jsonb_build_object(
      'display_name', v_name,
      'was_admin', v_was_admin,
      'is_admin', p_is_admin
    )
  );

  RETURN jsonb_build_object(
    'user_id', p_user_id,
    'is_admin', p_is_admin,
    'display_name', v_name
  );
END;
$function$;

CREATE OR REPLACE FUNCTION public.admin_set_app_setting(p_key text, p_value text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_uid uuid;
  v_numeric numeric;
  v_value text;
BEGIN
  -- Owner-only (20261202100000_owner_and_staff_admins.sql)
  PERFORM public.require_owner();
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Not authenticated'; END IF;
  v_uid := auth.uid();
  IF NOT public.is_current_user_admin() THEN RAISE EXCEPTION 'Only the admin can update settings'; END IF;
  IF p_key IS NULL OR p_key NOT IN (
    'merchant_upi_id', 'merchant_name', 'approval_time_note',
    'support_whatsapp', 'support_email',
    'max_user_round_points', 'max_number_liability',
    'winners_ticker', 'auto_results'
  ) THEN RAISE EXCEPTION 'Unknown setting'; END IF;
  IF p_value IS NULL THEN RAISE EXCEPTION 'Setting value is required'; END IF;
  v_value := trim(p_value);
  IF p_key NOT IN ('approval_time_note', 'support_whatsapp', 'support_email') AND length(v_value) = 0 THEN
    RAISE EXCEPTION 'Setting value is required';
  END IF;
  IF p_key = 'approval_time_note' AND char_length(v_value) > 120 THEN
    RAISE EXCEPTION 'Approval time note cannot exceed 120 characters';
  END IF;
  IF p_key = 'merchant_upi_id' AND v_value !~ '^[A-Za-z0-9._-]{2,255}@[A-Za-z]{2,64}$' THEN
    RAISE EXCEPTION 'UPI ID must use the format username@provider';
  END IF;
  IF p_key = 'support_whatsapp' AND length(v_value) > 32 THEN
    RAISE EXCEPTION 'Support WhatsApp number is invalid';
  END IF;
  IF p_key = 'support_whatsapp' AND length(v_value) > 0
     AND v_value !~ '^\+?[1-9][0-9]{7,14}$' THEN
    RAISE EXCEPTION 'Support WhatsApp must be an international phone number';
  END IF;
  IF p_key = 'support_email' AND length(v_value) > 254 THEN
    RAISE EXCEPTION 'Support email is invalid';
  END IF;
  IF p_key = 'support_email' AND length(v_value) > 0
     AND v_value !~ '^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$' THEN
    RAISE EXCEPTION 'Support email is invalid';
  END IF;
  IF p_key IN ('max_user_round_points', 'max_number_liability') THEN
    IF v_value !~ '^[1-9][0-9]*$' THEN RAISE EXCEPTION 'Exposure limits must be positive whole numbers'; END IF;
    v_numeric := v_value::numeric;
    IF v_numeric > 2147483647 THEN RAISE EXCEPTION 'Exposure limit is too large'; END IF;
  END IF;
  IF p_key = 'winners_ticker' AND v_value NOT IN ('on', 'off') THEN
    RAISE EXCEPTION 'Winners ticker must be on or off';
  END IF;
  IF p_key = 'auto_results' AND v_value NOT IN ('on', 'off') THEN
    RAISE EXCEPTION 'Automatic results must be on or off';
  END IF;
  INSERT INTO public.app_settings (key, value, updated_by)
  VALUES (p_key, v_value, v_uid)
  ON CONFLICT (key) DO UPDATE SET value = EXCLUDED.value, updated_by = v_uid, updated_at = now();
  INSERT INTO public.admin_action_log (actor_id, action, metadata)
  VALUES (v_uid, 'set_setting', jsonb_build_object('key', p_key, 'value', v_value));
  RETURN jsonb_build_object('key', p_key, 'value', v_value);
END;
$function$;

CREATE OR REPLACE FUNCTION public.admin_set_game_holiday(p_game text, p_reopens_on date, p_note text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_uid uuid;
  v_today date := (clock_timestamp() AT TIME ZONE 'Asia/Kolkata')::date;
  v_note text := NULLIF(trim(COALESCE(p_note, '')), '');
BEGIN
  -- Owner-only (20261202100000_owner_and_staff_admins.sql)
  PERFORM public.require_owner();
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Not authenticated'; END IF;
  v_uid := auth.uid();
  IF NOT public.is_current_user_admin() THEN RAISE EXCEPTION 'Only the admin can set holidays'; END IF;
  IF p_game IS NULL OR NOT EXISTS (SELECT 1 FROM public.game_schedule WHERE game = p_game) THEN
    RAISE EXCEPTION 'Invalid game';
  END IF;
  IF p_reopens_on IS NOT NULL AND p_reopens_on <= v_today THEN
    RAISE EXCEPTION 'Reopen date must be after today';
  END IF;
  IF p_reopens_on IS NOT NULL AND p_reopens_on > v_today + 366 THEN
    RAISE EXCEPTION 'Reopen date must be within a year';
  END IF;
  IF v_note IS NOT NULL AND char_length(v_note) > 160 THEN
    RAISE EXCEPTION 'Holiday note cannot exceed 160 characters';
  END IF;

  UPDATE public.game_schedule
  SET holiday_reopens_on = p_reopens_on,
      holiday_note = CASE WHEN p_reopens_on IS NULL THEN NULL ELSE v_note END
  WHERE game = p_game;

  INSERT INTO public.admin_action_log (actor_id, action, metadata)
  VALUES (
    v_uid,
    CASE WHEN p_reopens_on IS NULL THEN 'end_holiday' ELSE 'set_holiday' END,
    jsonb_build_object('game', p_game, 'reopens_on', p_reopens_on, 'note', v_note)
  );

  RETURN jsonb_build_object('game', p_game, 'reopens_on', p_reopens_on, 'note', v_note);
END;
$function$;

CREATE OR REPLACE FUNCTION public.admin_set_sport_settings(p_settings jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_uid uuid;
  v_row public.sport_settings%ROWTYPE;
  v_comp text;
  v_old_leagues text[];
BEGIN
  -- Owner-only (20261202100000_owner_and_staff_admins.sql)
  PERFORM public.require_owner();
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Not authenticated'; END IF;
  v_uid := auth.uid();
  IF NOT public.is_current_user_admin() THEN RAISE EXCEPTION 'Admin only'; END IF;
  IF COALESCE(jsonb_typeof(p_settings), 'null') <> 'object' THEN
    RAISE EXCEPTION 'Settings must be an object';
  END IF;

  SELECT * INTO v_row FROM public.sport_settings WHERE id = 1 FOR UPDATE;
  v_old_leagues := v_row.cricket_leagues;
  IF p_settings ? 'football_enabled' THEN v_row.football_enabled := (p_settings->>'football_enabled')::boolean; END IF;
  IF p_settings ? 'cricket_enabled' THEN v_row.cricket_enabled := (p_settings->>'cricket_enabled')::boolean; END IF;
  IF p_settings ? 'fee_percent' THEN v_row.fee_percent := (p_settings->>'fee_percent')::integer; END IF;
  IF p_settings ? 'min_bet' THEN v_row.min_bet := (p_settings->>'min_bet')::integer; END IF;
  IF p_settings ? 'max_bet' THEN v_row.max_bet := (p_settings->>'max_bet')::integer; END IF;
  IF p_settings ? 'house_seed' THEN v_row.house_seed := (p_settings->>'house_seed')::integer; END IF;
  IF p_settings ? 'house_seed_daily_matches' THEN
    v_row.house_seed_daily_matches := (p_settings->>'house_seed_daily_matches')::integer;
  END IF;
  IF p_settings ? 'football_competitions' THEN
    IF jsonb_typeof(p_settings->'football_competitions') <> 'array' THEN
      RAISE EXCEPTION 'Competitions must be a list';
    END IF;
    v_row.football_competitions := ARRAY(
      SELECT upper(btrim(x)) FROM jsonb_array_elements_text(p_settings->'football_competitions') x
      WHERE btrim(x) <> '');
    FOREACH v_comp IN ARRAY v_row.football_competitions LOOP
      IF v_comp !~ '^[A-Z0-9]{2,5}$' THEN RAISE EXCEPTION 'Invalid competition code %', v_comp; END IF;
    END LOOP;
  END IF;
  IF p_settings ? 'cricket_leagues' THEN
    IF jsonb_typeof(p_settings->'cricket_leagues') <> 'array' THEN
      RAISE EXCEPTION 'Cricket leagues must be a list';
    END IF;
    v_row.cricket_leagues := ARRAY(
      SELECT DISTINCT lower(btrim(x)) FROM jsonb_array_elements_text(p_settings->'cricket_leagues') x
      WHERE btrim(x) <> '');
    FOREACH v_comp IN ARRAY v_row.cricket_leagues LOOP
      IF v_comp NOT IN ('india', 'ipl', 'wbbl', 'bbl', 'wpl') THEN
        RAISE EXCEPTION 'Unknown cricket league %', v_comp;
      END IF;
    END LOOP;
  END IF;
  IF v_row.fee_percent IS NULL OR v_row.fee_percent NOT BETWEEN 0 AND 30 THEN
    RAISE EXCEPTION 'Fee must be from 0 to 30 percent';
  END IF;
  IF v_row.min_bet IS NULL OR v_row.max_bet IS NULL OR v_row.min_bet < 1
     OR v_row.max_bet > 100000 OR v_row.min_bet > v_row.max_bet THEN
    RAISE EXCEPTION 'Bet limits must be whole numbers with minimum at most maximum (maximum up to 100000)';
  END IF;
  IF v_row.house_seed IS NULL OR v_row.house_seed NOT BETWEEN 0 AND 10000 THEN
    RAISE EXCEPTION 'House money per side must be from 0 to 10000';
  END IF;
  IF v_row.house_seed_daily_matches IS NULL OR v_row.house_seed_daily_matches NOT BETWEEN 0 AND 200 THEN
    RAISE EXCEPTION 'House money matches per day must be from 0 to 200';
  END IF;

  UPDATE public.sport_settings
  SET football_enabled = COALESCE(v_row.football_enabled, false),
      cricket_enabled = COALESCE(v_row.cricket_enabled, false),
      fee_percent = v_row.fee_percent,
      football_competitions = v_row.football_competitions,
      cricket_leagues = v_row.cricket_leagues,
      min_bet = v_row.min_bet, max_bet = v_row.max_bet,
      house_seed = v_row.house_seed,
      house_seed_daily_matches = v_row.house_seed_daily_matches,
      updated_at = now(), updated_by = v_uid
  WHERE id = 1;
  -- A league that was just switched on is searched for on the next sync.
  IF v_row.cricket_leagues IS DISTINCT FROM v_old_leagues THEN
    DELETE FROM public.sport_feed_state WHERE key = 'cricket_discovery';
  END IF;
  INSERT INTO public.admin_action_log (actor_id, action, metadata)
  VALUES (v_uid, 'set_sport_settings', p_settings);

  RETURN (SELECT to_jsonb(s) - 'id' FROM public.sport_settings s WHERE id = 1);
END;
$function$;

CREATE OR REPLACE FUNCTION public.admin_settle_sport_event(p_event_id uuid, p_winner text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_uid uuid;
  v_event public.sport_events%ROWTYPE;
  v_result jsonb;
BEGIN
  -- Owner-only (20261202100000_owner_and_staff_admins.sql)
  PERFORM public.require_owner();
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Not authenticated'; END IF;
  v_uid := auth.uid();
  IF NOT public.is_current_user_admin() THEN RAISE EXCEPTION 'Admin only'; END IF;
  IF p_winner IS NULL OR p_winner NOT IN ('home', 'away', 'draw') THEN
    RAISE EXCEPTION 'Winner must be home, away or draw';
  END IF;
  SELECT * INTO v_event FROM public.sport_events WHERE id = p_event_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Match not found'; END IF;
  IF v_event.state IN ('settled', 'void') THEN
    RAISE EXCEPTION 'This match is already paid out or refunded.';
  END IF;
  IF now() < v_event.starts_at + interval '90 minutes' THEN
    RAISE EXCEPTION 'This match has not finished yet.';
  END IF;
  v_result := public.sport_settle_internal(
    p_event_id, public.sport_outcome_for_winner(v_event.subject_side, v_event.has_draw, p_winner));
  INSERT INTO public.admin_action_log (actor_id, action, metadata)
  VALUES (v_uid, 'settle_sport_event', jsonb_build_object('event_id', p_event_id, 'winner', p_winner));
  RETURN v_result;
END;
$function$;

CREATE OR REPLACE FUNCTION public.admin_toggle_ban(p_user_id uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_uid uuid;
  v_is_admin boolean;
  v_was_banned boolean;
  v_name text;
  v_new_ban boolean;
BEGIN
  -- Owner-only (20261202100000_owner_and_staff_admins.sql)
  PERFORM public.require_owner();
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;
  v_uid := auth.uid();
  IF p_user_id IS NULL THEN
    RAISE EXCEPTION 'User ID is required';
  END IF;
  IF p_user_id = v_uid THEN
    RAISE EXCEPTION 'You cannot ban yourself';
  END IF;

  PERFORM pg_advisory_xact_lock(724102, 1);
  IF NOT public.is_current_user_admin() THEN
    RAISE EXCEPTION 'Only the admin can ban users';
  END IF;

  SELECT is_admin, is_banned, display_name
  INTO v_is_admin, v_was_banned, v_name
  FROM public.profiles
  WHERE id = p_user_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'User not found';
  END IF;
  IF v_is_admin THEN
    RAISE EXCEPTION 'Administrators cannot be banned';
  END IF;

  v_new_ban := NOT v_was_banned;
  UPDATE public.profiles
  SET is_banned = v_new_ban
  WHERE id = p_user_id;

  INSERT INTO public.admin_action_log (actor_id, target_user_id, action, metadata)
  VALUES (
    v_uid,
    p_user_id,
    CASE WHEN v_new_ban THEN 'ban' ELSE 'unban' END,
    jsonb_build_object('display_name', v_name, 'was_banned', v_was_banned)
  );

  RETURN jsonb_build_object(
    'user_id', p_user_id,
    'is_banned', v_new_ban,
    'display_name', v_name
  );
END;
$function$;

CREATE OR REPLACE FUNCTION public.admin_void_sport_event(p_event_id uuid, p_reason text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_uid uuid;
  v_reason text := NULLIF(btrim(p_reason), '');
  v_result jsonb;
BEGIN
  -- Owner-only (20261202100000_owner_and_staff_admins.sql)
  PERFORM public.require_owner();
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Not authenticated'; END IF;
  v_uid := auth.uid();
  IF NOT public.is_current_user_admin() THEN RAISE EXCEPTION 'Admin only'; END IF;
  IF v_reason IS NULL OR length(v_reason) < 3 OR length(v_reason) > 200 THEN
    RAISE EXCEPTION 'Give a reason of 3 to 200 characters';
  END IF;
  IF EXISTS (SELECT 1 FROM public.sport_events
             WHERE id = p_event_id AND state IN ('settled', 'void')) THEN
    RAISE EXCEPTION 'This match is already paid out or refunded.';
  END IF;
  v_result := public.sport_settle_internal(p_event_id, 'void', 'admin: ' || v_reason);
  UPDATE public.sport_events SET hidden = true WHERE id = p_event_id;
  INSERT INTO public.admin_action_log (actor_id, action, metadata)
  VALUES (v_uid, 'void_sport_event', jsonb_build_object('event_id', p_event_id, 'reason', v_reason));
  RETURN v_result;
END;
$function$;

