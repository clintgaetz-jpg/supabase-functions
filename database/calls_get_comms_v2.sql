/**
 * calls_get_comms_v2(p_wo_number, p_contact_id, p_protractor_id, p_phone, p_phones, p_days, p_limit)
 *
 * Unified communication thread function. Replaces three legacy functions:
 *   - get_wo_communication_thread(wo_number, days, limit)
 *   - get_communication_thread(protractor_contact_id, days, limit)
 *   - get_communication_thread_by_phones(phones_array)
 *
 * Accepts ANY customer identifier, resolves to E.164 phone numbers,
 * returns chronological call + SMS history with rich metadata.
 * Never returns empty — diagnostic rows when no data found.
 *
 * Resolution priority (fastest first):
 *   1. Direct phone (p_phone or p_phones)
 *   2. Contact UUID (p_contact_id) → contacts + open_workorders
 *   3. Protractor ID (p_protractor_id) → contacts + open_workorders
 *   4. Work order (p_wo_number) → open_workorders → work_order_history → contacts
 *
 * Data sources:
 *   - contacts (primary_phone, secondary_phone via protractor_contact_id or id)
 *   - open_workorders (phones jsonb array, primary_phone, secondary_phone)
 *   - work_order_history (customer_phone, customer_id → contacts)
 *   - Live_Call (call records matched by external_number_norm)
 *   - messages (SMS records matched by contact_phone_e164)
 *
 * Called by: WOR dashboard (supabase.rpc), oracle edge function, assistant tools
 *
 * Deployed: 2026-02-18
 * Rollback: DROP FUNCTION IF EXISTS calls_get_comms_v2;
 */
CREATE OR REPLACE FUNCTION calls_get_comms_v2(
  p_wo_number       text     DEFAULT NULL,
  p_contact_id      uuid     DEFAULT NULL,
  p_protractor_id   text     DEFAULT NULL,
  p_phone           text     DEFAULT NULL,
  p_phones          text[]   DEFAULT NULL,
  p_days            int      DEFAULT 30,
  p_limit           int      DEFAULT 50
)
RETURNS TABLE(
  comm_type         text,
  event_time        timestamptz,
  direction         text,
  phone_number      text,
  content           text,
  summary           text,
  claude_summary    text,
  goto_summary      text,
  duration_seconds  int,
  source_id         text,
  staff_name        text,
  is_missed         boolean,
  call_outcome      text,
  call_category     text,
  concern_level     text,
  has_recording     boolean,
  ai_sentiment      text,
  business          text,
  caller_name       text,
  resolution_status text,
  needs_followup    boolean,
  quality_score     smallint,
  _phones_searched  text,
  _call_count       int,
  _sms_count        int,
  _days_searched    int,
  _resolved_via     text
)
LANGUAGE plpgsql
SECURITY DEFINER
AS $$
DECLARE
  v_phones         text[] := '{}';
  v_resolved_via   text;
  v_cutoff         timestamptz;
  v_call_count     int := 0;
  v_sms_count      int := 0;
  v_phones_str     text;
  v_proto_id       text;
  v_customer_id    uuid;
  v_wo_int         int;
  v_tmp_phone1     text;
  v_tmp_phone2     text;
