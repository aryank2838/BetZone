/*
# Profit & loss report, daily limits per deposit UPI ID, staff activity log

1. admin_profit_report(from, to, 'week' | 'month')  (owner only)
   One row per week or month, plus totals, a per-game split and the top 10
   winning and losing players for the range. All dates are IST.
   - Weeks match partner weeks: Sunday 00:00 -> next Sunday 00:00 IST,
     labelled by their Monday (Matka is closed on Sunday).
   - staked     = bets placed - bets refunded (Matka and sports)
   - paid_out   = winnings paid
   - gaming_profit = staked - paid_out
   - bonuses    = signup, first-deposit and referral bonuses given
   - adjustments = manual balance adjustments (+ = given to players)
   - partner_share = partner shares of the weeks that start in the period
   - net_profit = gaming_profit - bonuses - adjustments - partner_share
   - deposits / withdrawals = approved, by the time they were processed;
     net_cash = deposits - withdrawals (money in vs out, not profit).

2. Daily limit per deposit UPI ID (deposit_upi_ids.daily_limit, optional).
   Today's total for an ID = its pending + approved requests created today
   (IST). An ID at or over its limit is skipped by the rotation until
   midnight IST. If every active ID is at its limit, Add Money shows
   "not available" until midnight or until the owner raises a limit.
   A submit is never refused for the limit (the player may already have paid).

3. admin_list_actions(...)  (owner only): the admin action log with who did
   it, filterable by admin, action types and IST dates.
*/

-- 1. Profit & loss report ----------------------------------------------------------
CREATE OR REPLACE FUNCTION public.profit_report_bucket(p_group text, p_day date)
RETURNS date
LANGUAGE sql
IMMUTABLE
AS $$
  SELECT CASE WHEN p_group = 'week'
    THEN date_trunc('week', (p_day + 1)::timestamp)::date   -- Sunday belongs to the next week
    ELSE date_trunc('month', p_day::timestamp)::date END;
$$;
REVOKE EXECUTE ON FUNCTION public.profit_report_bucket(text, date) FROM PUBLIC, anon, authenticated;

CREATE INDEX IF NOT EXISTS idx_point_ledger_created_at ON public.point_ledger (created_at);
CREATE INDEX IF NOT EXISTS idx_add_funds_requests_processed_at ON public.add_funds_requests (processed_at);
CREATE INDEX IF NOT EXISTS idx_withdrawals_processed_at ON public.withdrawals (processed_at);

CREATE OR REPLACE FUNCTION public.admin_profit_report(
  p_from date,
  p_to date,
  p_group text DEFAULT 'week'
)
RETURNS jsonb
LANGUAGE plpgsql
-- Not STABLE: it fills a temporary table.
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_from date;
  v_to date;
  v_start timestamptz;
  v_end timestamptz;
  v_step interval;
  v_periods jsonb;
  v_totals jsonb;
  v_games jsonb;
  v_winners jsonb;
  v_losers jsonb;
