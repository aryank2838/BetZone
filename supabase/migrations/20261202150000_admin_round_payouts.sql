/*
# Payout summary for a posted Matka round

The admin "result posted" card showed "N winners · ₹X paid" only from the reply
to a manual post made in that same browser session. After an automatic post (or
a page reload) it fell back to the posted time.

admin_round_payouts(game, round_date) reads the payouts already made for that
round from point_ledger (reason 'winning_payout', written by settle_bets), so
the card can show them however the result was posted. "winners" counts winning
picks, the same way settle_bets counts them.

Open phase: single_open, patti_open. Close phase: single_close, patti_close, jodi.
*/

CREATE OR REPLACE FUNCTION public.admin_round_payouts(p_game text, p_round_date date)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_result jsonb;
BEGIN
  IF NOT public.is_current_user_admin() THEN RAISE EXCEPTION 'Admin only'; END IF;
  IF p_game IS NULL OR p_round_date IS NULL THEN
    RAISE EXCEPTION 'Game and round date are required';
  END IF;

  SELECT jsonb_build_object(
    'open', jsonb_build_object(
      'winners', COUNT(*) FILTER (WHERE metadata->>'bet_type' IN ('single_open', 'patti_open')),
      'total_paid', COALESCE(SUM(delta) FILTER (WHERE metadata->>'bet_type' IN ('single_open', 'patti_open')), 0)
    ),
    'close', jsonb_build_object(
      'winners', COUNT(*) FILTER (WHERE metadata->>'bet_type' IN ('single_close', 'patti_close', 'jodi')),
      'total_paid', COALESCE(SUM(delta) FILTER (WHERE metadata->>'bet_type' IN ('single_close', 'patti_close', 'jodi')), 0)
    )
  )
  INTO v_result
  FROM public.point_ledger
  WHERE reason = 'winning_payout'
    AND metadata->>'game' = p_game
    AND metadata->>'round_date' = p_round_date::text;

  RETURN v_result;
END;
$$;

REVOKE EXECUTE ON FUNCTION public.admin_round_payouts(text, date) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_round_payouts(text, date) TO authenticated;
