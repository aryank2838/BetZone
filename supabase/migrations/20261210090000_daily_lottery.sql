/*
# Daily Lottery (pool draw)

Players buy ₹10 tickets (price set by the owner) and pick 3 different numbers
from 1 to 30. One draw a day: sales close at close_time (IST, default 8:00 PM)
and the draw runs 5 minutes later, automatically.

Money (fixed on each draw when it opens, so a settings change never touches
a draw that is already selling):
  house_percent  of ticket sales: kept by the house (default 20)
  second_percent of ticket sales: second prize, shared by tickets matching 2
  the rest + rollover + house money added by the owner: jackpot, shared by
  tickets matching all 3
- No match-3 ticket: the jackpot rolls over to the next draw.
- No match-2 ticket: the second prize goes into the jackpot (rolls over).
- Must-win: after must_win_after rollovers in a row, the next draw is a
  must-win draw: if nobody matches 3, the jackpot is shared by the match-2
  tickets. (If nobody matches 2 either, it still rolls over.)
- Shares are rounded down per ticket; the few leftover rupees roll over to
  the next jackpot (they stay with the players, not the house).
- The house only pays out money that players put in, plus house money the
  owner chose to add, so a draw can never cost the house anything else.

Fair draw (commit and reveal):
- When a draw opens, a secret random seed is made and only its SHA-256
  (seed_hash) is shown. Nobody, admins included, can read the seed through
  the app until the draw is done.
- The numbers come only from the seed: for i = 0, 1, 2, ...
  h = sha256(seed || ':' || i); v = first 4 bytes of h as an unsigned
  big-endian number; skip v >= 4294967280 (keeps every number equally
  likely); number = v % 30 + 1; skip repeats; stop at 3 numbers.
- After the draw the seed is published, so anyone can check that the
  numbers were fixed before sales closed (the app checks it in the browser).

Timing:
- Sales of the next draw open right after the previous draw is done, and
  close at the next close_time that is at least 30 minutes away.
- lottery_tick() closes sales, runs due draws and opens the next draw. pg_cron
  calls it every minute; get_lottery() also calls it, so a missed cron run
  never delays a draw for long.

Ledger (same as Matka and sports, metadata game = 'lottery'):
  buying = 'selection_submit', prize = 'winning_payout', refund = 'bet_refund'.
  Daily loss limits, the profit report, the winners ticker, win pushes and the
  win celebration all work without changes.

Owner-only: settings, adding house money to the jackpot, cancelling a draw
(every ticket refunded to the balance it came from). Admins cannot buy tickets.
*/

-- ---------------------------------------------------------------------------
-- 1. Tables
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.lottery_settings (
  id integer PRIMARY KEY DEFAULT 1 CHECK (id = 1),
  enabled boolean NOT NULL DEFAULT false,
  ticket_price integer NOT NULL DEFAULT 10 CHECK (ticket_price BETWEEN 1 AND 1000),
  house_percent integer NOT NULL DEFAULT 20 CHECK (house_percent BETWEEN 10 AND 30),
  second_percent integer NOT NULL DEFAULT 30 CHECK (second_percent BETWEEN 10 AND 40),
  close_time time NOT NULL DEFAULT '20:00',
  max_tickets integer NOT NULL DEFAULT 50 CHECK (max_tickets BETWEEN 1 AND 500),
  must_win_after integer NOT NULL DEFAULT 30 CHECK (must_win_after BETWEEN 5 AND 90),
  -- Money waiting for the next draw's jackpot, and rollovers in a row.
  carry bigint NOT NULL DEFAULT 0 CHECK (carry >= 0),
  rollover_streak integer NOT NULL DEFAULT 0 CHECK (rollover_streak >= 0),
  updated_at timestamptz NOT NULL DEFAULT now(),
  updated_by uuid REFERENCES auth.users(id),
  CONSTRAINT lottery_settings_split CHECK (house_percent + second_percent <= 70)
);
INSERT INTO public.lottery_settings (id) VALUES (1) ON CONFLICT (id) DO NOTHING;

