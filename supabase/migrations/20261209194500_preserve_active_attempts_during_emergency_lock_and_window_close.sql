CREATE OR REPLACE FUNCTION private.enforce_exam_access_window()
RETURNS trigger
LANGUAGE plpgsql
SET search_path TO 'public', 'private', 'pg_temp'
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
BEGIN
  v_request_role := coalesce(current_setting('request.jwt.claim.role', true), '');

  IF tg_table_name = 'exam_attempts' THEN
    IF new.status <> 'in_progress' THEN RETURN new; END IF;
    v_exam_id := new.exam_id;
    SELECT published,archived,emergency_locked,private_exam,participant_limit,starts_at,ends_at,
           duration_minutes+time_extension_minutes
      INTO v_published,v_archived,v_locked,v_private,v_limit,v_starts_at,v_ends_at,v_duration
      FROM public.exams WHERE id=v_exam_id;
    IF NOT FOUND OR NOT coalesce(v_published,false) OR coalesce(v_archived,false) THEN
      RAISE EXCEPTION 'Exam is not available' USING errcode='P0001';
    END IF;

    IF tg_op='INSERT' THEN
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
      new.started_at:=now();
    ELSE
      v_attempt_started_at:=old.started_at;
      IF (v_starts_at IS NOT NULL AND v_attempt_started_at<v_starts_at)
         OR (v_ends_at IS NOT NULL AND v_attempt_started_at>v_ends_at)
         OR now()>v_attempt_started_at+make_interval(mins=>v_duration) THEN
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
    IF NOT FOUND OR (v_request_role<>'service_role' AND current_user<>'postgres' AND v_owner IS DISTINCT FROM auth.uid()) OR v_status<>'in_progress' THEN
      RAISE EXCEPTION 'Attempt is not writable' USING errcode='P0001';
    END IF;

    SELECT e.published,e.archived,e.starts_at,e.ends_at,(e.duration_minutes+e.time_extension_minutes)
      INTO v_published,v_archived,v_starts_at,v_ends_at,v_duration
      FROM public.exams e WHERE e.id=v_exam_id;
    IF NOT FOUND OR NOT coalesce(v_published,false) OR coalesce(v_archived,false)
       OR (v_starts_at IS NOT NULL AND v_attempt_started_at<v_starts_at)
       OR (v_ends_at IS NOT NULL AND v_attempt_started_at>v_ends_at)
       OR now()>v_attempt_started_at+make_interval(mins=>v_duration) THEN
      RAISE EXCEPTION 'Exam access window or attempt timer has expired' USING errcode='P0001';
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
$function$;