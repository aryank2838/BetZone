/*
# Automatic Matka results

The matka-results Edge Function reads two public result websites
(dpbossss.com and sattamatkajodi.com) every 2 minutes around each result time
and hands what they show to auto_results_tick(). The database posts the result
through the same code as the admin's Post button, so payouts work exactly as
before.

Neither site dates its results, and before a market declares each site still
shows the previous result. So a result is posted only when ALL of these hold:
  - both sites were read successfully on this run;
  - both show the same value, and it is valid (a real patti whose digit
    matches; for close, the open part must equal today's posted open);
  - on each site the value differs from what that site showed before the
    result time (the "before" value, recorded in the 45 minutes before), so a
    value left over from yesterday is never posted;
  - each site has shown that value for at least 90 seconds (2 runs), so a
    value a site corrects straight away is not posted;
  - betting for that phase has closed.
If the two sites show different new values, nothing is posted and the admin
gets a push at once. If the result is still not posted 20 minutes after its
time (site down, no "before" value, ...), the admin gets a push and posts it
by hand as before. Every automatic post also sends the admin a push.

The admin turns this on or off with the 'auto_results' setting (unset = on),
shown on the Results tab together with what each site shows.

1. admin_action_log.actor_id may be NULL: NULL means posted automatically.
2. internal_post_open_result / internal_post_close_result hold the posting
   code; admin_post_open_result / admin_post_close_result check the admin and
   call them (no behaviour change for the admin).
3. auto_result_markets: each game's name on each site.
4. auto_result_rounds: per game, round and phase, what each site showed.
   auto_result_sources: when each site was last read, and the last error.
5. auto_result_windows(), auto_results_plan(), auto_results_tick(),
   auto_results_due(), admin_auto_results_status().
6. Push kinds admin_result_auto and admin_result_check.
7. Cron job 'matka-results' every 2 minutes, only while a result is due. It
   reuses the sports-sync Vault secrets: the URL is sports_sync_url with
   'sports-sync' replaced by 'matka-results'.
*/

-- ---------------------------------------------------------------------------
-- 1. Automatic actions have no actor
-- ---------------------------------------------------------------------------
ALTER TABLE public.admin_action_log ALTER COLUMN actor_id DROP NOT NULL;

