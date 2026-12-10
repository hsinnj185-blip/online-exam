CREATE OR REPLACE FUNCTION private.enforce_exam_access_window()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'public', 'auth', 'private', 'pg_temp'
 SET row_security TO 'off'
AS $function$
DECLARE
  v_published boolean;
  v_archived boolean;
  v_locked boolean;
  v_private boolean;
  v_limit integer;
  v_starts_at timestamptz;
  v_ends_at timestamptz;
  v_exam_id uuid;
  v_owner uuid;
  v_status text;
  v_question_exam_id uuid;
  v_request_role text;
  v_attempt_started_at timestamptz;
  v_duration integer;
  v_question_ids uuid[];
  v_question_limit integer;
  v_randomize_questions boolean;
  v_selected_category_ids uuid[];
  v_question_count integer;
BEGIN
  v_request_role := coalesce(current_setting('request.jwt.claim.role', true), '');

  IF tg_table_name = 'exam_attempts' THEN
    IF new.status <> 'in_progress' THEN RETURN new; END IF;
    v_exam_id := new.exam_id;
    SELECT published,archived,emergency_locked,private_exam,participant_limit,starts_at,ends_at,
           duration_minutes+time_extension_minutes,question_limit,randomize_questions
      INTO v_published,v_archived,v_locked,v_private,v_limit,v_starts_at,v_ends_at,v_duration,v_question_limit,v_randomize_questions
      FROM public.exams WHERE id=v_exam_id;
    IF NOT FOUND THEN
      RAISE EXCEPTION 'Exam is not available' USING errcode='P0001';
    END IF;

    IF tg_op='INSERT' THEN
      IF NOT coalesce(v_published,false) OR coalesce(v_archived,false) THEN
        RAISE EXCEPTION 'Exam is not available' USING errcode='P0001';
      END IF;
      IF coalesce(v_locked,false) THEN RAISE EXCEPTION 'Exam is temporarily locked by administrator' USING errcode='P0001'; END IF;
      IF v_starts_at IS NOT NULL AND now()<v_starts_at THEN RAISE EXCEPTION 'Exam has not started yet' USING errcode='P0001'; END IF;
      IF v_ends_at IS NOT NULL AND now()>v_ends_at THEN RAISE EXCEPTION 'Exam access window has ended' USING errcode='P0001'; END IF;
      IF v_private AND NOT EXISTS(SELECT 1 FROM public.exam_allowed_users au WHERE au.exam_id=v_exam_id AND au.user_id=new.user_id) THEN
        RAISE EXCEPTION 'This is a private exam' USING errcode='P0001';
      END IF;
      IF v_limit IS NOT NULL THEN
        PERFORM pg_advisory_xact_lock(hashtextextended('exam-capacity:'||v_exam_id::text,0));
        IF (SELECT count(*) FROM public.exam_attempts a WHERE a.exam_id=v_exam_id) >= v_limit THEN
          RAISE EXCEPTION 'Exam participant capacity has been reached' USING errcode='P0001';
        END IF;
      END IF;
      -- The client may choose configured categories, but it cannot choose or expand
      -- the question set. The database creates the authoritative randomized/limited set.
      IF jsonb_typeof(new.category_results)='object'
         AND jsonb_typeof(new.category_results->'selected_category_ids')='array' THEN
        BEGIN
          SELECT array_agg(DISTINCT value::uuid ORDER BY value::uuid)
            INTO v_selected_category_ids
            FROM jsonb_array_elements_text(new.category_results->'selected_category_ids') AS selected(value);
        EXCEPTION WHEN OTHERS THEN
          RAISE EXCEPTION 'Selected categories are invalid' USING errcode='P0001';
        END;
      ELSIF new.category_id IS NOT NULL THEN
        v_selected_category_ids:=ARRAY[new.category_id];
      ELSE
        RAISE EXCEPTION 'At least one exam category must be selected' USING errcode='P0001';
      END IF;
      IF COALESCE(cardinality(v_selected_category_ids),0)=0 THEN
        RAISE EXCEPTION 'At least one exam category must be selected' USING errcode='P0001';
      END IF;
      IF EXISTS (
        SELECT 1 FROM unnest(v_selected_category_ids) AS selected(category_id)
        WHERE NOT EXISTS (
          SELECT 1 FROM public.exam_category_settings s
          WHERE s.exam_id=v_exam_id AND s.category_id=selected.category_id
        )
      ) THEN
        RAISE EXCEPTION 'One or more selected categories are not configured for this exam' USING errcode='P0001';
      END IF;
      SELECT COALESCE(array_agg(chosen.id ORDER BY chosen.ordinal),ARRAY[]::uuid[])
        INTO v_question_ids
      FROM (
        SELECT q.id,
               row_number() OVER (
                 ORDER BY CASE WHEN v_randomize_questions THEN random() END NULLS LAST,
                          q.sort_order,q.created_at,q.id
               ) AS ordinal
        FROM public.questions q
        WHERE q.exam_id=v_exam_id AND q.category_id=ANY(v_selected_category_ids)
      ) chosen
      WHERE chosen.ordinal<=LEAST(COALESCE(NULLIF(v_question_limit,0),10000),10000);
      IF COALESCE(cardinality(v_question_ids),0)=0 THEN
        RAISE EXCEPTION 'No questions are configured for the selected categories' USING errcode='P0001';
      END IF;
      SELECT count(*) INTO v_question_count
      FROM unnest(v_question_ids) AS chosen(question_id)
      WHERE (SELECT count(*) FROM public.options o WHERE o.question_id=chosen.question_id)<>4;
      IF v_question_count>0 THEN
        RAISE EXCEPTION 'One or more selected questions do not have exactly four options' USING errcode='P0001';
      END IF;
      new.question_ids:=v_question_ids;
      new.category_results:=jsonb_build_object(
        'selected_category_ids',to_jsonb(v_selected_category_ids),
        'selected_question_ids',to_jsonb(v_question_ids)
      );
      new.started_at:=now();
    ELSE
      IF v_request_role<>'service_role' AND NOT private.is_admin() AND old.user_id IS DISTINCT FROM auth.uid() THEN
        RAISE EXCEPTION 'Attempt is not writable' USING errcode='P0001';
      END IF;
      v_attempt_started_at:=old.started_at;
      -- Updates to an already-created attempt remain valid through archive/unpublish
      -- and schedule close, but never beyond that attempt's own deadline.
      IF now()>=v_attempt_started_at+make_interval(mins=>v_duration) THEN
        RAISE EXCEPTION 'Attempt can no longer be resumed' USING errcode='P0001';
      END IF;
      new.started_at:=old.started_at;
    END IF;
    new.last_seen_at:=now();
    RETURN new;

  ELSIF tg_table_name='attempt_answers' THEN
    SELECT a.user_id,a.status,a.exam_id,a.started_at,a.question_ids
      INTO v_owner,v_status,v_exam_id,v_attempt_started_at,v_question_ids
      FROM public.exam_attempts a WHERE a.id=new.attempt_id;
    IF NOT FOUND OR (v_request_role<>'service_role' AND v_owner IS DISTINCT FROM auth.uid()) OR v_status<>'in_progress' THEN
      RAISE EXCEPTION 'Attempt is not writable' USING errcode='P0001';
    END IF;

    SELECT (e.duration_minutes+e.time_extension_minutes)
      INTO v_duration
      FROM public.exams e WHERE e.id=v_exam_id;
    -- The attempt passed the access-window checks at INSERT time. Keep its saved
    -- answers writable until its personal deadline, even if the exam is later
    -- unpublished, archived, or its entry window closes.
    IF NOT FOUND OR now()>=v_attempt_started_at+make_interval(mins=>v_duration) THEN
      RAISE EXCEPTION 'Attempt timer has expired' USING errcode='P0001';
    END IF;

    SELECT exam_id INTO v_question_exam_id FROM public.questions WHERE id=new.question_id;
    IF NOT FOUND OR v_question_exam_id<>v_exam_id THEN
      RAISE EXCEPTION 'Question does not belong to this exam' USING errcode='P0001';
    END IF;
    IF cardinality(v_question_ids)>0 AND NOT (new.question_id=ANY(v_question_ids)) THEN
      RAISE EXCEPTION 'Question is not part of this attempt' USING errcode='P0001';
    END IF;
    IF new.selected_option_id IS NOT NULL AND NOT EXISTS(SELECT 1 FROM public.options o WHERE o.id=new.selected_option_id AND o.question_id=new.question_id) THEN
      RAISE EXCEPTION 'Selected option is invalid' USING errcode='P0001';
    END IF;
    RETURN new;
  END IF;
  RETURN new;
END;
$function$
;
