-- ARCHIVED: 2-param overload of wor_save_review_result
-- Dropped on 2026-02-15 — superseded by 3-param version with p_html_report
-- This was from the earlier review stage that used qc_scorecard, three_c, tech_notes_audit

CREATE OR REPLACE FUNCTION public.wor_save_review_result(p_review_id uuid, p_ai_response jsonb)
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
    tech_notes_audit = COALESCE(p_ai_response->'tech_notes_audit', '[]'::jsonb),
    image_audit = COALESCE(p_ai_response->'image_audit', '{}'::jsonb),
    qc_issues = COALESCE(p_ai_response->'qc_scorecard'->'issues', '[]'::jsonb),
    score = NULL,
    missing_items = NULL,
    sort_issues = NULL,
    concern_gaps = NULL,
    presentation_plan = NULL,
    status = 'complete',
    updated_at = NOW()
  WHERE id = p_review_id;

  RETURN jsonb_build_object(
    'success', true,
    'review_id', p_review_id,
    'stage', v_review.review_stage,
    'concerns_count', jsonb_array_length(COALESCE(p_ai_response->'concerns', '[]'::jsonb)),
    'three_c_count', jsonb_array_length(COALESCE(p_ai_response->'three_c', '[]'::jsonb)),
    'qc_issues_count', jsonb_array_length(COALESCE(p_ai_response->'qc_scorecard'->'issues', '[]'::jsonb)),
    'contradiction_count', (
      SELECT count(*) FROM jsonb_array_elements(COALESCE(p_ai_response->'tech_notes_audit', '[]'::jsonb)) elem
      WHERE elem->>'verdict' = 'contradiction'
    ),
    'photos_pass', COALESCE(p_ai_response->'qc_scorecard'->'summary'->>'photos_pass', 'unknown'),
    'tire_status', COALESCE(p_ai_response->'tires'->>'overall', 'unknown'),
    'verification_pass', (
      p_ai_response->'verification'->>'three_c_match' = 'true' 
      AND p_ai_response->'verification'->>'concerns_match' = 'true'
      AND p_ai_response->'verification'->>'image_audit_match' = 'true'
    )
  );
END;
$function$;
