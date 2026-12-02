/*
# Let the automatic Matka job pay out results

The automatic job (auto_results_tick, run by the matka-results Edge Function
with the service role) posts results through internal_post_open_result /
internal_post_close_result. Every function in the payout chain below started
with "IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Not authenticated'", and the
service role has no user, so every automatic post failed with
"Not authenticated" (state = error on auto_result_rounds).

That check is not what protects these functions: none of them can be called by
anon or authenticated users (EXECUTE is held only by postgres and
service_role), and the admin entry points (admin_post_open_result /
admin_post_close_result) still check that the caller is a signed-in admin.

This migration recreates the six functions exactly as they are in production,
minus that one check, and re-applies the EXECUTE restrictions.
*/

CREATE OR REPLACE FUNCTION public.settlement_lock_key()
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  -- SETTLEMENT_LOCK_KEY: one advisory key shared by every payout run, so two
  -- settlements never update winners' profiles at the same time.
  c_settlement_lock_key constant bigint := 724102000003;
BEGIN
  RETURN c_settlement_lock_key;
END;
$function$;

CREATE OR REPLACE FUNCTION public.round_lock_key(p_game text, p_round_date date)
 RETURNS bigint
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
BEGIN
  IF p_game IS NULL OR p_round_date IS NULL THEN
    RAISE EXCEPTION 'Game and round date are required for the round lock';
  END IF;

  RETURN hashtextextended(p_game || ':' || p_round_date::text, 0);
END;
$function$;

CREATE OR REPLACE FUNCTION public.bet_multiplier(p_bet_type text)
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
BEGIN
  RETURN CASE p_bet_type
    WHEN 'single_open' THEN 9
    WHEN 'single_close' THEN 9
    WHEN 'jodi' THEN 90
    WHEN 'patti_open' THEN 120
    WHEN 'patti_close' THEN 120
    ELSE NULL
  END;
END;
$function$;