BEGIN
  PERFORM public.require_owner();
  IF p_from IS NULL OR p_to IS NULL THEN RAISE EXCEPTION 'Choose a start and end date'; END IF;
  IF p_to < p_from THEN RAISE EXCEPTION 'The end date is before the start date'; END IF;
  IF p_group NOT IN ('week', 'month') THEN RAISE EXCEPTION 'Group by week or month'; END IF;

  -- Widen the range to whole weeks / months.
  IF p_group = 'week' THEN
    v_from := public.profit_report_bucket('week', p_from) - 1;  -- Sunday
    v_to := public.profit_report_bucket('week', p_to) + 5;      -- Saturday
    v_step := interval '1 week';
  ELSE
    v_from := date_trunc('month', p_from::timestamp)::date;
    v_to := (date_trunc('month', p_to::timestamp) + interval '1 month - 1 day')::date;
    v_step := interval '1 month';
  END IF;
  IF v_to - v_from > 400 THEN RAISE EXCEPTION 'Choose a range of at most about a year'; END IF;
  v_start := v_from::timestamp AT TIME ZONE 'Asia/Kolkata';
  v_end := (v_to + 1)::timestamp AT TIME ZONE 'Asia/Kolkata';

  CREATE TEMP TABLE IF NOT EXISTS pg_temp.profit_ledger (
    period date, user_id uuid, game text, reason text, delta bigint
  ) ON COMMIT DROP;
  TRUNCATE pg_temp.profit_ledger;
  INSERT INTO pg_temp.profit_ledger
  SELECT public.profit_report_bucket(p_group, (l.created_at AT TIME ZONE 'Asia/Kolkata')::date),
         l.user_id, l.metadata->>'game', l.reason, l.delta::bigint
  FROM public.point_ledger l
  WHERE l.created_at >= v_start AND l.created_at < v_end
    AND (l.reason IN ('selection_submit', 'bet_refund', 'winning_payout',
                      'admin_adjust_points', 'admin_adjust_wallet')
         OR l.reason LIKE '%bonus');

  WITH periods AS (
    SELECT g::date AS period
    FROM generate_series(public.profit_report_bucket(p_group, v_from)::timestamp,
                         public.profit_report_bucket(p_group, v_to)::timestamp, v_step) g
  ), led AS (
    SELECT period,
      SUM(CASE WHEN reason IN ('selection_submit', 'bet_refund') THEN -delta ELSE 0 END) AS staked,
      SUM(CASE WHEN reason = 'winning_payout' THEN delta ELSE 0 END) AS paid_out,
      SUM(CASE WHEN reason LIKE '%bonus' THEN delta ELSE 0 END) AS bonuses,
      SUM(CASE WHEN reason IN ('admin_adjust_points', 'admin_adjust_wallet') THEN delta ELSE 0 END) AS adjustments
    FROM pg_temp.profit_ledger GROUP BY period
  ), dep AS (
    SELECT public.profit_report_bucket(p_group, (processed_at AT TIME ZONE 'Asia/Kolkata')::date) AS period,
      SUM(amount::bigint) AS deposits
    FROM public.add_funds_requests
    WHERE status = 'approved' AND processed_at >= v_start AND processed_at < v_end
    GROUP BY 1
  ), wd AS (
    SELECT public.profit_report_bucket(p_group, (processed_at AT TIME ZONE 'Asia/Kolkata')::date) AS period,
      SUM(amount::bigint) AS withdrawals
    FROM public.withdrawals
    WHERE status = 'approved' AND processed_at >= v_start AND processed_at < v_end
    GROUP BY 1
  ), pw AS (
    SELECT public.profit_report_bucket(p_group, week_start) AS period, SUM(share) AS partner_share
    FROM public.partner_weeks
    WHERE week_start BETWEEN v_from AND v_to
    GROUP BY 1
  ), report_rows AS (
    SELECT p.period,
      COALESCE(led.staked, 0) AS staked,
      COALESCE(led.paid_out, 0) AS paid_out,
      COALESCE(led.staked, 0) - COALESCE(led.paid_out, 0) AS gaming_profit,
      COALESCE(led.bonuses, 0) AS bonuses,
      COALESCE(led.adjustments, 0) AS adjustments,
      COALESCE(pw.partner_share, 0) AS partner_share,
      COALESCE(led.staked, 0) - COALESCE(led.paid_out, 0) - COALESCE(led.bonuses, 0)
        - COALESCE(led.adjustments, 0) - COALESCE(pw.partner_share, 0) AS net_profit,
      COALESCE(dep.deposits, 0) AS deposits,
      COALESCE(wd.withdrawals, 0) AS withdrawals,
      COALESCE(dep.deposits, 0) - COALESCE(wd.withdrawals, 0) AS net_cash
    FROM periods p
    LEFT JOIN led ON led.period = p.period
    LEFT JOIN dep ON dep.period = p.period
    LEFT JOIN wd ON wd.period = p.period
    LEFT JOIN pw ON pw.period = p.period
  )
  SELECT
    COALESCE(jsonb_agg(to_jsonb(report_rows) ORDER BY period), '[]'::jsonb),
    jsonb_build_object(
      'staked', COALESCE(SUM(staked), 0), 'paid_out', COALESCE(SUM(paid_out), 0),
      'gaming_profit', COALESCE(SUM(gaming_profit), 0), 'bonuses', COALESCE(SUM(bonuses), 0),
      'adjustments', COALESCE(SUM(adjustments), 0), 'partner_share', COALESCE(SUM(partner_share), 0),
      'net_profit', COALESCE(SUM(net_profit), 0), 'deposits', COALESCE(SUM(deposits), 0),
      'withdrawals', COALESCE(SUM(withdrawals), 0), 'net_cash', COALESCE(SUM(net_cash), 0))
  INTO v_periods, v_totals
  FROM report_rows;

  SELECT COALESCE(jsonb_agg(g ORDER BY g.staked DESC, g.game), '[]'::jsonb) INTO v_games
  FROM (
    SELECT game,
      SUM(CASE WHEN reason IN ('selection_submit', 'bet_refund') THEN -delta ELSE 0 END) AS staked,
      SUM(CASE WHEN reason = 'winning_payout' THEN delta ELSE 0 END) AS paid_out,
      SUM(CASE WHEN reason IN ('selection_submit', 'bet_refund') THEN -delta ELSE 0 END)
        - SUM(CASE WHEN reason = 'winning_payout' THEN delta ELSE 0 END) AS gaming_profit,
      COUNT(DISTINCT user_id) FILTER (WHERE reason = 'selection_submit') AS players
    FROM pg_temp.profit_ledger
    WHERE game IS NOT NULL AND reason IN ('selection_submit', 'bet_refund', 'winning_payout')
    GROUP BY game
  ) g;

  WITH per_user AS (
    SELECT l.user_id,
      SUM(CASE WHEN reason IN ('selection_submit', 'bet_refund') THEN -delta ELSE 0 END) AS staked,
      SUM(CASE WHEN reason = 'winning_payout' THEN delta ELSE 0 END) AS won,
      COUNT(*) FILTER (WHERE reason = 'selection_submit') AS bets
    FROM pg_temp.profit_ledger l
    WHERE reason IN ('selection_submit', 'bet_refund', 'winning_payout')
    GROUP BY l.user_id
  ), named AS (
    SELECT u.user_id, COALESCE(p.display_name, 'Unnamed') AS name, u.staked, u.won,
      u.won - u.staked AS player_net, u.bets,
      CASE WHEN u.staked > 0 THEN round(u.won::numeric / u.staked, 2) END AS return_ratio
    FROM per_user u LEFT JOIN public.profiles p ON p.id = u.user_id
  )
  SELECT
    COALESCE((SELECT jsonb_agg(to_jsonb(w) ORDER BY w.player_net DESC)
              FROM (SELECT * FROM named WHERE player_net > 0 ORDER BY player_net DESC LIMIT 10) w), '[]'::jsonb),
    COALESCE((SELECT jsonb_agg(to_jsonb(w) ORDER BY w.player_net)
              FROM (SELECT * FROM named WHERE player_net < 0 ORDER BY player_net LIMIT 10) w), '[]'::jsonb)
  INTO v_winners, v_losers;

  RETURN jsonb_build_object(
    'from', v_from, 'to', v_to, 'group', p_group,
    'periods', v_periods, 'totals', v_totals, 'games', v_games,
    'top_winners', v_winners, 'top_losers', v_losers
  );
