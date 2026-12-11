/*
# Daily Lottery: closing reminder and result notifications

1. Closing reminder (push kind 'lottery_closing', amount = jackpot now):
   about 1 hour before ticket sales close, once per draw, to players who
   - have notifications on (push_enqueue skips the rest),
   - placed any bet in the last 30 days,
   - have not bought a ticket for this draw yet,
   - are not admins, not banned, and not on a cool-off or self-exclusion.
   The owner can turn it off in admin (lottery_settings.reminders).

2. Result notification (push kind 'lottery_result', reason = the numbers):
   once per draw, to ticket holders who won nothing. Winners already get the
   "You won ₹X" notification from the winning_payout trigger.

Both are sent from lottery_tick(), which pg_cron calls every minute, and each
draw is claimed with an UPDATE so a notification never goes out twice.
*/

ALTER TABLE public.lottery_settings
  ADD COLUMN IF NOT EXISTS reminders boolean NOT NULL DEFAULT true;

ALTER TABLE public.lottery_draws
  ADD COLUMN IF NOT EXISTS reminder_sent_at timestamptz,
  ADD COLUMN IF NOT EXISTS result_pushed_at timestamptz;

-- Draws that are already finished never get a late result notification.
UPDATE public.lottery_draws SET result_pushed_at = now()
WHERE result_pushed_at IS NULL AND state IN ('drawn', 'void');

ALTER TABLE public.push_outbox DROP CONSTRAINT IF EXISTS push_outbox_kind_check;
ALTER TABLE public.push_outbox
  ADD CONSTRAINT push_outbox_kind_check CHECK (kind IN (
    'deposit_approved', 'deposit_rejected', 'withdrawal_approved', 'withdrawal_rejected', 'winnings',
    'match_starting', 'referral_bonus',
    'admin_deposit', 'admin_withdrawal', 'admin_waiting', 'admin_test',
    'admin_daily_summary', 'admin_result_auto', 'admin_result_check',
    'lottery_closing', 'lottery_result'
  ));

-- ---------------------------------------------------------------------------
-- 1. Closing reminder
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.lottery_push_reminder()
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_draw public.lottery_draws%ROWTYPE;
  v_jackpot bigint;
  v_player uuid;
  v_queued integer := 0;
BEGIN
  IF NOT COALESCE((SELECT reminders FROM public.lottery_settings WHERE id = 1), false) THEN
    RETURN 0;
  END IF;

  -- Claim the draw: sent at most once, even if two ticks overlap. Not in the
  -- last 5 minutes, when there is no time left to buy.
  UPDATE public.lottery_draws
  SET reminder_sent_at = now()
  WHERE state = 'open'
    AND reminder_sent_at IS NULL
    AND closes_at > now() + interval '5 minutes'
    AND closes_at <= now() + interval '60 minutes'
  RETURNING * INTO v_draw;
  IF NOT FOUND THEN RETURN 0; END IF;

  v_jackpot := v_draw.sales - v_draw.sales * v_draw.house_percent / 100
               - v_draw.sales * v_draw.second_percent / 100
               + v_draw.carried_in + v_draw.house_added;

  FOR v_player IN
    SELECT p.id
    FROM public.profiles p
    WHERE NOT p.is_admin
      AND NOT COALESCE(p.is_banned, false)
      AND EXISTS (SELECT 1 FROM public.push_subscriptions s WHERE s.user_id = p.id)
      AND EXISTS (
        SELECT 1 FROM public.point_ledger l
        WHERE l.user_id = p.id AND l.reason = 'selection_submit'
          AND l.created_at >= now() - interval '30 days')
      AND NOT EXISTS (
        SELECT 1 FROM public.lottery_tickets t
        WHERE t.draw_id = v_draw.id AND t.user_id = p.id)
      AND NOT EXISTS (
        SELECT 1 FROM public.user_limits u
        WHERE u.user_id = p.id
          AND (u.cooldown_until > now() OR u.self_excluded_until > now()))
  LOOP
    PERFORM public.push_enqueue(v_player, 'lottery_closing', LEAST(v_jackpot, 2147483647)::integer, NULL);
    v_queued := v_queued + 1;
  END LOOP;
  RETURN v_queued;
END;
$$;
REVOKE EXECUTE ON FUNCTION public.lottery_push_reminder() FROM PUBLIC, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 2. Result notification for ticket holders who won nothing
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.lottery_push_results()
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_draw public.lottery_draws%ROWTYPE;
  v_numbers text;
  v_player uuid;
  v_queued integer := 0;
BEGIN
  FOR v_draw IN
    UPDATE public.lottery_draws
    SET result_pushed_at = now()
    WHERE state = 'drawn' AND result_pushed_at IS NULL
    RETURNING *
  LOOP
    -- An old draw found late (cron was down) is not announced.
    CONTINUE WHEN v_draw.drawn_at IS NULL OR v_draw.drawn_at < now() - interval '2 hours';
    SELECT string_agg(n::text, ' · ' ORDER BY n) INTO v_numbers FROM unnest(v_draw.numbers) n;
    FOR v_player IN
      SELECT t.user_id
      FROM public.lottery_tickets t
      WHERE t.draw_id = v_draw.id
      GROUP BY t.user_id
      HAVING COALESCE(SUM(t.payout), 0) = 0
    LOOP
      PERFORM public.push_enqueue(v_player, 'lottery_result', 0, v_numbers);
      v_queued := v_queued + 1;
    END LOOP;
  END LOOP;
  RETURN v_queued;