CREATE OR REPLACE FUNCTION public.settle_bets(p_game text, p_round date, p_bet_type text, p_winning text, p_multiplier integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_rec record;
  v_item jsonb;
  v_bet integer;
  v_payout integer;
  v_winners integer := 0;
  v_paid integer := 0;
BEGIN
  -- R6: the multiplier always comes from bet_multiplier(); a caller passing a
  -- different value is a bug, not a pricing decision.
  IF p_multiplier IS DISTINCT FROM public.bet_multiplier(p_bet_type) THEN
    RAISE EXCEPTION 'Multiplier % does not match bet_multiplier(%) = %',
      p_multiplier, p_bet_type, public.bet_multiplier(p_bet_type);
  END IF;

  -- ORDER BY user_id: profiles are always locked in the same order.
  FOR v_rec IN
    SELECT user_id, selections
    FROM public.selections
    WHERE game = p_game
      AND bet_type = p_bet_type
      AND round_date = p_round
    ORDER BY user_id
  LOOP
    FOR v_item IN SELECT * FROM jsonb_array_elements(v_rec.selections) LOOP
      IF v_item->>'number' = p_winning THEN
        v_bet := (v_item->>'points')::int;
        v_payout := v_bet * p_multiplier;
        UPDATE public.profiles
        SET wallet = wallet + v_payout
        WHERE id = v_rec.user_id;
        INSERT INTO public.point_ledger (user_id, delta, reason, metadata)
        VALUES (
          v_rec.user_id,
          v_payout,
          'winning_payout',
          jsonb_build_object(
            'game', p_game,
            'bet_type', p_bet_type,
            'number', p_winning,
            'bet', v_bet,
            'multiplier', p_multiplier,
            'round_date', p_round
          )
        );
        v_winners := v_winners + 1;
        v_paid := v_paid + v_payout;
      END IF;
    END LOOP;
  END LOOP;

  RETURN jsonb_build_object('winners', v_winners, 'paid', v_paid);
END;
$function$;

CREATE OR REPLACE FUNCTION public.process_open_payouts(p_game text, p_round_date date)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_digit text;
  v_patti text;
  v_done timestamptz;
  v_a jsonb;
  v_b jsonb;
BEGIN
  PERFORM pg_advisory_xact_lock(public.settlement_lock_key());
  PERFORM pg_advisory_xact_lock(
    public.round_lock_key(p_game, p_round_date)
  );

  SELECT open_digit, open_patti, open_processed_at
  INTO v_digit, v_patti, v_done
  FROM public.winning_results
  WHERE game = p_game AND round_date = p_round_date
  FOR UPDATE;

  IF v_digit IS NULL OR v_patti IS NULL THEN
    RAISE EXCEPTION 'No open result posted for this round';
  END IF;
  IF v_done IS NOT NULL THEN
    RAISE EXCEPTION 'Open result for this round was already paid';
  END IF;

  v_a := public.settle_bets(
    p_game, p_round_date, 'single_open', v_digit, public.bet_multiplier('single_open')
  );
  v_b := public.settle_bets(
    p_game, p_round_date, 'patti_open', v_patti || '-' || v_digit,
    public.bet_multiplier('patti_open')
  );

  UPDATE public.winning_results
  SET open_processed_at = now()
  WHERE game = p_game AND round_date = p_round_date;

  RETURN jsonb_build_object(
    'status', 'processed',
    'phase', 'open',
    'winners', (v_a->>'winners')::int + (v_b->>'winners')::int,
    'total_paid', (v_a->>'paid')::int + (v_b->>'paid')::int
  );
END;
$function$;

CREATE OR REPLACE FUNCTION public.process_close_payouts(p_game text, p_round_date date)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_open_digit text;
  v_open_done timestamptz;
  v_digit text;
  v_patti text;
  v_done timestamptz;
  v_a jsonb;
  v_b jsonb;
  v_c jsonb;
BEGIN
  PERFORM pg_advisory_xact_lock(public.settlement_lock_key());
  PERFORM pg_advisory_xact_lock(
    public.round_lock_key(p_game, p_round_date)
  );

  SELECT open_digit, open_processed_at, close_digit, close_patti, close_processed_at
  INTO v_open_digit, v_open_done, v_digit, v_patti, v_done
  FROM public.winning_results
  WHERE game = p_game AND round_date = p_round_date
  FOR UPDATE;

  IF v_open_digit IS NULL OR v_open_done IS NULL THEN
    RAISE EXCEPTION 'Post the open result first';
  END IF;
  IF v_digit IS NULL OR v_patti IS NULL THEN
    RAISE EXCEPTION 'No close result posted for this round';
  END IF;
  IF v_done IS NOT NULL THEN
    RAISE EXCEPTION 'Close result for this round was already paid';
  END IF;

  v_a := public.settle_bets(
    p_game, p_round_date, 'single_close', v_digit, public.bet_multiplier('single_close')
  );
  v_b := public.settle_bets(
    p_game, p_round_date, 'patti_close', v_patti || '-' || v_digit,
    public.bet_multiplier('patti_close')
  );
  v_c := public.settle_bets(
    p_game, p_round_date, 'jodi', v_open_digit || v_digit, public.bet_multiplier('jodi')
  );

  UPDATE public.winning_results
  SET close_processed_at = now()
  WHERE game = p_game AND round_date = p_round_date;

  RETURN jsonb_build_object(
    'status', 'processed',
    'phase', 'close',
    'winners',
      (v_a->>'winners')::int + (v_b->>'winners')::int + (v_c->>'winners')::int,
    'total_paid',
      (v_a->>'paid')::int + (v_b->>'paid')::int + (v_c->>'paid')::int
  );
END;
$function$;

REVOKE EXECUTE ON FUNCTION public.settlement_lock_key() FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.round_lock_key(text, date) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.bet_multiplier(text) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.settle_bets(text, date, text, text, integer) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.process_open_payouts(text, date) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.process_close_payouts(text, date) FROM PUBLIC, anon, authenticated;