END;
$$;
REVOKE EXECUTE ON FUNCTION public.admin_profit_report(date, date, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_profit_report(date, date, text) TO authenticated;

-- 2. Daily limit per deposit UPI ID ------------------------------------------------
ALTER TABLE public.deposit_upi_ids
  ADD COLUMN IF NOT EXISTS daily_limit integer CHECK (daily_limit IS NULL OR daily_limit > 0);

CREATE INDEX IF NOT EXISTS add_funds_requests_paid_to_upi_created_idx
  ON public.add_funds_requests (lower(paid_to_upi), created_at);

-- Each listed ID with today's (IST) pending + approved total.
CREATE OR REPLACE FUNCTION public.deposit_upi_today()
RETURNS TABLE (upi_id text, sort_order integer, active boolean, daily_limit integer, today_total bigint, available boolean)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
  WITH today AS (
    SELECT lower(paid_to_upi) AS upi, SUM(amount::bigint) AS total
    FROM public.add_funds_requests
    WHERE status IN ('pending', 'approved')
      AND paid_to_upi IS NOT NULL
      AND created_at >= ((now() AT TIME ZONE 'Asia/Kolkata')::date::timestamp AT TIME ZONE 'Asia/Kolkata')
    GROUP BY 1
  )
  SELECT d.upi_id, d.position, d.active, d.daily_limit, COALESCE(t.total, 0),
    d.active AND (d.daily_limit IS NULL OR COALESCE(t.total, 0) < d.daily_limit)
  FROM public.deposit_upi_ids d
  LEFT JOIN today t ON t.upi = lower(d.upi_id);
$$;
REVOKE EXECUTE ON FUNCTION public.deposit_upi_today() FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.next_deposit_upi(p_uid uuid)
RETURNS text
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_available integer;
  v_last text;
  v_last_position integer;
  v_result text;
BEGIN
  -- At most 10 rows, so reading deposit_upi_today() a few times is cheap.
  SELECT count(*) INTO v_available FROM public.deposit_upi_today() t WHERE t.available;
  IF v_available = 0 THEN RETURN NULL; END IF;

  SELECT paid_to_upi INTO v_last
  FROM public.add_funds_requests
  WHERE user_id = p_uid AND paid_to_upi IS NOT NULL
  ORDER BY created_at DESC, id DESC
  LIMIT 1;

  IF v_last IS NOT NULL THEN
    SELECT t.sort_order INTO v_last_position FROM public.deposit_upi_today() t WHERE lower(t.upi_id) = lower(v_last);
  END IF;

  IF v_last_position IS NOT NULL THEN
    SELECT t.upi_id INTO v_result FROM public.deposit_upi_today() t
    WHERE t.available
    ORDER BY (t.sort_order <= v_last_position), t.sort_order
    LIMIT 1;
    RETURN v_result;
  END IF;

  SELECT t.upi_id INTO v_result FROM public.deposit_upi_today() t
  WHERE t.available
  ORDER BY t.sort_order
  OFFSET (('x' || substr(md5(p_uid::text), 1, 7))::bit(28)::integer % v_available)
  LIMIT 1;
  RETURN v_result;
END;
$$;
REVOKE EXECUTE ON FUNCTION public.next_deposit_upi(uuid) FROM PUBLIC, anon, authenticated;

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
    SELECT jsonb_agg(jsonb_build_object(
      'upi_id', t.upi_id, 'active', t.active, 'daily_limit', t.daily_limit,
      'today_total', t.today_total, 'available', t.available
    ) ORDER BY t.sort_order)
    FROM public.deposit_upi_today() t
  ), '[]'::jsonb);
