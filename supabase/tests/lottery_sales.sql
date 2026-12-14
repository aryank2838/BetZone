-- Run against a disposable local Supabase database after `supabase db reset`.
-- Verifies that disabling the lottery keeps the current draw open until its
-- close time, but does not open a replacement draw after settlement.
BEGIN;

INSERT INTO auth.users (
  id, aud, role, email, encrypted_password, email_confirmed_at,
  raw_app_meta_data, raw_user_meta_data
)
VALUES (
  '00000000-0000-4000-8000-000000000601', 'authenticated', 'authenticated',
  'lottery-sales@example.invalid', '', now(), '{}',
  '{"display_name":"Lottery sales","accepted_terms":true,"terms_version":"test","age_confirmed":true}'
);
UPDATE public.profiles
SET points = 100, wallet = 0, terms_accepted_at = now(), terms_version = 'test',
    is_admin = false, is_banned = false
WHERE id = '00000000-0000-4000-8000-000000000601';
UPDATE public.lottery_settings SET enabled = true WHERE id = 1;

DO $test$
DECLARE
  v_player uuid := '00000000-0000-4000-8000-000000000601';
  v_draw_id uuid;
  v_request_id uuid := '00000000-0000-4000-8000-000000000602';
  v_purchase jsonb;
  v_error text;
BEGIN
  SELECT public.lottery_ensure_draw() INTO v_draw_id;
  IF v_draw_id IS NULL THEN RAISE EXCEPTION 'enabled lottery did not open a draw'; END IF;

  UPDATE public.lottery_settings SET enabled = false WHERE id = 1;
  PERFORM set_config('request.jwt.claim.sub', v_player::text, true);
  v_purchase := public.buy_lottery_tickets(v_draw_id, '[[1,2,3]]'::jsonb, v_request_id);
  IF public.buy_lottery_tickets(v_draw_id, '[[1,2,3]]'::jsonb, v_request_id) <> v_purchase THEN
    RAISE EXCEPTION 'retry did not return the original purchase result';
  END IF;

  IF (SELECT tickets_count FROM public.lottery_draws WHERE id = v_draw_id) <> 1
     OR (SELECT points FROM public.profiles WHERE id = v_player) <> 90
     OR (SELECT count(*) FROM public.point_ledger
         WHERE user_id = v_player AND reason = 'selection_submit'
           AND metadata->>'game' = 'lottery') <> 1 THEN
    RAISE EXCEPTION 'retry duplicated or failed to record the purchase after lottery was disabled';
  END IF;
  IF public.get_lottery_purchase(v_request_id)->>'status' <> 'completed' THEN
    RAISE EXCEPTION 'purchase status did not report completion';
  END IF;

  UPDATE public.lottery_draws
  SET closes_at = now() - interval '1 minute', draw_at = now() - interval '1 minute'
  WHERE id = v_draw_id;
  v_error := NULL;
  BEGIN
    PERFORM public.buy_lottery_tickets(v_draw_id, '[[4,5,6]]'::jsonb, '00000000-0000-4000-8000-000000000603');
  EXCEPTION WHEN OTHERS THEN GET STACKED DIAGNOSTICS v_error = MESSAGE_TEXT; END;
  IF v_error IS NULL OR v_error NOT ILIKE '%sales for this draw are closed%' THEN
    RAISE EXCEPTION 'sales did not stop at the scheduled close: %', v_error;
  END IF;

  PERFORM public.lottery_tick();
  IF EXISTS (SELECT 1 FROM public.lottery_draws WHERE state IN ('open', 'closed')) THEN
    RAISE EXCEPTION 'a new draw opened after lottery was disabled';
  END IF;
END;
$test$;

ROLLBACK;