CREATE TABLE IF NOT EXISTS public.lottery_draws (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  draw_date date NOT NULL,
  opens_at timestamptz NOT NULL DEFAULT now(),
  closes_at timestamptz NOT NULL,
  draw_at timestamptz NOT NULL,
  state text NOT NULL DEFAULT 'open' CHECK (state IN ('open', 'closed', 'drawn', 'void')),
  pick_count smallint NOT NULL DEFAULT 3 CHECK (pick_count = 3),
  max_number smallint NOT NULL DEFAULT 30 CHECK (max_number = 30),
  ticket_price integer NOT NULL CHECK (ticket_price > 0),
  house_percent integer NOT NULL,
  second_percent integer NOT NULL,
  must_win boolean NOT NULL DEFAULT false,
  seed_hash text NOT NULL,
  seed text NOT NULL,
  carried_in bigint NOT NULL DEFAULT 0 CHECK (carried_in >= 0),
  house_added bigint NOT NULL DEFAULT 0 CHECK (house_added >= 0),
  tickets_count integer NOT NULL DEFAULT 0 CHECK (tickets_count >= 0),
  sales bigint NOT NULL DEFAULT 0 CHECK (sales >= 0),
  numbers smallint[],
  house_take bigint,
  jackpot_pool bigint,
  second_pool bigint,
  jackpot_winners integer,
  second_winners integer,
  jackpot_each bigint,
  second_each bigint,
  carried_out bigint,
  void_reason text,
  drawn_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS lottery_draws_one_per_day
  ON public.lottery_draws (draw_date) WHERE state <> 'void';
CREATE UNIQUE INDEX IF NOT EXISTS lottery_draws_one_live
  ON public.lottery_draws ((true)) WHERE state IN ('open', 'closed');
CREATE INDEX IF NOT EXISTS lottery_draws_recent_idx ON public.lottery_draws (draw_at DESC);

CREATE TABLE IF NOT EXISTS public.lottery_tickets (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  draw_id uuid NOT NULL REFERENCES public.lottery_draws(id) ON DELETE RESTRICT,
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE RESTRICT,
  numbers smallint[] NOT NULL CHECK (cardinality(numbers) = 3),
  price integer NOT NULL CHECK (price > 0),
  from_points integer NOT NULL CHECK (from_points >= 0),
  from_wallet integer NOT NULL CHECK (from_wallet >= 0),
  status text NOT NULL DEFAULT 'open'
    CHECK (status IN ('open', 'jackpot', 'second', 'lost', 'refunded')),
  matches smallint,
  payout bigint NOT NULL DEFAULT 0 CHECK (payout >= 0),
  created_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT lottery_tickets_split CHECK (from_points + from_wallet = price)
);
CREATE INDEX IF NOT EXISTS lottery_tickets_draw_idx ON public.lottery_tickets (draw_id, user_id);
CREATE INDEX IF NOT EXISTS lottery_tickets_user_idx ON public.lottery_tickets (user_id, created_at DESC);

ALTER TABLE public.lottery_settings ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.lottery_draws ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.lottery_tickets ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.lottery_settings, public.lottery_draws, public.lottery_tickets
  FROM PUBLIC, anon, authenticated;

-- Owner actions in the staff activity log.
ALTER TABLE public.admin_action_log DROP CONSTRAINT IF EXISTS admin_action_log_action_check;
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
    'set_deposit_upis',
    'set_lottery_settings', 'lottery_add_jackpot', 'void_lottery_draw'
  ));

-- ---------------------------------------------------------------------------
-- 2. Helpers (internal)
-- ---------------------------------------------------------------------------
-- The draw's numbers, from its seed only (see the header for the method).
CREATE OR REPLACE FUNCTION public.lottery_numbers_from_seed(p_seed text, p_count integer, p_max integer)
RETURNS smallint[]
LANGUAGE plpgsql
IMMUTABLE
SET search_path = public, pg_temp
AS $$
DECLARE
  v_numbers smallint[] := '{}';
  v_i integer := 0;
  v_value bigint;
  v_limit bigint := (4294967296 / p_max) * p_max;
  v_n smallint;