END;
$$;
REVOKE EXECUTE ON FUNCTION public.lottery_push_results() FROM PUBLIC, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 3. lottery_tick: same as before, then the two notification steps
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.lottery_tick()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_id uuid;
  v_done jsonb := '[]'::jsonb;
  v_live uuid;
BEGIN
  UPDATE public.lottery_draws SET state = 'closed'
  WHERE state = 'open' AND closes_at <= now();

  FOR v_id IN
    SELECT id FROM public.lottery_draws WHERE state = 'closed' AND draw_at <= now() ORDER BY draw_at
  LOOP
    v_done := v_done || public.lottery_settle_internal(v_id);
  END LOOP;

  v_live := public.lottery_ensure_draw();

  -- Notifications are extra: a failure here must never stop a draw.
  BEGIN
    PERFORM public.lottery_push_results();
    PERFORM public.lottery_push_reminder();
  EXCEPTION WHEN OTHERS THEN
    RAISE WARNING 'lottery notifications failed: %', SQLERRM;
  END;

  RETURN jsonb_build_object('settled', v_done, 'live_draw', v_live);
END;
$$;
REVOKE EXECUTE ON FUNCTION public.lottery_tick() FROM PUBLIC, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 4. Owner setting: same as before, plus 'reminders'
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.admin_set_lottery_settings(p_settings jsonb)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_uid uuid;
  v_row public.lottery_settings%ROWTYPE;
BEGIN
  PERFORM public.require_owner();
  v_uid := auth.uid();
  IF COALESCE(jsonb_typeof(p_settings), 'null') <> 'object' THEN
    RAISE EXCEPTION 'Settings must be an object';
  END IF;

  SELECT * INTO v_row FROM public.lottery_settings WHERE id = 1 FOR UPDATE;
  IF p_settings ? 'enabled' THEN v_row.enabled := (p_settings->>'enabled')::boolean; END IF;
  IF p_settings ? 'reminders' THEN v_row.reminders := (p_settings->>'reminders')::boolean; END IF;
  IF p_settings ? 'ticket_price' THEN v_row.ticket_price := (p_settings->>'ticket_price')::integer; END IF;
  IF p_settings ? 'house_percent' THEN v_row.house_percent := (p_settings->>'house_percent')::integer; END IF;
  IF p_settings ? 'second_percent' THEN v_row.second_percent := (p_settings->>'second_percent')::integer; END IF;
  IF p_settings ? 'max_tickets' THEN v_row.max_tickets := (p_settings->>'max_tickets')::integer; END IF;
  IF p_settings ? 'must_win_after' THEN v_row.must_win_after := (p_settings->>'must_win_after')::integer; END IF;
  IF p_settings ? 'close_time' THEN
    IF (p_settings->>'close_time') !~ '^([01][0-9]|2[0-3]):[0-5][0-9]$' THEN
      RAISE EXCEPTION 'Close time must look like 20:00';
    END IF;
    v_row.close_time := (p_settings->>'close_time')::time;
  END IF;

  IF v_row.ticket_price IS NULL OR v_row.ticket_price NOT BETWEEN 1 AND 1000 THEN
    RAISE EXCEPTION 'Ticket price must be from 1 to 1000';
  END IF;
  IF v_row.house_percent IS NULL OR v_row.house_percent NOT BETWEEN 10 AND 30 THEN
    RAISE EXCEPTION 'House cut must be from 10 to 30 percent';
  END IF;
  IF v_row.second_percent IS NULL OR v_row.second_percent NOT BETWEEN 10 AND 40 THEN
    RAISE EXCEPTION 'Second prize must be from 10 to 40 percent';
  END IF;
  IF v_row.house_percent + v_row.second_percent > 70 THEN
    RAISE EXCEPTION 'House cut plus second prize can be at most 70 percent, so the jackpot gets at least 30';
  END IF;
  IF v_row.max_tickets IS NULL OR v_row.max_tickets NOT BETWEEN 1 AND 500 THEN
    RAISE EXCEPTION 'Tickets per player must be from 1 to 500';
  END IF;
  IF v_row.must_win_after IS NULL OR v_row.must_win_after NOT BETWEEN 5 AND 90 THEN
    RAISE EXCEPTION 'Must-win must be after 5 to 90 rollovers';
  END IF;

  UPDATE public.lottery_settings
  SET enabled = COALESCE(v_row.enabled, false),
      reminders = COALESCE(v_row.reminders, true),
      ticket_price = v_row.ticket_price,
      house_percent = v_row.house_percent,
      second_percent = v_row.second_percent,
      close_time = v_row.close_time,
      max_tickets = v_row.max_tickets,
      must_win_after = v_row.must_win_after,
      updated_at = now(), updated_by = v_uid
  WHERE id = 1;

  INSERT INTO public.admin_action_log (actor_id, action, game, metadata)
  VALUES (v_uid, 'set_lottery_settings', 'lottery', p_settings);

  PERFORM public.lottery_ensure_draw();
  RETURN (SELECT to_jsonb(s) - 'id' FROM public.lottery_settings s WHERE id = 1);
END;
$$;
REVOKE EXECUTE ON FUNCTION public.admin_set_lottery_settings(jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_set_lottery_settings(jsonb) TO authenticated;
