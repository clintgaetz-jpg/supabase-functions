-- Active version: 3-param wor_save_review_result (with p_html_report)
-- Used by: WOR Inspection Report v3 n8n workflow
-- Saves Claude's AI response, extracts alerts as QC issues, stores HTML report

CREATE OR REPLACE FUNCTION public.wor_save_review_result(p_review_id uuid, p_ai_response jsonb, p_html_report text DEFAULT NULL)
RETURNS jsonb
LANGUAGE PLPGSQL
AS $function$
DECLARE
  v_review wor_reviews;
BEGIN
  SELECT * INTO v_review FROM wor_reviews WHERE id = p_review_id AND status = 'processing';

  IF NOT FOUND THEN
    RETURN jsonb_build_object('error', 'Review not found or not in processing status', 'review_id', p_review_id);
  END IF;

  UPDATE wor_reviews SET
    ai_response = p_ai_response,
    qc_issues = COALESCE(p_ai_response->'alerts', '[]'::jsonb),
    html_report = p_html_report,
    score = NULL,
    missing_items = NULL,
    sort_issues = NULL,
    concern_gaps = NULL,
    presentation_plan = NULL,
    tech_notes_audit = NULL,
    image_audit = NULL,
    status = 'complete',
    updated_at = NOW()
  WHERE id = p_review_id;

  RETURN jsonb_build_object(
    'success', true,
    'review_id', p_review_id,
    'stage', v_review.review_stage,
    'concerns_count', jsonb_array_length(COALESCE(p_ai_response->'concerns', '[]'::jsonb)),
    'alerts_count', jsonb_array_length(COALESCE(p_ai_response->'alerts', '[]'::jsonb)),
    'tire_status', COALESCE(p_ai_response->'tires'->>'overall', 'unknown')
  );
END;
$function$;