-- ---------------------------------------------------------------------------
-- 2. Posting code shared by the admin and the automatic job
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.internal_post_open_result(
  p_game text,
  p_round_date date,
  p_patti text,
  p_digit text,
  p_actor uuid,
  p_extra jsonb DEFAULT '{}'::jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_sched public.game_schedule%ROWTYPE;
  v_done timestamptz;
  v_payout jsonb;
BEGIN
  IF p_round_date IS NULL THEN
    RAISE EXCEPTION 'Round date is required';
  END IF;

  SELECT * INTO v_sched
  FROM public.game_schedule
  WHERE game = p_game;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Invalid game';
  END IF;
  IF NOT public.is_valid_patti(p_patti) THEN
    RAISE EXCEPTION 'Invalid patti';
  END IF;
  IF p_digit IS NULL OR p_digit !~ '^[0-9]$'
     OR public.patti_digit(p_patti)::text <> p_digit THEN
    RAISE EXCEPTION 'Digit must match the patti';
  END IF;
  IF now() < (
    (p_round_date + v_sched.open_bets_close)::timestamp AT TIME ZONE 'Asia/Kolkata'
  ) THEN
    RAISE EXCEPTION 'Open betting for this round has not closed yet';
  END IF;

  INSERT INTO public.winning_results (game, round_date)
  VALUES (p_game, p_round_date)
  ON CONFLICT (game, round_date) DO NOTHING;

  SELECT open_processed_at INTO v_done
  FROM public.winning_results
  WHERE game = p_game AND round_date = p_round_date
  FOR UPDATE;
  IF v_done IS NOT NULL THEN
    RAISE EXCEPTION 'Open result for this round was already posted and paid';
  END IF;

  UPDATE public.winning_results
  SET open_patti = p_patti,
      open_digit = p_digit,
      open_posted_at = now()
  WHERE game = p_game AND round_date = p_round_date;

  v_payout := public.process_open_payouts(p_game, p_round_date);

  INSERT INTO public.admin_action_log (
    actor_id, action, game, round_date, metadata
  )
  VALUES (
    p_actor,
    'post_open_result',
    p_game,
    p_round_date,
    jsonb_build_object('patti', p_patti, 'digit', p_digit, 'payout', v_payout)
      || COALESCE(p_extra, '{}'::jsonb)
  );

  RETURN v_payout;
END;
$$;
REVOKE EXECUTE ON FUNCTION public.internal_post_open_result(text, date, text, text, uuid, jsonb)
  FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.internal_post_close_result(
  p_game text,
  p_round_date date,
  p_patti text,
  p_digit text,
  p_actor uuid,
  p_extra jsonb DEFAULT '{}'::jsonb
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_sched public.game_schedule%ROWTYPE;
  v_open_done timestamptz;
  v_done timestamptz;
  v_payout jsonb;
BEGIN
  IF p_round_date IS NULL THEN
    RAISE EXCEPTION 'Round date is required';
  END IF;

  SELECT * INTO v_sched
  FROM public.game_schedule
  WHERE game = p_game;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Invalid game';
  END IF;
  IF NOT public.is_valid_patti(p_patti) THEN
    RAISE EXCEPTION 'Invalid patti';
  END IF;
  IF p_digit IS NULL OR p_digit !~ '^[0-9]$'
     OR public.patti_digit(p_patti)::text <> p_digit THEN
    RAISE EXCEPTION 'Digit must match the patti';
  END IF;
  IF now() < (
    (p_round_date + v_sched.close_bets_close)::timestamp AT TIME ZONE 'Asia/Kolkata'
  ) THEN
    RAISE EXCEPTION 'Close betting for this round has not closed yet';
  END IF;

  SELECT open_processed_at, close_processed_at
  INTO v_open_done, v_done
  FROM public.winning_results
  WHERE game = p_game AND round_date = p_round_date
  FOR UPDATE;
  IF NOT FOUND OR v_open_done IS NULL THEN
    RAISE EXCEPTION 'Post the open result first';
  END IF;
  IF v_done IS NOT NULL THEN
    RAISE EXCEPTION 'Close result for this round was already posted and paid';
  END IF;

  UPDATE public.winning_results
  SET close_patti = p_patti,
      close_digit = p_digit,
      close_posted_at = now()
  WHERE game = p_game AND round_date = p_round_date;

  v_payout := public.process_close_payouts(p_game, p_round_date);

  INSERT INTO public.admin_action_log (
    actor_id, action, game, round_date, metadata
  )
  VALUES (
    p_actor,
    'post_close_result',
    p_game,
    p_round_date,
    jsonb_build_object('patti', p_patti, 'digit', p_digit, 'payout', v_payout)
      || COALESCE(p_extra, '{}'::jsonb)
  );

  RETURN v_payout;
END;
$$;
REVOKE EXECUTE ON FUNCTION public.internal_post_close_result(text, date, text, text, uuid, jsonb)
  FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.admin_post_open_result(
  p_game text,
  p_round_date date,
  p_patti text,
  p_digit text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;
  IF NOT public.is_current_user_admin() THEN
    RAISE EXCEPTION 'Admin only';
  END IF;
  RETURN public.internal_post_open_result(p_game, p_round_date, p_patti, p_digit, auth.uid(), '{}'::jsonb);
END;
$$;
REVOKE EXECUTE ON FUNCTION public.admin_post_open_result(text, date, text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_post_open_result(text, date, text, text) TO authenticated;

CREATE OR REPLACE FUNCTION public.admin_post_close_result(
  p_game text,
  p_round_date date,
  p_patti text,
  p_digit text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;
  IF NOT public.is_current_user_admin() THEN
    RAISE EXCEPTION 'Admin only';
  END IF;
  RETURN public.internal_post_close_result(p_game, p_round_date, p_patti, p_digit, auth.uid(), '{}'::jsonb);
END;
$$;
REVOKE EXECUTE ON FUNCTION public.admin_post_close_result(text, date, text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_post_close_result(text, date, text, text) TO authenticated;

-- ---------------------------------------------------------------------------
-- 3. Each game's name on each site
-- ---------------------------------------------------------------------------
CREATE TABLE IF NOT EXISTS public.auto_result_markets (
  game text NOT NULL REFERENCES public.game_schedule(game) ON DELETE CASCADE,
  site text NOT NULL CHECK (site IN ('dpbossss', 'sattamatkajodi')),
  market text NOT NULL CHECK (char_length(market) BETWEEN 1 AND 60),
  PRIMARY KEY (game, site)
);
ALTER TABLE public.auto_result_markets ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.auto_result_markets FROM PUBLIC, anon, authenticated;

INSERT INTO public.auto_result_markets (game, site, market)
SELECT m.game, m.site, m.market
FROM (VALUES
  ('test',  'dpbossss', 'KALYAN'),      ('test',  'sattamatkajodi', 'KALYAN'),
  ('test2', 'dpbossss', 'MAIN BAZAR'),  ('test2', 'sattamatkajodi', 'MAIN BAZAR'),
  ('test3', 'dpbossss', 'MILAN DAY'),   ('test3', 'sattamatkajodi', 'MILAN DAY'),
  ('test4', 'dpbossss', 'MILAN NIGHT'), ('test4', 'sattamatkajodi', 'MILAN NIGHT')
) AS m(game, site, market)
WHERE EXISTS (SELECT 1 FROM public.game_schedule g WHERE g.game = m.game)
ON CONFLICT (game, site) DO UPDATE SET market = EXCLUDED.market;

-- ---------------------------------------------------------------------------
-- 4. What the job saw
-- ---------------------------------------------------------------------------
-- baseline: site -> value shown before the result time ('' = nothing shown)
-- seen:     site -> {value, since} the value shown now and since when
-- state:    watching | waiting_open | no_baseline | disagree | posted | error
CREATE TABLE IF NOT EXISTS public.auto_result_rounds (
  game text NOT NULL,
  round_date date NOT NULL,
  phase text NOT NULL CHECK (phase IN ('open', 'close')),
  baseline jsonb NOT NULL DEFAULT '{}'::jsonb,
  seen jsonb NOT NULL DEFAULT '{}'::jsonb,
  state text NOT NULL DEFAULT 'watching'
    CHECK (state IN ('watching', 'waiting_open', 'no_baseline', 'disagree', 'posted', 'error')),
  detail text,
  posted_value text,
  alerted_at timestamptz,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (game, round_date, phase)
);
ALTER TABLE public.auto_result_rounds ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.auto_result_rounds FROM PUBLIC, anon, authenticated;

CREATE TABLE IF NOT EXISTS public.auto_result_sources (
  site text PRIMARY KEY,
  last_ok_at timestamptz,
  last_error text,
  last_error_at timestamptz
);
ALTER TABLE public.auto_result_sources ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.auto_result_sources FROM PUBLIC, anon, authenticated;

-- ---------------------------------------------------------------------------
-- 5. The job
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.auto_results_enabled()
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
  SELECT COALESCE((SELECT value FROM public.app_settings WHERE key = 'auto_results'), 'on') <> 'off';
$$;
REVOKE EXECUTE ON FUNCTION public.auto_results_enabled() FROM PUBLIC, anon, authenticated;

-- Results being watched now: from 45 minutes before the result time until
-- 3 hours after it, for phases not yet paid, on days the game runs.
-- Looks at today's and yesterday's round, because Main Bazaar's close result
-- comes after midnight.
CREATE OR REPLACE FUNCTION public.auto_result_windows()
RETURNS TABLE (
  game text,
  label text,
  round_date date,
  phase text,
  bets_close_at timestamptz,
  result_at timestamptz
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
  WITH rounds AS (
    SELECT g.*, d.round_date
    FROM public.game_schedule g
    CROSS JOIN LATERAL (
      VALUES ((now() AT TIME ZONE 'Asia/Kolkata')::date),
             ((now() AT TIME ZONE 'Asia/Kolkata')::date - 1)
    ) AS d(round_date)
    WHERE EXISTS (SELECT 1 FROM public.auto_result_markets m WHERE m.game = g.game)
      AND NOT public.game_on_holiday(g.game)
      AND NOT (EXTRACT(ISODOW FROM d.round_date)::smallint = ANY (g.closed_weekdays))
  ),
  phases AS (
    SELECT r.game, r.label, r.round_date, 'open'::text AS phase,
           (r.round_date + r.open_bets_close)::timestamp AT TIME ZONE 'Asia/Kolkata' AS bets_close_at,
           (r.round_date + r.open_result_at)::timestamp AT TIME ZONE 'Asia/Kolkata' AS result_at
    FROM rounds r
    UNION ALL
    SELECT r.game, r.label, r.round_date, 'close'::text,
           (r.round_date + r.close_bets_close)::timestamp AT TIME ZONE 'Asia/Kolkata',
           (r.round_date + CASE WHEN r.close_result_next_day THEN 1 ELSE 0 END + r.close_result_at)::timestamp
             AT TIME ZONE 'Asia/Kolkata'
    FROM rounds r
  )
  SELECT p.game, p.label, p.round_date, p.phase, p.bets_close_at, p.result_at
  FROM phases p
  LEFT JOIN public.winning_results w ON w.game = p.game AND w.round_date = p.round_date
  WHERE now() >= p.result_at - interval '45 minutes'
    AND now() < p.result_at + interval '3 hours'
    AND CASE WHEN p.phase = 'open' THEN w.open_processed_at ELSE w.close_processed_at END IS NULL;
$$;
REVOKE EXECUTE ON FUNCTION public.auto_result_windows() FROM PUBLIC, anon, authenticated;

-- For the cron job: true while a result is due and the feature is on.
CREATE OR REPLACE FUNCTION public.auto_results_due()
RETURNS boolean
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
  SELECT public.auto_results_enabled() AND EXISTS (SELECT 1 FROM public.auto_result_windows());
$$;
REVOKE EXECUTE ON FUNCTION public.auto_results_due() FROM PUBLIC, anon, authenticated;

-- For the Edge Function: the games to read, and their name on each site.
CREATE OR REPLACE FUNCTION public.auto_results_plan()
RETURNS jsonb
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'game', g.game,
    'markets', (SELECT jsonb_object_agg(m.site, m.market) FROM public.auto_result_markets m WHERE m.game = g.game)
  )), '[]'::jsonb)
  FROM (SELECT DISTINCT w.game FROM public.auto_result_windows() w) g
  WHERE public.auto_results_enabled();
$$;
REVOKE EXECUTE ON FUNCTION public.auto_results_plan() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.auto_results_plan() TO service_role;

-- The patti and digit a site's text gives for this phase, or NULL when the
-- text is not a valid result for it.
--   open:  '123-6'                    (the site shows only the open part)
--   close: '123-64-158' whose '123-6' equals the posted open
CREATE OR REPLACE FUNCTION public.auto_result_candidate(
  p_phase text,
  p_text text,
  p_open_patti text,
  p_open_digit text
)
RETURNS TABLE (patti text, digit text)
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_parts text[];
BEGIN
  IF p_text IS NULL THEN RETURN; END IF;
  IF p_phase = 'open' THEN
    v_parts := regexp_match(p_text, '^([0-9]{3})-([0-9])$');
    IF v_parts IS NULL THEN RETURN; END IF;
    patti := v_parts[1];
    digit := v_parts[2];
  ELSE
    v_parts := regexp_match(p_text, '^([0-9]{3})-([0-9])([0-9])-([0-9]{3})$');
    IF v_parts IS NULL OR p_open_patti IS NULL
       OR v_parts[1] <> p_open_patti OR v_parts[2] <> p_open_digit THEN
      RETURN;
    END IF;
    patti := v_parts[4];
    digit := v_parts[3];
  END IF;
  IF NOT public.is_valid_patti(patti) OR public.patti_digit(patti)::text <> digit THEN
    RETURN;
  END IF;
  RETURN NEXT;
END;
$$;
REVOKE EXECUTE ON FUNCTION public.auto_result_candidate(text, text, text, text) FROM PUBLIC, anon, authenticated;

-- One run of the job. p_sources (from the Edge Function):
--   { "<site>": { "ok": true, "error": null, "markets": { "<game>": "<text shown>" | null } } }
CREATE OR REPLACE FUNCTION public.auto_results_tick(p_sources jsonb)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  c_required constant integer := 2;
  c_steady constant interval := interval '90 seconds';
  c_alert_after constant interval := interval '20 minutes';
  v_site record;
  v_win record;
  v_row public.auto_result_rounds%ROWTYPE;
  v_result public.winning_results%ROWTYPE;
  v_text text;
  v_seen jsonb;
  v_cand record;
  v_agreed text;
  v_first_new text;
  v_agreed_patti text;
  v_agreed_digit text;
  v_count integer;
  v_disagree boolean;
  v_missing_baseline boolean;
  v_shown text;
  v_name text;
  v_report jsonb := '[]'::jsonb;
BEGIN
  -- One run at a time.
  PERFORM pg_advisory_xact_lock(hashtext('auto_results_tick'));

  IF NOT public.auto_results_enabled() THEN
    RETURN jsonb_build_object('enabled', false);
  END IF;
  IF p_sources IS NULL OR jsonb_typeof(p_sources) <> 'object' THEN
    RAISE EXCEPTION 'Sources are required';
  END IF;

  FOR v_site IN SELECT key, value FROM jsonb_each(p_sources) LOOP
    IF COALESCE((v_site.value->>'ok')::boolean, false) THEN
      INSERT INTO public.auto_result_sources (site, last_ok_at) VALUES (v_site.key, now())
      ON CONFLICT (site) DO UPDATE SET last_ok_at = now();
    ELSE
      INSERT INTO public.auto_result_sources (site, last_error, last_error_at)
      VALUES (v_site.key, left(COALESCE(v_site.value->>'error', 'Could not read the page'), 300), now())
      ON CONFLICT (site) DO UPDATE SET last_error = EXCLUDED.last_error, last_error_at = now();
    END IF;
  END LOOP;

  FOR v_win IN SELECT * FROM public.auto_result_windows() ORDER BY result_at LOOP
    INSERT INTO public.auto_result_rounds (game, round_date, phase)
    VALUES (v_win.game, v_win.round_date, v_win.phase)
    ON CONFLICT (game, round_date, phase) DO NOTHING;
    SELECT * INTO v_row FROM public.auto_result_rounds
    WHERE game = v_win.game AND round_date = v_win.round_date AND phase = v_win.phase
    FOR UPDATE;

    SELECT * INTO v_result FROM public.winning_results
    WHERE game = v_win.game AND round_date = v_win.round_date;

    -- Record what each site shows.
    FOR v_site IN SELECT key, value FROM jsonb_each(p_sources) LOOP
      CONTINUE WHEN NOT COALESCE((v_site.value->>'ok')::boolean, false);
      v_text := left(COALESCE(btrim(v_site.value->'markets'->>v_win.game), ''), 40);
      IF now() < v_win.result_at AND NOT (v_row.baseline ? v_site.key) THEN
        v_row.baseline := v_row.baseline || jsonb_build_object(v_site.key, v_text);
      END IF;
      IF (v_row.seen->v_site.key->>'value') IS DISTINCT FROM v_text THEN
        v_row.seen := v_row.seen || jsonb_build_object(v_site.key, jsonb_build_object('value', v_text, 'since', now()));
      END IF;
    END LOOP;

    -- Which sites give a usable new result right now.
    v_agreed := NULL;
    v_first_new := NULL;
    v_count := 0;
    v_disagree := false;
    v_missing_baseline := false;
    v_shown := '';
    FOR v_site IN SELECT key, value FROM jsonb_each(p_sources) ORDER BY key LOOP
      IF NOT COALESCE((v_site.value->>'ok')::boolean, false) THEN
        v_shown := v_shown || v_site.key || ': not readable; ';
        CONTINUE;
      END IF;
      v_seen := v_row.seen->v_site.key;
      v_shown := v_shown || v_site.key || ': ' || COALESCE(NULLIF(v_seen->>'value', ''), 'nothing') || '; ';
      IF NOT (v_row.baseline ? v_site.key) THEN
        v_missing_baseline := true;
        CONTINUE;
      END IF;
      CONTINUE WHEN (v_seen->>'value') = (v_row.baseline->>v_site.key);
      SELECT * INTO v_cand FROM public.auto_result_candidate(
        v_win.phase, v_seen->>'value', v_result.open_patti, v_result.open_digit
      );
      CONTINUE WHEN NOT FOUND;
      -- A new valid value on this site: no two sites may differ, steady or not.
      IF v_first_new IS NULL THEN
        v_first_new := v_cand.patti || '-' || v_cand.digit;
      ELSIF v_first_new <> v_cand.patti || '-' || v_cand.digit THEN
        v_disagree := true;
      END IF;
      CONTINUE WHEN (v_seen->>'since')::timestamptz > now() - c_steady;
      IF v_agreed IS NULL THEN
        v_agreed := v_cand.patti || '-' || v_cand.digit;
        v_agreed_patti := v_cand.patti;
        v_agreed_digit := v_cand.digit;
      END IF;
      v_count := v_count + 1;
    END LOOP;
    v_row.detail := left(rtrim(v_shown, '; '), 300);

    IF v_win.phase = 'close' AND v_result.open_processed_at IS NULL THEN
      v_row.state := 'waiting_open';
    ELSIF v_disagree THEN
      v_row.state := 'disagree';
    ELSIF v_count >= c_required AND now() >= v_win.bets_close_at THEN
      BEGIN
        IF v_win.phase = 'open' THEN
          PERFORM public.internal_post_open_result(
            v_win.game, v_win.round_date, v_agreed_patti, v_agreed_digit, NULL,
            jsonb_build_object('auto', true, 'sites', v_row.detail)
          );
        ELSE
          PERFORM public.internal_post_close_result(
            v_win.game, v_win.round_date, v_agreed_patti, v_agreed_digit, NULL,
            jsonb_build_object('auto', true, 'sites', v_row.detail)
          );
        END IF;
        v_row.state := 'posted';
        v_row.posted_value := v_agreed;
        PERFORM public.push_enqueue_admins(
          'admin_result_auto', 0, v_win.label || ' ' || v_win.phase || ' ' || v_agreed
        );
      EXCEPTION WHEN OTHERS THEN
        v_row.state := 'error';
        v_row.detail := left(SQLERRM || ' (' || v_row.detail || ')', 300);
      END;
    ELSIF v_missing_baseline AND now() >= v_win.result_at THEN
      v_row.state := 'no_baseline';
    ELSE
      v_row.state := 'watching';
    END IF;

    -- Tell the admin once when it needs them: at once if the sites disagree,
    -- otherwise 20 minutes after the result time.
    IF v_row.state NOT IN ('posted', 'waiting_open') AND v_row.alerted_at IS NULL
       AND (v_row.state = 'disagree' OR now() >= v_win.result_at + c_alert_after) THEN
      v_name := v_win.label || ' ' || v_win.phase || ': ' || CASE v_row.state
        WHEN 'disagree' THEN 'the two sites show different results'
        WHEN 'no_baseline' THEN 'started too late to check the sites'
        WHEN 'error' THEN 'posting failed'
        ELSE 'no matching result on both sites yet'
      END;
      PERFORM public.push_enqueue_admins('admin_result_check', 0, v_name);
      v_row.alerted_at := now();
    END IF;

    UPDATE public.auto_result_rounds
    SET baseline = v_row.baseline,
        seen = v_row.seen,
        state = v_row.state,
        detail = v_row.detail,
        posted_value = v_row.posted_value,
        alerted_at = v_row.alerted_at,
        updated_at = now()
    WHERE game = v_win.game AND round_date = v_win.round_date AND phase = v_win.phase;

    v_report := v_report || jsonb_build_object(
      'game', v_win.game, 'round_date', v_win.round_date, 'phase', v_win.phase,
      'state', v_row.state, 'detail', v_row.detail, 'posted', v_row.posted_value
    );
  END LOOP;

  -- Keep 60 days of history.
  DELETE FROM public.auto_result_rounds WHERE round_date < (now() AT TIME ZONE 'Asia/Kolkata')::date - 60;

  RETURN jsonb_build_object('enabled', true, 'rounds', v_report);
END;
$$;
REVOKE EXECUTE ON FUNCTION public.auto_results_tick(jsonb) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.auto_results_tick(jsonb) TO service_role;

-- For the Results tab.
CREATE OR REPLACE FUNCTION public.admin_auto_results_status(p_game text, p_round_date date)
RETURNS jsonb
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_result public.winning_results%ROWTYPE;
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Not authenticated'; END IF;
  IF NOT public.is_current_user_admin() THEN RAISE EXCEPTION 'Admin only'; END IF;

  SELECT * INTO v_result FROM public.winning_results
  WHERE game = p_game AND round_date = p_round_date;

  RETURN jsonb_build_object(
    'enabled', public.auto_results_enabled(),
    'supported', EXISTS (SELECT 1 FROM public.auto_result_markets WHERE game = p_game),
    'sites', COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
        'site', m.site,
        'market', m.market,
        'last_ok_at', s.last_ok_at,
        'last_error', s.last_error,
        'last_error_at', s.last_error_at
      ) ORDER BY m.site)
      FROM public.auto_result_markets m
      LEFT JOIN public.auto_result_sources s ON s.site = m.site
      WHERE m.game = p_game
    ), '[]'::jsonb),
    'phases', COALESCE((
      SELECT jsonb_agg(jsonb_build_object(
        'phase', r.phase,
        'state', r.state,
        'detail', r.detail,
        'posted_value', r.posted_value,
        'updated_at', r.updated_at
      ) ORDER BY r.phase DESC)
      FROM public.auto_result_rounds r
      WHERE r.game = p_game AND r.round_date = p_round_date
    ), '[]'::jsonb),
    'open_paid', v_result.open_processed_at IS NOT NULL,
    'close_paid', v_result.close_processed_at IS NOT NULL
  );
