/*
# Daily Lottery: chosen admins may play

Admin accounts cannot buy lottery tickets, except the ones listed in
lottery_settings.admin_players. The owner allowed Elrio De Souza (staff admin).

Safe because staff cannot affect a draw: the numbers come from a seed made
when the draw opens, which no admin screen shows before the draw, and only the
owner can cancel a draw or change lottery settings.

buy_lottery_tickets() is unchanged apart from the admin check. It already reads
lottery_settings before the profile, so the check can use it.
*/

ALTER TABLE public.lottery_settings
  ADD COLUMN IF NOT EXISTS admin_players uuid[] NOT NULL DEFAULT '{}';

UPDATE public.lottery_settings
SET admin_players = ARRAY['ad987862-4a8e-40b4-9c59-4540987063a5'::uuid]
WHERE id = 1
  AND EXISTS (SELECT 1 FROM public.profiles WHERE id = 'ad987862-4a8e-40b4-9c59-4540987063a5');

CREATE OR REPLACE FUNCTION public.buy_lottery_tickets(p_draw_id uuid, p_tickets jsonb)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_uid uuid;
  v_settings public.lottery_settings%ROWTYPE;
  v_draw public.lottery_draws%ROWTYPE;
  v_count integer;
  v_ticket jsonb;
  v_numbers smallint[];
  v_list jsonb := '[]'::jsonb;
  v_points integer;
  v_wallet integer;
  v_banned boolean;
  v_is_admin boolean;
  v_terms_accepted_at timestamptz;
  v_limits public.user_limits%ROWTYPE;
  v_today_net_loss bigint;
  v_mine integer;
  v_cost integer;
  v_points_left integer;
  v_from_points integer;
  v_total_points integer := 0;
  v_i integer;
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Not authenticated'; END IF;
  v_uid := auth.uid();
  IF COALESCE(jsonb_typeof(p_tickets), 'null') <> 'array' THEN RAISE EXCEPTION 'Choose your numbers first.'; END IF;
  v_count := jsonb_array_length(p_tickets);
  IF v_count < 1 THEN RAISE EXCEPTION 'Choose your numbers first.'; END IF;
  IF v_count > 500 THEN RAISE EXCEPTION 'Too many tickets at once.'; END IF;

  -- Check every ticket before anything is charged.
  FOR v_ticket IN SELECT value FROM jsonb_array_elements(p_tickets) LOOP
    IF jsonb_typeof(v_ticket) <> 'array' OR jsonb_array_length(v_ticket) <> 3 THEN
      RAISE EXCEPTION 'Each ticket needs exactly 3 numbers.';
    END IF;
    IF EXISTS (SELECT 1 FROM jsonb_array_elements(v_ticket) x
               WHERE NOT CASE WHEN jsonb_typeof(x) = 'number' AND x::text ~ '^[0-9]{1,2}$'
                              THEN x::text::int BETWEEN 1 AND 30 ELSE false END) THEN
      RAISE EXCEPTION 'Numbers must be from 1 to 30.';
    END IF;
    SELECT array_agg(DISTINCT x::text::smallint ORDER BY x::text::smallint) INTO v_numbers
    FROM jsonb_array_elements(v_ticket) x;
    IF cardinality(v_numbers) <> 3 THEN RAISE EXCEPTION 'Pick 3 different numbers on each ticket.'; END IF;
    v_list := v_list || jsonb_build_array(to_jsonb(v_numbers));
  END LOOP;

  -- Lock order: draw, then profile (the draw uses the same order).
  SELECT * INTO v_draw FROM public.lottery_draws WHERE id = p_draw_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Draw not found'; END IF;
  SELECT * INTO v_settings FROM public.lottery_settings WHERE id = 1;
  IF NOT v_settings.enabled THEN RAISE EXCEPTION 'The lottery is turned off right now.'; END IF;
  IF v_draw.state <> 'open' OR clock_timestamp() >= v_draw.closes_at THEN
    RAISE EXCEPTION 'Ticket sales for this draw are closed.';
  END IF;
  v_cost := v_count * v_draw.ticket_price;

  PERFORM public.apply_pending_user_limits(v_uid);
  SELECT points, wallet, is_banned, is_admin, terms_accepted_at
  INTO v_points, v_wallet, v_banned, v_is_admin, v_terms_accepted_at
  FROM public.profiles WHERE id = v_uid FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Profile not found'; END IF;
  -- Admins cannot play, except the ones the owner allowed (lottery_settings.admin_players).
  IF COALESCE(v_is_admin, false) AND NOT (v_uid = ANY (v_settings.admin_players)) THEN
    RAISE EXCEPTION 'Admin accounts cannot place bets.';
  END IF;
  IF v_terms_accepted_at IS NULL THEN RAISE EXCEPTION 'Please accept the Terms and Privacy Policy first.'; END IF;
  IF COALESCE(v_banned, false) THEN RAISE EXCEPTION 'Your account is banned. Contact support.'; END IF;

  SELECT * INTO v_limits FROM public.user_limits WHERE user_id = v_uid;
  IF v_limits.cooldown_until > now() THEN
    RAISE EXCEPTION 'Betting is paused until % due to your cooldown.', v_limits.cooldown_until;
  END IF;
  IF v_limits.self_excluded_until > now() THEN
    RAISE EXCEPTION 'Betting is unavailable until your self-exclusion ends on %.', v_limits.self_excluded_until;
  END IF;
  IF v_limits.daily_loss_limit IS NOT NULL THEN
    -- Same rule and wording as submit_selection().
    SELECT COALESCE(SUM(-delta::bigint), 0)
    INTO v_today_net_loss
    FROM public.point_ledger
    WHERE user_id = v_uid
      AND reason IN ('selection_submit', 'winning_payout')
      AND created_at >= ((now() AT TIME ZONE 'Asia/Kolkata')::date::timestamp AT TIME ZONE 'Asia/Kolkata');
    IF v_today_net_loss + v_cost > v_limits.daily_loss_limit THEN
      RAISE EXCEPTION 'Daily loss limit reached. Limit: % points; today: % points.',
        v_limits.daily_loss_limit, v_today_net_loss;
    END IF;
  END IF;

  SELECT count(*) INTO v_mine FROM public.lottery_tickets WHERE draw_id = p_draw_id AND user_id = v_uid;
  IF v_mine + v_count > v_settings.max_tickets THEN
    RAISE EXCEPTION 'You can buy at most % tickets for one draw. You already have %.',
      v_settings.max_tickets, v_mine;
  END IF;

  IF v_points + v_wallet < v_cost THEN
    RAISE EXCEPTION 'Insufficient balance. You have % (play: %, wallet: %), this bet costs %.',
      v_points + v_wallet, v_points, v_wallet, v_cost;
  END IF;

  -- Play balance is spent first, ticket by ticket, so refunds go back exactly.
  v_points_left := v_points;
  FOR v_i IN 0 .. v_count - 1 LOOP
    v_from_points := LEAST(v_points_left, v_draw.ticket_price);
    v_points_left := v_points_left - v_from_points;
    v_total_points := v_total_points + v_from_points;
    INSERT INTO public.lottery_tickets (draw_id, user_id, numbers, price, from_points, from_wallet)
    VALUES (p_draw_id, v_uid,
      ARRAY(SELECT x::text::smallint FROM jsonb_array_elements(v_list->v_i) x),
      v_draw.ticket_price, v_from_points, v_draw.ticket_price - v_from_points);
  END LOOP;

  UPDATE public.profiles
  SET points = points - v_total_points, wallet = wallet - (v_cost - v_total_points)
  WHERE id = v_uid;
  UPDATE public.lottery_draws
  SET tickets_count = tickets_count + v_count, sales = sales + v_cost
  WHERE id = p_draw_id
  RETURNING * INTO v_draw;
  INSERT INTO public.point_ledger (user_id, delta, reason, metadata)
  VALUES (v_uid, -v_cost, 'selection_submit', jsonb_build_object(
    'game', 'lottery', 'draw_id', p_draw_id, 'tickets', v_count,
    'from_points', v_total_points, 'from_wallet', v_cost - v_total_points));

  RETURN jsonb_build_object(
    'tickets', v_count,
    'points', v_points - v_total_points,
    'wallet', v_wallet - (v_cost - v_total_points),
    'draw', public.lottery_draw_view(v_draw)
  );
END;
$$;
REVOKE EXECUTE ON FUNCTION public.buy_lottery_tickets(uuid, jsonb) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.buy_lottery_tickets(uuid, jsonb) TO authenticated;
