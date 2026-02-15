CREATE OR REPLACE FUNCTION public.wor_process_wo_response(p_wo_number text, p_response jsonb, p_body_status integer)
RETURNS jsonb
LANGUAGE PLPGSQL
AS $function$
DECLARE
    v_result_status TEXT;
BEGIN
  IF p_body_status = 200 AND p_response ? 'work_order' THEN
    UPDATE public.inspections SET
      raw_wo_json         = p_response,
      raw_wo_status       = 'has_workorder',
      raw_wo_last_checked = now(),
      updated_at          = now()
    WHERE wo_number = p_wo_number;
    v_result_status := 'has_workorder';

  ELSIF p_body_status = 404 THEN
    UPDATE public.inspections SET
      raw_wo_status       = 'not_found',
      raw_wo_last_checked = now(),
      updated_at          = now()
    WHERE wo_number = p_wo_number;
    v_result_status := 'not_found';

  ELSE
    UPDATE public.inspections SET
      raw_wo_status       = 'error:' || coalesce(p_body_status::text, 'unknown'),
      raw_wo_last_checked = now(),
      updated_at          = now()
    WHERE wo_number = p_wo_number;
    v_result_status := 'error';
  END IF;

  UPDATE public.inspections SET
    dvi_hash = CASE WHEN raw_json IS NOT NULL THEN md5(raw_json::text) ELSE NULL END,
    wo_hash  = CASE WHEN raw_wo_json IS NOT NULL THEN md5(raw_wo_json::text) ELSE NULL END
  WHERE wo_number = p_wo_number;

  RETURN jsonb_build_object(
    'status', v_result_status,
    'wo_number', p_wo_number
  );
END;
$function$;