END;
$$;
REVOKE EXECUTE ON FUNCTION public.admin_auto_results_status(text, date) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_auto_results_status(text, date) TO authenticated;

-- ---------------------------------------------------------------------------
-- The 'auto_results' setting (on/off)
-- ---------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.admin_set_app_setting(p_key text, p_value text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_uid uuid;
  v_numeric numeric;
  v_value text;
BEGIN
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
$$;
REVOKE EXECUTE ON FUNCTION public.admin_set_app_setting(text, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_set_app_setting(text, text) TO authenticated;

CREATE OR REPLACE FUNCTION public.admin_get_settings()
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_result jsonb;
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Not authenticated'; END IF;
  IF NOT public.is_current_user_admin() THEN RAISE EXCEPTION 'Admin only'; END IF;
  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'key', settings.setting_key,
    'value', app.value,
    'updated_at', app.updated_at,
    'updated_by', app.updated_by,
    'updated_by_display_name', profile.display_name
  ) ORDER BY settings.setting_key), '[]'::jsonb)
  INTO v_result
  FROM (VALUES
    ('approval_time_note'),
    ('auto_results'),
    ('max_number_liability'),
    ('max_user_round_points'),
    ('merchant_name'),
    ('merchant_upi_id'),
    ('support_email'),
    ('support_whatsapp'),
    ('winners_ticker')
  ) AS settings(setting_key)
  LEFT JOIN public.app_settings app ON app.key = settings.setting_key
  LEFT JOIN public.profiles profile ON profile.id = app.updated_by;
  RETURN v_result;