BEGIN
  v_cutoff := now() - (p_days || ' days')::interval;

  -- =================================================================
  -- STEP 1: Phone Resolution (priority: phone > contact > protractor > WO)
  -- =================================================================

  -- Priority 1: Direct phone input (fastest path — no table lookups)
  IF p_phone IS NOT NULL OR p_phones IS NOT NULL THEN
    IF p_phones IS NOT NULL THEN
      v_phones := ARRAY(
        SELECT DISTINCT normalize_phone(ph)
        FROM unnest(p_phones) AS ph
        WHERE normalize_phone(ph) IS NOT NULL
      );
    END IF;
    IF p_phone IS NOT NULL THEN
      v_tmp_phone1 := normalize_phone(p_phone);
      IF v_tmp_phone1 IS NOT NULL AND NOT (v_tmp_phone1 = ANY(v_phones)) THEN
        v_phones := v_phones || v_tmp_phone1;
      END IF;
    END IF;
    v_resolved_via := 'direct_phone';

  -- Priority 2: Contact UUID → contacts table + open_workorders via protractor_id
  ELSIF p_contact_id IS NOT NULL THEN
    SELECT 
      normalize_phone(ct.primary_phone),
      normalize_phone(ct.secondary_phone),
      ct.protractor_contact_id
    INTO v_tmp_phone1, v_tmp_phone2, v_proto_id
    FROM contacts ct
    WHERE ct.id = p_contact_id;

    IF NOT FOUND THEN
      RETURN QUERY SELECT
        'diagnostic'::text, now(), NULL::text, NULL::text,
        format('Contact ID not found: %s', p_contact_id)::text,
        NULL::text, NULL::text, NULL::text, NULL::int, NULL::text,
        NULL::text, NULL::boolean, NULL::text, NULL::text, NULL::text,
        NULL::boolean, NULL::text, NULL::text, NULL::text, NULL::text,
        NULL::boolean, NULL::smallint,
        ''::text, 0, 0, p_days, 'contact_uuid'::text;
      RETURN;
    END IF;

    IF v_tmp_phone1 IS NOT NULL THEN v_phones := v_phones || v_tmp_phone1; END IF;
    IF v_tmp_phone2 IS NOT NULL THEN v_phones := v_phones || v_tmp_phone2; END IF;

    IF v_proto_id IS NOT NULL THEN
      v_phones := v_phones || ARRAY(
        SELECT normalize_phone(jsonb_array_elements_text(ow.phones))
        FROM open_workorders ow
        WHERE ow.protractor_contact_id = v_proto_id
          AND ow.phones IS NOT NULL
      );
      v_phones := v_phones || ARRAY(
        SELECT normalize_phone(x.ph)
        FROM open_workorders ow,
             LATERAL (VALUES (ow.primary_phone), (ow.secondary_phone)) AS x(ph)
        WHERE ow.protractor_contact_id = v_proto_id
      );
    END IF;
    v_resolved_via := 'contact_uuid';

  -- Priority 3: Protractor contact ID → contacts + open_workorders
  ELSIF p_protractor_id IS NOT NULL THEN
    SELECT 
      normalize_phone(ct.primary_phone),
      normalize_phone(ct.secondary_phone)
    INTO v_tmp_phone1, v_tmp_phone2
    FROM contacts ct
    WHERE ct.protractor_contact_id = p_protractor_id;

    IF v_tmp_phone1 IS NOT NULL THEN v_phones := v_phones || v_tmp_phone1; END IF;
    IF v_tmp_phone2 IS NOT NULL THEN v_phones := v_phones || v_tmp_phone2; END IF;

    v_phones := v_phones || ARRAY(
      SELECT normalize_phone(jsonb_array_elements_text(ow.phones))
      FROM open_workorders ow
      WHERE ow.protractor_contact_id = p_protractor_id
        AND ow.phones IS NOT NULL
    );
    v_phones := v_phones || ARRAY(
      SELECT normalize_phone(x.ph)
      FROM open_workorders ow,
           LATERAL (VALUES (ow.primary_phone), (ow.secondary_phone)) AS x(ph)
      WHERE ow.protractor_contact_id = p_protractor_id
    );

    v_phones := ARRAY(SELECT DISTINCT unnest FROM unnest(v_phones) WHERE unnest IS NOT NULL AND unnest != '');
    IF array_length(v_phones, 1) IS NULL THEN
      RETURN QUERY SELECT
        'diagnostic'::text, now(), NULL::text, NULL::text,
        format('Protractor contact ID not found: %s', p_protractor_id)::text,
        NULL::text, NULL::text, NULL::text, NULL::int, NULL::text,
        NULL::text, NULL::boolean, NULL::text, NULL::text, NULL::text,
        NULL::boolean, NULL::text, NULL::text, NULL::text, NULL::text,
        NULL::boolean, NULL::smallint,
        ''::text, 0, 0, p_days, 'protractor_id'::text;
      RETURN;
    END IF;
    v_resolved_via := 'protractor_id';

  -- Priority 4: Work order number → open_workorders → work_order_history
  ELSIF p_wo_number IS NOT NULL THEN

    SELECT ow.protractor_contact_id
    INTO v_proto_id
    FROM open_workorders ow
    WHERE ow.workorder_number = p_wo_number;

    IF FOUND THEN
      v_phones := ARRAY(
        SELECT normalize_phone(jsonb_array_elements_text(ow.phones))
        FROM open_workorders ow
        WHERE ow.workorder_number = p_wo_number AND ow.phones IS NOT NULL
      );
      v_phones := v_phones || ARRAY(
        SELECT normalize_phone(x.ph)
        FROM open_workorders ow,
             LATERAL (VALUES (ow.primary_phone), (ow.secondary_phone)) AS x(ph)
        WHERE ow.workorder_number = p_wo_number
      );

      IF v_proto_id IS NOT NULL THEN
        v_phones := v_phones || ARRAY(
          SELECT normalize_phone(x.ph)
          FROM contacts ct,
               LATERAL (VALUES (ct.primary_phone), (ct.secondary_phone)) AS x(ph)
          WHERE ct.protractor_contact_id = v_proto_id
        );
      END IF;
      v_resolved_via := 'wo_open';

    ELSE
      -- work_order_history.workorder_number is integer — must cast
      BEGIN
        v_wo_int := p_wo_number::int;
      EXCEPTION WHEN OTHERS THEN
        RETURN QUERY SELECT
          'diagnostic'::text, now(), NULL::text, NULL::text,
          format('Work order %s not found in open or closed work orders.', p_wo_number)::text,
          NULL::text, NULL::text, NULL::text, NULL::int, NULL::text,
          NULL::text, NULL::boolean, NULL::text, NULL::text, NULL::text,
          NULL::boolean, NULL::text, NULL::text, NULL::text, NULL::text,
          NULL::boolean, NULL::smallint,
          ''::text, 0, 0, p_days, NULL::text;
        RETURN;
      END;

      SELECT normalize_phone(woh.customer_phone), woh.customer_id
      INTO v_tmp_phone1, v_customer_id
      FROM work_order_history woh
      WHERE woh.workorder_number = v_wo_int
      LIMIT 1;

      IF NOT FOUND THEN
        RETURN QUERY SELECT
          'diagnostic'::text, now(), NULL::text, NULL::text,
          format('Work order %s not found in open or closed work orders.', p_wo_number)::text,
          NULL::text, NULL::text, NULL::text, NULL::int, NULL::text,
          NULL::text, NULL::boolean, NULL::text, NULL::text, NULL::text,
          NULL::boolean, NULL::text, NULL::text, NULL::text, NULL::text,
          NULL::boolean, NULL::smallint,
          ''::text, 0, 0, p_days, NULL::text;
        RETURN;
      END IF;

      IF v_tmp_phone1 IS NOT NULL THEN v_phones := v_phones || v_tmp_phone1; END IF;

      IF v_customer_id IS NOT NULL THEN
        v_phones := v_phones || ARRAY(
          SELECT normalize_phone(x.ph)
          FROM contacts ct,
               LATERAL (VALUES (ct.primary_phone), (ct.secondary_phone)) AS x(ph)
          WHERE ct.id = v_customer_id
        );
      END IF;
      v_resolved_via := 'wo_closed';
    END IF;

  ELSE
    RETURN QUERY SELECT
      'diagnostic'::text, now(), NULL::text, NULL::text,
      'No identifier provided. Pass a WO number, contact ID, protractor ID, or phone number.'::text,
      NULL::text, NULL::text, NULL::text, NULL::int, NULL::text,
      NULL::text, NULL::boolean, NULL::text, NULL::text, NULL::text,
      NULL::boolean, NULL::text, NULL::text, NULL::text, NULL::text,
      NULL::boolean, NULL::smallint,
      ''::text, 0, 0, p_days, NULL::text;
    RETURN;
  END IF;

  -- =================================================================
  -- STEP 1b: Clean and deduplicate resolved phones
  -- =================================================================
  v_phones := ARRAY(
    SELECT DISTINCT unnest 
    FROM unnest(v_phones) 
    WHERE unnest IS NOT NULL AND unnest != ''
  );

  IF array_length(v_phones, 1) IS NULL THEN
    RETURN QUERY SELECT
      'diagnostic'::text, now(), NULL::text, NULL::text,
      format('No valid phone numbers after normalization. Input: %s',
        COALESCE(p_phone, array_to_string(COALESCE(p_phones, '{}'), ', '), 'resolved from ' || v_resolved_via)
      )::text,
      NULL::text, NULL::text, NULL::text, NULL::int, NULL::text,
      NULL::text, NULL::boolean, NULL::text, NULL::text, NULL::text,
      NULL::boolean, NULL::text, NULL::text, NULL::text, NULL::text,
      NULL::boolean, NULL::smallint,
      ''::text, 0, 0, p_days, v_resolved_via;
    RETURN;
  END IF;

  v_phones_str := array_to_string(v_phones, ', ');

  -- =================================================================
  -- STEP 2: Count records (before limit) for metadata
  -- =================================================================
  SELECT count(*) INTO v_call_count
  FROM "Live_Call" c
  WHERE c.external_number_norm = ANY(v_phones)
    AND c.call_created_at >= v_cutoff;

  SELECT count(*) INTO v_sms_count
  FROM messages m
  WHERE m.contact_phone_e164 = ANY(v_phones)
    AND m.created_at >= v_cutoff;

  -- =================================================================
  -- STEP 3: Return results or "no comms" diagnostic
  -- =================================================================
  IF v_call_count = 0 AND v_sms_count = 0 THEN
    RETURN QUERY SELECT
      'diagnostic'::text, now(), NULL::text, NULL::text,
      format('No communication history in last %s days. Searched: %s (0 calls, 0 SMS)',
        p_days, v_phones_str
      )::text,
      NULL::text, NULL::text, NULL::text, NULL::int, NULL::text,
      NULL::text, NULL::boolean, NULL::text, NULL::text, NULL::text,
      NULL::boolean, NULL::text, NULL::text, NULL::text, NULL::text,
      NULL::boolean, NULL::smallint,
      v_phones_str, 0, 0, p_days, v_resolved_via;
    RETURN;
  END IF;

  RETURN QUERY
  SELECT * FROM (
    SELECT 
      'call'::text AS comm_type,
      c.call_created_at AS event_time,
      lower(c.direction) AS direction,
      c.external_number_norm AS phone_number,
      c.transcript AS content,
      COALESCE(
        NULLIF(c.claude_summary, ''),
        NULLIF(c.ai_summary, ''),
        'No summary available'
      ) AS summary,
      c.claude_summary,
      c.ai_summary AS goto_summary,
      EXTRACT(EPOCH FROM (c.call_ended_at - c.call_answered_at))::int AS duration_seconds,
      c.conversation_space_id AS source_id,
      c.staff_name,
      CASE 
        WHEN lower(c.direction) = 'inbound' AND (
          c.is_missed = true 
          OR c.call_answered_at IS NULL 
          OR c.call_outcome IN ('missed_voicemail', 'missed_abandoned', 'missed', 'no_answer')
        ) THEN true
        ELSE COALESCE(c.is_missed, false)
      END AS is_missed,
      c.call_outcome,
      c.call_category,
      c.concern_level,
      c.has_recording,
      c.ai_sentiment,
      c.business,
      COALESCE(c.matched_customer_name, c.caller_name) AS caller_name,
      c.resolution_status,
      c.needs_followup,
      c.quality_score,
      v_phones_str AS _phones_searched,
      v_call_count AS _call_count,
      v_sms_count AS _sms_count,
      p_days AS _days_searched,
      v_resolved_via AS _resolved_via
    FROM "Live_Call" c
    WHERE c.external_number_norm = ANY(v_phones)
      AND c.call_created_at >= v_cutoff

    UNION ALL

    SELECT 
      'sms'::text AS comm_type,
      m.created_at AS event_time,
      lower(m.direction) AS direction,
      m.contact_phone_e164 AS phone_number,
      m.body AS content,
      COALESCE(
        NULLIF(m.ai_summary, ''),
        'No summary available'
      ) AS summary,
      NULL::text AS claude_summary,
      m.ai_summary AS goto_summary,
      NULL::int AS duration_seconds,
      m.id::text AS source_id,
      NULL::text AS staff_name,
      false AS is_missed,
      NULL::text AS call_outcome,
      NULL::text AS call_category,
      NULL::text AS concern_level,
      NULL::boolean AS has_recording,
      NULL::text AS ai_sentiment,
      m.business,
      m.contact_name AS caller_name,
      NULL::text AS resolution_status,
      NULL::boolean AS needs_followup,
      NULL::smallint AS quality_score,
      v_phones_str AS _phones_searched,
      v_call_count AS _call_count,
      v_sms_count AS _sms_count,
      p_days AS _days_searched,
      v_resolved_via AS _resolved_via
    FROM messages m
    WHERE m.contact_phone_e164 = ANY(v_phones)
      AND m.created_at >= v_cutoff
  ) combined
  ORDER BY event_time DESC
  LIMIT p_limit;

END;
$$;
