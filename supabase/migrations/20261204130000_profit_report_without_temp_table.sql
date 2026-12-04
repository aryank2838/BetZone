/*
# Profit report: no temporary table

admin_profit_report() filled a temporary table. That works, but the
function checker (plpgsql_check) cannot see a table created at run time, so
the rest of the function went unchecked. The rows now come from a plain
read-only helper, profit_report_ledger(), and the report is STABLE.
Results are unchanged.
*/

CREATE OR REPLACE FUNCTION public.profit_report_ledger(p_group text, p_start timestamptz, p_end timestamptz)
RETURNS TABLE (period date, user_id uuid, game text, reason text, delta bigint)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
  SELECT public.profit_report_bucket(p_group, (l.created_at AT TIME ZONE 'Asia/Kolkata')::date),
         l.user_id, l.metadata->>'game', l.reason, l.delta::bigint
  FROM public.point_ledger l
  WHERE l.created_at >= p_start AND l.created_at < p_end
    AND (l.reason IN ('selection_submit', 'bet_refund', 'winning_payout',
                      'admin_adjust_points', 'admin_adjust_wallet')
         OR l.reason LIKE '%bonus');
$$;
REVOKE EXECUTE ON FUNCTION public.profit_report_ledger(text, timestamptz, timestamptz) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.admin_profit_report(
  p_from date,
  p_to date,
  p_group text DEFAULT 'week'
)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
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
    FROM public.profit_report_ledger(p_group, v_start, v_end) GROUP BY period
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
    FROM public.profit_report_ledger(p_group, v_start, v_end)
    WHERE game IS NOT NULL AND reason IN ('selection_submit', 'bet_refund', 'winning_payout')
    GROUP BY game
  ) g;

  WITH per_user AS (
    SELECT l.user_id,
      SUM(CASE WHEN reason IN ('selection_submit', 'bet_refund') THEN -delta ELSE 0 END) AS staked,
      SUM(CASE WHEN reason = 'winning_payout' THEN delta ELSE 0 END) AS won,
      COUNT(*) FILTER (WHERE reason = 'selection_submit') AS bets
    FROM public.profit_report_ledger(p_group, v_start, v_end) l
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