END;
$$;

-- p_upis: [{"upi_id": "ab@ybl", "active": true, "daily_limit": 50000 | null}, ...]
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
  v_limit_text text;
  v_limit integer;
  v_position integer := 0;
  v_first_active text;
BEGIN
  PERFORM public.require_owner();
  IF p_upis IS NULL OR jsonb_typeof(p_upis) <> 'array' THEN RAISE EXCEPTION 'UPI list is required'; END IF;
  IF jsonb_array_length(p_upis) = 0 THEN RAISE EXCEPTION 'Add at least one UPI ID'; END IF;
  IF jsonb_array_length(p_upis) > 10 THEN RAISE EXCEPTION 'You can add at most 10 UPI IDs'; END IF;

  v_before := public.admin_list_deposit_upis();
  LOCK TABLE public.deposit_upi_ids IN SHARE ROW EXCLUSIVE MODE;
  DELETE FROM public.deposit_upi_ids WHERE true;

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
    v_limit_text := NULLIF(trim(COALESCE(v_item->>'daily_limit', '')), '');
    IF v_limit_text IS NOT NULL AND (v_limit_text !~ '^[1-9][0-9]{0,8}$') THEN
      RAISE EXCEPTION 'Daily limit for % must be a whole number above 0', v_upi;
    END IF;
    v_limit := v_limit_text::integer;
    INSERT INTO public.deposit_upi_ids (upi_id, position, active, daily_limit)
    VALUES (v_upi, v_position, COALESCE((v_item->>'active')::boolean, true), v_limit);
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

-- 3. Staff activity log ----------------------------------------------------------------
CREATE INDEX IF NOT EXISTS admin_action_log_created_idx ON public.admin_action_log (created_at DESC, id DESC);
CREATE INDEX IF NOT EXISTS admin_action_log_actor_created_idx ON public.admin_action_log (actor_id, created_at DESC);

