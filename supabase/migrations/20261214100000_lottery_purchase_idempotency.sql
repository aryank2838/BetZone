-- Retry lottery purchases safely when the server committed but the client
-- lost the response. A repeated request returns the original result.
CREATE TABLE public.lottery_purchase_requests (
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  request_id uuid NOT NULL,
  draw_id uuid NOT NULL REFERENCES public.lottery_draws(id) ON DELETE RESTRICT,
  tickets jsonb NOT NULL,
  response jsonb,
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (user_id, request_id)
);

ALTER TABLE public.lottery_purchase_requests ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.lottery_purchase_requests FROM PUBLIC, anon, authenticated;

ALTER FUNCTION public.buy_lottery_tickets(uuid, jsonb) RENAME TO lottery_buy_tickets_internal;
REVOKE EXECUTE ON FUNCTION public.lottery_buy_tickets_internal(uuid, jsonb) FROM PUBLIC, anon, authenticated;

CREATE FUNCTION public.buy_lottery_tickets(p_draw_id uuid, p_tickets jsonb, p_request_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_uid uuid;
  v_draw public.lottery_draws%ROWTYPE;
  v_request_draw_id uuid;
  v_request_tickets jsonb;
  v_response jsonb;
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Not authenticated'; END IF;
  IF p_request_id IS NULL THEN RAISE EXCEPTION 'Purchase reference is required.'; END IF;
  IF COALESCE(jsonb_typeof(p_tickets), 'null') <> 'array' THEN
    RAISE EXCEPTION 'Choose your numbers first.';
  END IF;
  v_uid := auth.uid();

  -- Keep the lock order consistent with ticket purchases and settlement.
  SELECT * INTO v_draw FROM public.lottery_draws WHERE id = p_draw_id FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Draw not found'; END IF;

  INSERT INTO public.lottery_purchase_requests (user_id, request_id, draw_id, tickets)
  VALUES (v_uid, p_request_id, p_draw_id, p_tickets)
  ON CONFLICT (user_id, request_id) DO NOTHING;

  SELECT draw_id, tickets, response
  INTO v_request_draw_id, v_request_tickets, v_response
  FROM public.lottery_purchase_requests
  WHERE user_id = v_uid AND request_id = p_request_id
  FOR UPDATE;

  IF v_request_draw_id IS DISTINCT FROM p_draw_id OR v_request_tickets IS DISTINCT FROM p_tickets THEN
    RAISE EXCEPTION 'Purchase reference was already used for a different request.';
  END IF;
  IF v_response IS NOT NULL THEN RETURN v_response; END IF;

  v_response := public.lottery_buy_tickets_internal(p_draw_id, p_tickets);
  UPDATE public.lottery_purchase_requests
  SET response = v_response
  WHERE user_id = v_uid AND request_id = p_request_id;
  RETURN v_response;
END;
$$;
REVOKE EXECUTE ON FUNCTION public.buy_lottery_tickets(uuid, jsonb, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.buy_lottery_tickets(uuid, jsonb, uuid) TO authenticated;

CREATE FUNCTION public.get_lottery_purchase(p_request_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  v_response jsonb;
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Not authenticated'; END IF;
  SELECT response INTO v_response
  FROM public.lottery_purchase_requests
  WHERE user_id = auth.uid() AND request_id = p_request_id;

  IF NOT FOUND OR v_response IS NULL THEN
    RETURN jsonb_build_object('status', 'not_found');
  END IF;
  RETURN jsonb_build_object('status', 'completed', 'result', v_response);
END;
$$;
REVOKE EXECUTE ON FUNCTION public.get_lottery_purchase(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_lottery_purchase(uuid) TO authenticated;