END;
$$;
REVOKE EXECUTE ON FUNCTION public.admin_get_settings() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.admin_get_settings() TO authenticated;

-- ---------------------------------------------------------------------------
-- 6. Push kinds
-- ---------------------------------------------------------------------------
ALTER TABLE public.push_outbox DROP CONSTRAINT IF EXISTS push_outbox_kind_check;
ALTER TABLE public.push_outbox
  ADD CONSTRAINT push_outbox_kind_check CHECK (kind IN (
    'deposit_approved', 'deposit_rejected', 'withdrawal_approved', 'withdrawal_rejected', 'winnings',
    'match_starting', 'referral_bonus',
    'admin_deposit', 'admin_withdrawal', 'admin_waiting', 'admin_test',
    'admin_daily_summary', 'admin_result_auto', 'admin_result_check'
  ));

-- ---------------------------------------------------------------------------
-- 7. Cron: every 2 minutes, only while a result is due
-- ---------------------------------------------------------------------------
DO $cron$
BEGIN
  IF EXISTS (SELECT 1 FROM cron.job WHERE jobname = 'matka-results') THEN
    PERFORM cron.unschedule('matka-results');
  END IF;
  PERFORM cron.schedule(
    'matka-results',
    '*/2 * * * *',
    $job$
      SELECT net.http_post(
        url := replace(
          (SELECT decrypted_secret FROM vault.decrypted_secrets WHERE name = 'sports_sync_url'),
          '/sports-sync', '/matka-results'
        ),
        headers := jsonb_build_object(
          'Content-Type', 'application/json',
          'x-cron-secret', (SELECT decrypted_secret FROM vault.decrypted_secrets WHERE name = 'sports_cron_secret')
        ),
        body := '{}'::jsonb,
        timeout_milliseconds := 60000
      )
      WHERE public.auto_results_due()
        AND EXISTS (SELECT 1 FROM vault.decrypted_secrets WHERE name = 'sports_sync_url');
    $job$
  );
END;
$cron$;
