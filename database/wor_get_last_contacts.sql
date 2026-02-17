-- wor_get_last_contacts(p_wo_phones JSONB) → JSONB
-- Batch lookup of most recent customer contact (call or SMS) per work order.
-- Input: [{"wo_number":"59633","phones":["+14035551234"]}, ...]
-- Output: [{"wo_number":"59633","last_contact":"...","type":"call","direction":"inbound","biz_days_since":0,"badge":"green"}, ...]
-- Badge: green (0-2 biz days), yellow (3), red (4+), grey (no history)
-- Created: 2026-02-17 | workorder_review area

CREATE OR REPLACE FUNCTION wor_get_last_contacts(
  p_wo_phones JSONB
)
RETURNS JSONB LANGUAGE plpgsql AS $$
DECLARE
  v_item JSONB;
  v_wo TEXT;
  v_phones TEXT[];
  v_last_call TIMESTAMPTZ;
  v_last_call_dir TEXT;
  v_last_text TIMESTAMPTZ;
  v_last_text_dir TEXT;
  v_last_contact TIMESTAMPTZ;
  v_biz_days INTEGER;
  v_results JSONB := '[]'::JSONB;
  v_row JSONB;
BEGIN
  FOR v_item IN SELECT * FROM jsonb_array_elements(p_wo_phones)
  LOOP
    v_wo := v_item->>'wo_number';
    SELECT array_agg(p) INTO v_phones
    FROM jsonb_array_elements_text(v_item->'phones') p;

    v_last_call := NULL; v_last_call_dir := NULL;
    v_last_text := NULL; v_last_text_dir := NULL;

    -- Most recent call
    IF v_phones IS NOT NULL AND array_length(v_phones, 1) > 0 THEN
      SELECT call_created_at, direction INTO v_last_call, v_last_call_dir
      FROM "Live_Call"
      WHERE external_number_norm = ANY(v_phones)
      ORDER BY call_created_at DESC LIMIT 1;

      -- Most recent text
      SELECT created_at, direction INTO v_last_text, v_last_text_dir
      FROM messages
      WHERE contact_phone_e164 = ANY(v_phones)
      ORDER BY created_at DESC LIMIT 1;
    END IF;

    -- Pick most recent, build result row
    IF v_last_call IS NOT NULL AND (v_last_text IS NULL OR v_last_call > v_last_text) THEN
      v_last_contact := v_last_call;
      v_row := jsonb_build_object(
        'wo_number', v_wo,
        'last_contact', v_last_call,
        'type', 'call',
        'direction', LOWER(v_last_call_dir)
      );
    ELSIF v_last_text IS NOT NULL THEN
      v_last_contact := v_last_text;
      v_row := jsonb_build_object(
        'wo_number', v_wo,
        'last_contact', v_last_text,
        'type', 'sms',
        'direction', v_last_text_dir
      );
    ELSE
      v_last_contact := NULL;
      v_row := jsonb_build_object(
        'wo_number', v_wo,
        'last_contact', NULL
      );
    END IF;

    -- Calculate business days since last contact (exclude Sat/Sun)
    IF v_last_contact IS NOT NULL THEN
      SELECT COUNT(*) INTO v_biz_days
      FROM generate_series(
        (v_last_contact AT TIME ZONE 'America/Edmonton')::date + 1,
        (NOW() AT TIME ZONE 'America/Edmonton')::date,
        '1 day'::interval
      ) d
      WHERE EXTRACT(DOW FROM d) NOT IN (0, 6);

      v_row := v_row || jsonb_build_object(
        'biz_days_since', v_biz_days,
        'badge', CASE
          WHEN v_biz_days <= 2 THEN 'green'
          WHEN v_biz_days = 3 THEN 'yellow'
          ELSE 'red'
        END
      );
    ELSE
      v_row := v_row || jsonb_build_object(
        'biz_days_since', NULL,
        'badge', 'grey'
      );
    END IF;

    v_results := v_results || v_row;
  END LOOP;

  RETURN v_results;
END;
$$;