BEGIN
  WHILE cardinality(v_numbers) < p_count LOOP
    IF v_i > 10000 THEN RAISE EXCEPTION 'Could not draw numbers'; END IF;
    v_value := ('x' || substr(encode(sha256(convert_to(p_seed || ':' || v_i, 'UTF8')), 'hex'), 1, 8))::bit(32)::bigint;
    v_i := v_i + 1;
    IF v_value < 0 THEN v_value := v_value + 4294967296; END IF;
    CONTINUE WHEN v_value >= v_limit;
    v_n := (v_value % p_max + 1)::smallint;
    CONTINUE WHEN v_n = ANY (v_numbers);
    v_numbers := v_numbers || v_n;
  END LOOP;
  RETURN v_numbers;
END;
$$;
REVOKE EXECUTE ON FUNCTION public.lottery_numbers_from_seed(text, integer, integer) FROM PUBLIC, anon, authenticated;

-- When sales close for a draw opened at p_from: the next close_time (IST) at
-- least 30 minutes away.
CREATE OR REPLACE FUNCTION public.lottery_next_close(p_close time, p_from timestamptz)
RETURNS timestamptz
LANGUAGE sql
STABLE
SET search_path = public, pg_temp
AS $$
  SELECT CASE
    WHEN (((p_from AT TIME ZONE 'Asia/Kolkata')::date + p_close) AT TIME ZONE 'Asia/Kolkata') >= p_from + interval '30 minutes'
      THEN (((p_from AT TIME ZONE 'Asia/Kolkata')::date + p_close) AT TIME ZONE 'Asia/Kolkata')
    ELSE ((((p_from AT TIME ZONE 'Asia/Kolkata')::date + 1) + p_close) AT TIME ZONE 'Asia/Kolkata')
  END;
$$;
REVOKE EXECUTE ON FUNCTION public.lottery_next_close(time, timestamptz) FROM PUBLIC, anon, authenticated;

-- Opens the next draw when the lottery is on and none is selling or waiting.
CREATE OR REPLACE FUNCTION public.lottery_ensure_draw()
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_settings public.lottery_settings%ROWTYPE;
  v_id uuid;
  v_closes timestamptz;
  v_seed text;
BEGIN
  SELECT id INTO v_id FROM public.lottery_draws WHERE state IN ('open', 'closed') LIMIT 1;
  IF v_id IS NOT NULL THEN RETURN v_id; END IF;

  SELECT * INTO v_settings FROM public.lottery_settings WHERE id = 1 FOR UPDATE;
  IF NOT v_settings.enabled THEN RETURN NULL; END IF;
  -- Someone else may have opened it while we waited for the lock.
  SELECT id INTO v_id FROM public.lottery_draws WHERE state IN ('open', 'closed') LIMIT 1;
  IF v_id IS NOT NULL THEN RETURN v_id; END IF;

  v_closes := public.lottery_next_close(v_settings.close_time, now());
  -- gen_random_uuid() uses a cryptographically secure generator: 244 random bits.
  v_seed := replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', '');

  INSERT INTO public.lottery_draws (
    draw_date, closes_at, draw_at, ticket_price, house_percent, second_percent,
    must_win, seed_hash, seed, carried_in
  ) VALUES (
    (v_closes AT TIME ZONE 'Asia/Kolkata')::date, v_closes, v_closes + interval '5 minutes',
    v_settings.ticket_price, v_settings.house_percent, v_settings.second_percent,
    v_settings.rollover_streak >= v_settings.must_win_after,
    encode(sha256(convert_to(v_seed, 'UTF8')), 'hex'), v_seed, v_settings.carry
  )
  ON CONFLICT DO NOTHING
  RETURNING id INTO v_id;

  IF v_id IS NOT NULL THEN
    UPDATE public.lottery_settings SET carry = 0 WHERE id = 1;
  END IF;
  RETURN v_id;
END;
$$;
REVOKE EXECUTE ON FUNCTION public.lottery_ensure_draw() FROM PUBLIC, anon, authenticated;