CREATE OR REPLACE FUNCTION public.admin_list_actions(
  p_actor uuid DEFAULT NULL,
  p_actions text[] DEFAULT NULL,
  p_from date DEFAULT NULL,
  p_to date DEFAULT NULL,
  p_limit integer DEFAULT 50,
  p_offset integer DEFAULT 0
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_rows jsonb;
  v_total bigint;
  v_admins jsonb;
BEGIN
  PERFORM public.require_owner();
  p_limit := LEAST(GREATEST(COALESCE(p_limit, 50), 1), 200);
  p_offset := GREATEST(COALESCE(p_offset, 0), 0);

  WITH filtered AS (
    SELECT l.*
    FROM public.admin_action_log l
    WHERE (p_actor IS NULL OR l.actor_id = p_actor)
      AND (p_actions IS NULL OR cardinality(p_actions) = 0 OR l.action = ANY (p_actions))
      AND (p_from IS NULL OR l.created_at >= (p_from::timestamp AT TIME ZONE 'Asia/Kolkata'))
      AND (p_to IS NULL OR l.created_at < ((p_to + 1)::timestamp AT TIME ZONE 'Asia/Kolkata'))
  ), page AS (
    SELECT f.*,
      -- Some actions record the player in metadata instead of target_user_id.
      COALESCE(f.target_user_id,
        CASE WHEN f.metadata->>'user_id' ~ '^[0-9a-f-]{36}$' THEN (f.metadata->>'user_id')::uuid END,
        CASE WHEN f.metadata->>'player_id' ~ '^[0-9a-f-]{36}$' THEN (f.metadata->>'player_id')::uuid END
      ) AS subject_id
    FROM filtered f
    ORDER BY f.created_at DESC, f.id DESC
    LIMIT p_limit OFFSET p_offset
  )
  SELECT
    COALESCE(jsonb_agg(jsonb_build_object(
      'id', p.id,
      'created_at', p.created_at,
      'action', p.action,
      'actor_id', p.actor_id,
      'actor_name', CASE WHEN p.actor_id IS NULL THEN NULL ELSE COALESCE(a.display_name, 'Unknown admin') END,
      'actor_is_owner', COALESCE(a.is_owner, false),
      'subject_id', p.subject_id,
      'subject_name', s.display_name,
      'amount', p.amount,
      'game', p.game,
      'round_date', p.round_date,
      'metadata', p.metadata
    ) ORDER BY p.created_at DESC, p.id DESC), '[]'::jsonb)
  INTO v_rows
  FROM page p
  LEFT JOIN public.profiles a ON a.id = p.actor_id
  LEFT JOIN public.profiles s ON s.id = p.subject_id;

  SELECT count(*) INTO v_total
  FROM public.admin_action_log l
  WHERE (p_actor IS NULL OR l.actor_id = p_actor)
    AND (p_actions IS NULL OR cardinality(p_actions) = 0 OR l.action = ANY (p_actions))
    AND (p_from IS NULL OR l.created_at >= (p_from::timestamp AT TIME ZONE 'Asia/Kolkata'))
    AND (p_to IS NULL OR l.created_at < ((p_to + 1)::timestamp AT TIME ZONE 'Asia/Kolkata'));

  -- Everyone who is an admin now or appears in the log, for the filter.
  SELECT COALESCE(jsonb_agg(jsonb_build_object('id', x.id, 'name', COALESCE(x.display_name, 'Unnamed'),
           'is_owner', x.is_owner, 'is_admin', x.is_admin) ORDER BY x.is_owner DESC, x.display_name), '[]'::jsonb)
  INTO v_admins
  FROM public.profiles x
  WHERE x.is_admin OR x.id IN (SELECT DISTINCT actor_id FROM public.admin_action_log WHERE actor_id IS NOT NULL);

  RETURN jsonb_build_object('rows', v_rows, 'total', v_total, 'admins', v_admins);
END;
$$;
REVOKE EXECUTE ON FUNCTION public.admin_list_actions(uuid, text[], date, date, integer, integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_list_actions(uuid, text[], date, date, integer, integer) TO authenticated;
