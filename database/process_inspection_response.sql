CREATE OR REPLACE FUNCTION public.process_inspection_response(p_wo_number text, p_response_content text)
RETURNS jsonb
LANGUAGE PLPGSQL
AS $function$
DECLARE
    v_json JSONB;
    v_content JSONB;
    v_sheets JSONB := '[]'::JSONB;
    v_dvi JSONB;
    v_cat JSONB;
    v_item JSONB;
    v_sheet_data JSONB;
    v_total_red INTEGER := 0;
    v_total_yellow INTEGER := 0;
    v_total_green INTEGER := 0;
    v_total_images INTEGER := 0;
    v_has_recommendations BOOLEAN := FALSE;
    v_first_completed TIMESTAMPTZ;
    v_last_sent TIMESTAMPTZ;
    v_last_viewed TIMESTAMPTZ;
    v_red INTEGER;
    v_yellow INTEGER;
    v_green INTEGER;
    v_images INTEGER;
    v_status TEXT;
    v_sheets_count INTEGER := 0;
BEGIN
    v_json := p_response_content::JSONB;
    
    -- Check for success response with content
    IF v_json->>'success' IS NULL OR (v_json->>'success')::INTEGER != 1 THEN
        RAISE WARNING 'Autoflow API returned no data for WO %: %', p_wo_number, v_json->>'message';
        RETURN jsonb_build_object(
            'status', 'error',
            'wo_number', p_wo_number,
            'message', 'API success != 1: ' || coalesce(v_json->>'message', 'no message')
        );
    END IF;
    
    v_content := v_json->'content';
    
    -- Check if content exists
    IF v_content IS NULL OR v_content->'dvis' IS NULL THEN
        RAISE WARNING 'No inspection content for WO %', p_wo_number;
        RETURN jsonb_build_object(
            'status', 'no_data',
            'wo_number', p_wo_number,
            'message', 'API returned no inspection content'
        );
    END IF;
    
    -- Process each DVI sheet
    FOR v_dvi IN SELECT * FROM jsonb_array_elements(v_content->'dvis')
    LOOP
        v_red := 0;
        v_yellow := 0;
        v_green := 0;
        v_images := 0;
        v_sheets_count := v_sheets_count + 1;
        
        -- Process categories and items
        FOR v_cat IN SELECT * FROM jsonb_array_elements(COALESCE(v_dvi->'dvi_category', '[]'::JSONB))
        LOOP
            FOR v_item IN SELECT * FROM jsonb_array_elements(COALESCE(v_cat->'dvi_items', '[]'::JSONB))
            LOOP
                -- Count by status (0=red, 1=yellow, 2=green)
                v_status := COALESCE(v_item->>'item_status', v_item->>'status', '');
                IF v_status = '0' THEN v_red := v_red + 1;
                ELSIF v_status = '1' THEN v_yellow := v_yellow + 1;
                ELSIF v_status = '2' THEN v_green := v_green + 1;
                END IF;
                
                -- Count images
                v_images := v_images + COALESCE(jsonb_array_length(v_item->'item_images'), 0);
                IF v_item->>'image' IS NOT NULL THEN 
                    v_images := v_images + 1; 
                END IF;
                
                -- Check for recommendations
                IF v_item->'item_recommendation' IS NOT NULL 
                   AND v_item->'item_recommendation' != 'null'::JSONB 
                   AND jsonb_array_length(v_item->'item_recommendation') > 0 THEN
                    v_has_recommendations := TRUE;
                END IF;
            END LOOP;
        END LOOP;
        
        -- Build sheet summary
        v_sheet_data := jsonb_build_object(
            'name', v_dvi->>'dvi_name',
            'completed_by', v_dvi->>'completed_by',
            'completed_at', v_dvi->>'completed_datetime',
            'sent_at', NULLIF(COALESCE(v_dvi->>'texted_on', v_dvi->>'emailed_on', v_dvi->>'dvi_sms_submit_date'), ''),
            'viewed_at', NULLIF(v_dvi->>'customer_viewed', ''),
            'red', v_red,
            'yellow', v_yellow,
            'green', v_green,
            'images', v_images
        );
        
        v_sheets := v_sheets || v_sheet_data;
        
        -- Accumulate totals
        v_total_red := v_total_red + v_red;
        v_total_yellow := v_total_yellow + v_yellow;
        v_total_green := v_total_green + v_green;
        v_total_images := v_total_images + v_images;
        
        -- Track timestamps
        IF v_dvi->>'completed_datetime' IS NOT NULL AND v_dvi->>'completed_datetime' != '' THEN
            IF v_first_completed IS NULL OR (v_dvi->>'completed_datetime')::TIMESTAMPTZ < v_first_completed THEN
                v_first_completed := (v_dvi->>'completed_datetime')::TIMESTAMPTZ;
            END IF;
        END IF;
        
        IF COALESCE(v_dvi->>'texted_on', v_dvi->>'emailed_on', '') != '' THEN
            IF v_last_sent IS NULL OR COALESCE((v_dvi->>'texted_on')::TIMESTAMPTZ, (v_dvi->>'emailed_on')::TIMESTAMPTZ) > v_last_sent THEN
                v_last_sent := COALESCE((v_dvi->>'texted_on')::TIMESTAMPTZ, (v_dvi->>'emailed_on')::TIMESTAMPTZ);
            END IF;
        END IF;
        
        IF v_dvi->>'customer_viewed' IS NOT NULL AND v_dvi->>'customer_viewed' != '' THEN
            IF v_last_viewed IS NULL OR (v_dvi->>'customer_viewed')::TIMESTAMPTZ > v_last_viewed THEN
                v_last_viewed := (v_dvi->>'customer_viewed')::TIMESTAMPTZ;
            END IF;
        END IF;
    END LOOP;
    
    -- Upsert to inspections
    INSERT INTO inspections (
        wo_number, raw_json, sheets,
        total_red, total_yellow, total_green, total_images, has_recommendations,
        first_completed_at, last_sent_at, last_viewed_at,
        fetched_at, updated_at
    ) VALUES (
        p_wo_number, v_content, v_sheets,
        v_total_red, v_total_yellow, v_total_green, v_total_images, v_has_recommendations,
        v_first_completed, v_last_sent, v_last_viewed,
        NOW(), NOW()
    )
    ON CONFLICT (wo_number) DO UPDATE SET
        raw_json = EXCLUDED.raw_json,
        sheets = EXCLUDED.sheets,
        total_red = EXCLUDED.total_red,
        total_yellow = EXCLUDED.total_yellow,
        total_green = EXCLUDED.total_green,
        total_images = EXCLUDED.total_images,
        has_recommendations = EXCLUDED.has_recommendations,
        first_completed_at = EXCLUDED.first_completed_at,
        last_sent_at = EXCLUDED.last_sent_at,
        last_viewed_at = EXCLUDED.last_viewed_at,
        fetched_at = NOW(),
        updated_at = NOW();

    -- Return structured result with DVI counts
    RETURN jsonb_build_object(
        'status', 'ok',
        'wo_number', p_wo_number,
        'sheets_count', v_sheets_count,
        'total_red', v_total_red,
        'total_yellow', v_total_yellow,
        'total_green', v_total_green,
        'total_images', v_total_images,
        'has_recommendations', v_has_recommendations
    );
        
END;
$function$;