-- Runs one draw and pays the winners. Lock order: draw, profiles, settings.
CREATE OR REPLACE FUNCTION public.lottery_settle_internal(p_draw_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_draw public.lottery_draws%ROWTYPE;
  v_numbers smallint[];
  v_sales bigint;
  v_house bigint;
  v_second bigint;
  v_jackpot bigint;
  v_j integer;
  v_s integer;
  v_j_each bigint := 0;
  v_s_each bigint := 0;
  v_carry_out bigint := 0;
  v_jackpot_to_second boolean := false;
  v_ticket public.lottery_tickets%ROWTYPE;
  v_pay bigint;
BEGIN
  SELECT * INTO v_draw FROM public.lottery_draws WHERE id = p_draw_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Draw not found'; END IF;
  IF v_draw.state IN ('drawn', 'void') THEN
    RETURN jsonb_build_object('draw_id', p_draw_id, 'state', v_draw.state, 'already', true);
  END IF;
  IF now() < v_draw.closes_at THEN RAISE EXCEPTION 'Sales are still open for this draw'; END IF;

  v_numbers := public.lottery_numbers_from_seed(v_draw.seed, v_draw.pick_count, v_draw.max_number);

  UPDATE public.lottery_tickets t
  SET matches = (SELECT count(*) FROM unnest(t.numbers) n WHERE n = ANY (v_numbers))
  WHERE t.draw_id = p_draw_id AND t.status = 'open';

  SELECT COALESCE(SUM(price), 0),
         count(*) FILTER (WHERE matches = 3),
         count(*) FILTER (WHERE matches = 2)
  INTO v_sales, v_j, v_s
  FROM public.lottery_tickets WHERE draw_id = p_draw_id AND status = 'open';

  v_house := v_sales * v_draw.house_percent / 100;
  v_second := v_sales * v_draw.second_percent / 100;
  v_jackpot := v_sales - v_house - v_second + v_draw.carried_in + v_draw.house_added;

  IF v_j > 0 THEN
    v_j_each := v_jackpot / v_j;
    v_carry_out := v_carry_out + (v_jackpot - v_j_each * v_j);
  ELSIF v_draw.must_win AND v_s > 0 THEN
    v_second := v_second + v_jackpot;
    v_jackpot_to_second := true;
  ELSE
    v_carry_out := v_carry_out + v_jackpot;
  END IF;

  IF v_s > 0 THEN
    v_s_each := v_second / v_s;
    v_carry_out := v_carry_out + (v_second - v_s_each * v_s);
  ELSE
    v_carry_out := v_carry_out + v_second;
  END IF;

  FOR v_ticket IN
    SELECT * FROM public.lottery_tickets
    WHERE draw_id = p_draw_id AND status = 'open'
    ORDER BY user_id, id
  LOOP
    v_pay := CASE WHEN v_ticket.matches = 3 THEN v_j_each
                  WHEN v_ticket.matches = 2 THEN v_s_each
                  ELSE 0 END;
    IF v_pay > 0 THEN
      UPDATE public.profiles SET wallet = wallet + v_pay WHERE id = v_ticket.user_id;
      INSERT INTO public.point_ledger (user_id, delta, reason, metadata)
      VALUES (v_ticket.user_id, v_pay, 'winning_payout', jsonb_build_object(
        'game', 'lottery', 'draw_id', p_draw_id, 'ticket_id', v_ticket.id,
        'numbers', to_jsonb(v_ticket.numbers), 'matches', v_ticket.matches,
        'prize', CASE WHEN v_ticket.matches = 3 THEN 'jackpot' ELSE 'second' END));
    END IF;
    UPDATE public.lottery_tickets
    SET status = CASE WHEN v_ticket.matches = 3 AND v_pay > 0 THEN 'jackpot'
                      WHEN v_ticket.matches = 2 AND v_pay > 0 THEN 'second'
                      ELSE 'lost' END,
        payout = v_pay
    WHERE id = v_ticket.id;
  END LOOP;

  UPDATE public.lottery_draws
  SET state = 'drawn', numbers = v_numbers, sales = v_sales, house_take = v_house,
      jackpot_pool = CASE WHEN v_jackpot_to_second THEN 0 ELSE v_jackpot END,
      second_pool = v_second,
      jackpot_winners = v_j, second_winners = v_s,
      jackpot_each = v_j_each, second_each = v_s_each,
      carried_out = v_carry_out, drawn_at = now()
  WHERE id = p_draw_id;

  -- A draw nobody played does not count towards must-win.
  UPDATE public.lottery_settings
  SET carry = carry + v_carry_out,
      rollover_streak = CASE
        WHEN v_j > 0 OR v_jackpot_to_second THEN 0
        WHEN v_sales = 0 THEN rollover_streak
        ELSE rollover_streak + 1 END
  WHERE id = 1;

  RETURN jsonb_build_object('draw_id', p_draw_id, 'state', 'drawn',
    'numbers', to_jsonb(v_numbers), 'jackpot_winners', v_j, 'second_winners', v_s,
    'house_take', v_house, 'carried_out', v_carry_out);
END;
$$;
REVOKE EXECUTE ON FUNCTION public.lottery_settle_internal(uuid) FROM PUBLIC, anon, authenticated;

-- Closes sales, runs due draws, opens the next draw. Safe to call any time.
CREATE OR REPLACE FUNCTION public.lottery_tick()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_id uuid;
  v_done jsonb := '[]'::jsonb;
BEGIN
  UPDATE public.lottery_draws SET state = 'closed'
  WHERE state = 'open' AND closes_at <= now();

  FOR v_id IN
    SELECT id FROM public.lottery_draws WHERE state = 'closed' AND draw_at <= now() ORDER BY draw_at
  LOOP
    v_done := v_done || public.lottery_settle_internal(v_id);
  END LOOP;

  RETURN jsonb_build_object('settled', v_done, 'live_draw', public.lottery_ensure_draw());
END;
$$;
REVOKE EXECUTE ON FUNCTION public.lottery_tick() FROM PUBLIC, anon, authenticated;

-- Jackpot and second prize as they stand now (final once sales close).
CREATE OR REPLACE FUNCTION public.lottery_draw_view(p_draw public.lottery_draws)
RETURNS jsonb
LANGUAGE sql
STABLE
SET search_path = public, pg_temp
AS $$
  SELECT jsonb_build_object(
    'id', p_draw.id,
    'draw_date', p_draw.draw_date,
    'state', CASE WHEN p_draw.state = 'open' AND p_draw.closes_at <= now() THEN 'closed' ELSE p_draw.state END,
    'closes_at', p_draw.closes_at,
    'draw_at', p_draw.draw_at,
    'pick_count', p_draw.pick_count,
    'max_number', p_draw.max_number,
    'ticket_price', p_draw.ticket_price,
    'must_win', p_draw.must_win,
    'seed_hash', p_draw.seed_hash,
    'seed', CASE WHEN p_draw.state = 'drawn' THEN p_draw.seed END,
    'tickets_count', p_draw.tickets_count,
    'players', (SELECT count(DISTINCT t.user_id) FROM public.lottery_tickets t WHERE t.draw_id = p_draw.id),
    'jackpot', CASE WHEN p_draw.state = 'drawn' THEN p_draw.jackpot_pool
      ELSE p_draw.sales - p_draw.sales * p_draw.house_percent / 100 - p_draw.sales * p_draw.second_percent / 100
           + p_draw.carried_in + p_draw.house_added END,
    'second_prize', CASE WHEN p_draw.state = 'drawn' THEN p_draw.second_pool
      ELSE p_draw.sales * p_draw.second_percent / 100 END,
    'numbers', to_jsonb(p_draw.numbers),
    'jackpot_winners', p_draw.jackpot_winners,
    'second_winners', p_draw.second_winners,
    'jackpot_each', p_draw.jackpot_each,
    'second_each', p_draw.second_each,
    'carried_out', p_draw.carried_out,
    'void_reason', p_draw.void_reason,
    'drawn_at', p_draw.drawn_at
  );
$$;
REVOKE EXECUTE ON FUNCTION public.lottery_draw_view(public.lottery_draws) FROM PUBLIC, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 3. Player functions
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.get_lottery()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_uid uuid;
  v_settings public.lottery_settings%ROWTYPE;
  v_current public.lottery_draws%ROWTYPE;
  v_current_json jsonb;
  v_recent jsonb;
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Not authenticated'; END IF;
  v_uid := auth.uid();
  PERFORM public.lottery_tick();

  SELECT * INTO v_settings FROM public.lottery_settings WHERE id = 1;
  SELECT * INTO v_current FROM public.lottery_draws WHERE state IN ('open', 'closed') LIMIT 1;
  IF FOUND THEN
    v_current_json := public.lottery_draw_view(v_current) || jsonb_build_object(
      'my_tickets', COALESCE((
        SELECT jsonb_agg(jsonb_build_object('id', t.id, 'numbers', to_jsonb(t.numbers)) ORDER BY t.created_at, t.id)
        FROM public.lottery_tickets t WHERE t.draw_id = v_current.id AND t.user_id = v_uid), '[]'::jsonb));
  END IF;

  SELECT COALESCE(jsonb_agg(row_data ORDER BY draw_at DESC), '[]'::jsonb) INTO v_recent
  FROM (
    SELECT d.draw_at, public.lottery_draw_view(d) || jsonb_build_object(
      'my_tickets', COALESCE((
        SELECT jsonb_agg(jsonb_build_object(
          'id', t.id, 'numbers', to_jsonb(t.numbers), 'matches', t.matches,
          'status', t.status, 'payout', t.payout) ORDER BY t.payout DESC, t.created_at)
        FROM public.lottery_tickets t WHERE t.draw_id = d.id AND t.user_id = v_uid), '[]'::jsonb)
    ) AS row_data
    FROM public.lottery_draws d
    WHERE d.state IN ('drawn', 'void')
    ORDER BY d.draw_at DESC
    LIMIT 10
  ) r;

  RETURN jsonb_build_object(
    'enabled', v_settings.enabled,
    'max_tickets', v_settings.max_tickets,
    'must_win_after', v_settings.must_win_after,
    'rollover_streak', v_settings.rollover_streak,
    'server_now', now(),
    'current', v_current_json,
    'recent', v_recent
  );
END;
$$;
REVOKE EXECUTE ON FUNCTION public.get_lottery() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_lottery() TO authenticated;

-- p_tickets: a list of tickets, each a list of 3 different numbers from 1 to 30.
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
  IF COALESCE(v_is_admin, false) THEN RAISE EXCEPTION 'Admin accounts cannot place bets.'; END IF;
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

-- ---------------------------------------------------------------------------
-- 4. Admin functions
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.admin_get_lottery()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_settings jsonb;
  v_current jsonb;
  v_history jsonb;
  v_totals jsonb;
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Not authenticated'; END IF;
  IF NOT public.is_current_user_admin() THEN RAISE EXCEPTION 'Admin only'; END IF;
  PERFORM public.lottery_tick();

  SELECT to_jsonb(s) - 'id' INTO v_settings FROM public.lottery_settings s WHERE id = 1;

  SELECT public.lottery_draw_view(d) || jsonb_build_object(
      'sales', d.sales, 'carried_in', d.carried_in, 'house_added', d.house_added,
      'house_percent', d.house_percent, 'second_percent', d.second_percent,
      'house_take_so_far', d.sales * d.house_percent / 100)
  INTO v_current
  FROM public.lottery_draws d WHERE d.state IN ('open', 'closed') LIMIT 1;

  SELECT COALESCE(jsonb_agg(row_data ORDER BY draw_at DESC), '[]'::jsonb) INTO v_history
  FROM (
    SELECT d.draw_at, public.lottery_draw_view(d) || jsonb_build_object(
      'sales', d.sales, 'carried_in', d.carried_in, 'house_added', d.house_added,
      'house_take', d.house_take,
      'paid_out', COALESCE((SELECT SUM(t.payout) FROM public.lottery_tickets t
                            WHERE t.draw_id = d.id AND t.status IN ('jackpot', 'second')), 0)
    ) AS row_data
    FROM public.lottery_draws d
    WHERE d.state IN ('drawn', 'void')
    ORDER BY d.draw_at DESC
    LIMIT 60
  ) r;

  SELECT jsonb_build_object(
    'draws', count(*),
    'sales', COALESCE(SUM(sales), 0),
    'house_take', COALESCE(SUM(house_take), 0),
    'house_added', COALESCE(SUM(house_added), 0)
  ) INTO v_totals
  FROM public.lottery_draws WHERE state = 'drawn';

  RETURN jsonb_build_object('settings', v_settings, 'current', v_current,
    'history', v_history, 'totals', v_totals, 'server_now', now());
END;
$$;
REVOKE EXECUTE ON FUNCTION public.admin_get_lottery() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_get_lottery() TO authenticated;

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

-- House money on top of the jackpot of the draw now selling.
CREATE OR REPLACE FUNCTION public.admin_lottery_add_jackpot(p_amount integer)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_draw public.lottery_draws%ROWTYPE;
BEGIN
  PERFORM public.require_owner();
  IF p_amount IS NULL OR p_amount NOT BETWEEN 1 AND 100000 THEN
    RAISE EXCEPTION 'Amount must be from 1 to 100000';
  END IF;
  SELECT * INTO v_draw FROM public.lottery_draws
  WHERE state = 'open' AND closes_at > now() LIMIT 1 FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'No draw is selling tickets right now.'; END IF;

  UPDATE public.lottery_draws SET house_added = house_added + p_amount
  WHERE id = v_draw.id RETURNING * INTO v_draw;
  INSERT INTO public.admin_action_log (actor_id, action, game, round_date, amount, metadata)
  VALUES (auth.uid(), 'lottery_add_jackpot', 'lottery', v_draw.draw_date, p_amount,
    jsonb_build_object('draw_id', v_draw.id));
  RETURN public.lottery_draw_view(v_draw);
END;
$$;
REVOKE EXECUTE ON FUNCTION public.admin_lottery_add_jackpot(integer) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_lottery_add_jackpot(integer) TO authenticated;

-- Cancels a draw that has not been drawn: every ticket is refunded and the
-- rollover and house money wait for the next draw.
CREATE OR REPLACE FUNCTION public.admin_void_lottery_draw(p_draw_id uuid, p_reason text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_draw public.lottery_draws%ROWTYPE;
  v_ticket public.lottery_tickets%ROWTYPE;
  v_refunded integer := 0;
  v_reason text := NULLIF(btrim(COALESCE(p_reason, '')), '');
BEGIN
  PERFORM public.require_owner();
  IF v_reason IS NULL THEN RAISE EXCEPTION 'Give a reason'; END IF;
  SELECT * INTO v_draw FROM public.lottery_draws WHERE id = p_draw_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Draw not found'; END IF;
  IF v_draw.state NOT IN ('open', 'closed') THEN RAISE EXCEPTION 'This draw is already finished.'; END IF;

  FOR v_ticket IN
    SELECT * FROM public.lottery_tickets WHERE draw_id = p_draw_id AND status = 'open' ORDER BY user_id, id
  LOOP
    UPDATE public.profiles
    SET points = points + v_ticket.from_points, wallet = wallet + v_ticket.from_wallet
    WHERE id = v_ticket.user_id;
    INSERT INTO public.point_ledger (user_id, delta, reason, metadata)
    VALUES (v_ticket.user_id, v_ticket.price, 'bet_refund', jsonb_build_object(
      'game', 'lottery', 'draw_id', p_draw_id, 'ticket_id', v_ticket.id,
      'to_points', v_ticket.from_points, 'to_wallet', v_ticket.from_wallet, 'reason', v_reason));
    UPDATE public.lottery_tickets SET status = 'refunded', payout = v_ticket.price WHERE id = v_ticket.id;
    v_refunded := v_refunded + 1;
  END LOOP;

  UPDATE public.lottery_draws
  SET state = 'void', void_reason = v_reason, carried_out = carried_in + house_added, drawn_at = now()
  WHERE id = p_draw_id;
  UPDATE public.lottery_settings SET carry = carry + v_draw.carried_in + v_draw.house_added WHERE id = 1;

  INSERT INTO public.admin_action_log (actor_id, action, game, round_date, metadata)
  VALUES (auth.uid(), 'void_lottery_draw', 'lottery', v_draw.draw_date,
    jsonb_build_object('draw_id', p_draw_id, 'reason', v_reason, 'refunded', v_refunded));
  RETURN jsonb_build_object('draw_id', p_draw_id, 'state', 'void', 'refunded', v_refunded);
END;
$$;
REVOKE EXECUTE ON FUNCTION public.admin_void_lottery_draw(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_void_lottery_draw(uuid, text) TO authenticated;

-- ---------------------------------------------------------------------------
-- 5. Cron: every minute (does nothing when nothing is due)
-- ---------------------------------------------------------------------------
DO $cron$
BEGIN
  IF EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'lottery-draw') THEN
    PERFORM cron.unschedule('lottery-draw');
  END IF;
  PERFORM cron.schedule('lottery-draw', '* * * * *', 'SELECT public.lottery_tick();');
END;
$cron$;
