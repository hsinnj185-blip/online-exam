-- Production migration for active attempt continuity, safe answer review, and server-side expiry grading.
CREATE OR REPLACE FUNCTION private.can_access_attempt_question(p_question_id uuid, p_attempt_id uuid DEFAULT NULL::uuid, p_for_write boolean DEFAULT false)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'public', 'auth', 'private'
 SET row_security TO 'off'
AS $function$
  SELECT auth.uid() IS NOT NULL AND EXISTS (
    SELECT 1 FROM public.questions q
    JOIN public.exam_attempts a ON a.exam_id=q.exam_id AND a.user_id=auth.uid()
    JOIN public.exams e ON e.id=a.exam_id
    WHERE q.id=p_question_id
      AND (p_attempt_id IS NULL OR a.id=p_attempt_id)
      AND (COALESCE(cardinality(a.question_ids),0)=0 OR p_question_id=ANY(a.question_ids))
      AND (
        (a.status='in_progress'
          AND now()<=a.started_at+make_interval(mins=>COALESCE(e.duration_minutes,0)+COALESCE(e.time_extension_minutes,0))
          AND (NOT p_for_write OR a.id=p_attempt_id))
        OR
        (NOT p_for_write AND a.status='submitted'
          AND now()>=a.started_at+make_interval(mins=>COALESCE(e.duration_minutes,0)+COALESCE(e.time_extension_minutes,0)))
      )
  );
$function$
;
REVOKE ALL ON FUNCTION private.can_access_attempt_question(uuid,uuid,boolean) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION private.can_access_attempt_question(uuid,uuid,boolean) TO authenticated,service_role;

DROP POLICY IF EXISTS "published public or assigned exams read" ON public.exams;
CREATE POLICY "published public or assigned exams read" ON public.exams FOR SELECT TO authenticated
USING ((SELECT private.is_admin())
 OR (published=true AND COALESCE(archived,false)=false AND (COALESCE(private_exam,false)=false OR EXISTS(SELECT 1 FROM public.exam_allowed_users au WHERE au.exam_id=exams.id AND au.user_id=(SELECT auth.uid()))))
 OR EXISTS(SELECT 1 FROM public.exam_attempts a WHERE a.exam_id=exams.id AND a.user_id=(SELECT auth.uid())));

DROP POLICY IF EXISTS "questions published or assigned exam read" ON public.questions;
CREATE POLICY "questions published or assigned exam read" ON public.questions FOR SELECT TO authenticated
USING ((SELECT private.is_admin())
 OR EXISTS(SELECT 1 FROM public.exams e WHERE e.id=questions.exam_id AND e.published=true AND NOT COALESCE(e.archived,false)
   AND (e.starts_at IS NULL OR now()>=e.starts_at) AND (e.ends_at IS NULL OR now()<=e.ends_at)
   AND (NOT COALESCE(e.private_exam,false) OR EXISTS(SELECT 1 FROM public.exam_allowed_users au WHERE au.exam_id=e.id AND au.user_id=(SELECT auth.uid()))))
 OR (SELECT private.can_access_attempt_question(questions.id,NULL,false)));

DROP POLICY IF EXISTS "options published or assigned exam read" ON public.options;
CREATE POLICY "options published or assigned exam read" ON public.options FOR SELECT TO authenticated
USING ((SELECT private.is_admin())
 OR EXISTS(SELECT 1 FROM public.questions q JOIN public.exams e ON e.id=q.exam_id WHERE q.id=options.question_id
   AND e.published=true AND NOT COALESCE(e.archived,false)
   AND (e.starts_at IS NULL OR now()>=e.starts_at) AND (e.ends_at IS NULL OR now()<=e.ends_at)
   AND (NOT COALESCE(e.private_exam,false) OR EXISTS(SELECT 1 FROM public.exam_allowed_users au WHERE au.exam_id=e.id AND au.user_id=(SELECT auth.uid()))))
 OR (SELECT private.can_access_attempt_question(options.question_id,NULL,false)));

DROP POLICY IF EXISTS "own answers insert before submit" ON public.attempt_answers;
CREATE POLICY "own answers insert before submit" ON public.attempt_answers FOR INSERT TO authenticated
WITH CHECK ((SELECT private.can_access_attempt_question(question_id,attempt_id,true)));
DROP POLICY IF EXISTS "own answers update before submit" ON public.attempt_answers;
CREATE POLICY "own answers update before submit" ON public.attempt_answers FOR UPDATE TO authenticated
USING ((SELECT private.can_access_attempt_question(question_id,attempt_id,true)))
WITH CHECK ((SELECT private.can_access_attempt_question(question_id,attempt_id,true)));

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
CREATE OR REPLACE FUNCTION public.grade_exam_attempt(p_attempt_id uuid, p_user_id uuid, p_answers jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_attempt public.exam_attempts%rowtype;
  v_duration integer;
  v_q record;
  v_item jsonb;
  v_option uuid;
  v_score numeric := 0;
  v_max numeric := 0;
  v_total integer := 0;
  v_correct integer := 0;
  v_wrong integer := 0;
  v_answered integer := 0;
  v_categories jsonb := '[]'::jsonb;
  v_selected_categories jsonb := '[]'::jsonb; v_selected_questions jsonb := '[]'::jsonb;
  v_time_expired boolean := false;
BEGIN
  IF p_user_id IS NULL OR p_attempt_id IS NULL THEN RAISE EXCEPTION 'Invalid attempt'; END IF;
  IF jsonb_typeof(p_answers) <> 'array' OR jsonb_array_length(p_answers) > 10000 THEN RAISE EXCEPTION 'Invalid answers'; END IF;
  SELECT * INTO v_attempt FROM public.exam_attempts WHERE id=p_attempt_id FOR UPDATE;
  IF NOT FOUND OR v_attempt.user_id <> p_user_id THEN RAISE EXCEPTION 'Attempt not found'; END IF;
  IF v_attempt.status <> 'in_progress' THEN RAISE EXCEPTION 'Attempt already submitted'; END IF;

  v_selected_categories := COALESCE(v_attempt.category_results->'selected_category_ids','[]'::jsonb);
  v_selected_questions := CASE WHEN cardinality(v_attempt.question_ids)>0 THEN to_jsonb(v_attempt.question_ids) ELSE COALESCE(v_attempt.category_results->'selected_question_ids','[]'::jsonb) END;
  IF jsonb_typeof(v_selected_questions) <> 'array' THEN RAISE EXCEPTION 'Invalid question selection'; END IF;
  IF jsonb_typeof(v_selected_categories) <> 'array' THEN RAISE EXCEPTION 'Invalid category selection'; END IF;

  SELECT COALESCE(duration_minutes,0)+COALESCE(time_extension_minutes,0)
    INTO v_duration
    FROM public.exams WHERE id=v_attempt.exam_id;
  IF NOT FOUND OR COALESCE(v_duration,0)<=0 THEN RAISE EXCEPTION 'Exam configuration not found'; END IF;
  -- An attempt was validated when it was created. Publishing/archiving or closing
  -- the exam later must not invalidate that participant's already-started attempt.
  v_time_expired := now()>=v_attempt.started_at+make_interval(mins=>v_duration);

  IF jsonb_array_length(v_selected_categories)>0 AND EXISTS (
    SELECT 1 FROM jsonb_array_elements_text(v_selected_categories) chosen(category_id)
    WHERE NOT EXISTS (
      SELECT 1 FROM public.exam_category_settings s
      WHERE s.exam_id=v_attempt.exam_id AND s.category_id=chosen.category_id::uuid
    )
  ) THEN RAISE EXCEPTION 'Invalid category selection'; END IF;

  SELECT count(*) INTO v_total FROM public.questions q
    WHERE q.exam_id=v_attempt.exam_id
      AND (v_attempt.category_id IS NULL OR q.category_id=v_attempt.category_id)
      AND (jsonb_array_length(v_selected_categories)=0 OR q.category_id IN (SELECT value::uuid FROM jsonb_array_elements_text(v_selected_categories))) AND (jsonb_array_length(v_selected_questions)=0 OR q.id IN (SELECT value::uuid FROM jsonb_array_elements_text(v_selected_questions)));
  IF v_total=0 THEN RAISE EXCEPTION 'Exam has no questions'; END IF;

  FOR v_q IN SELECT q.id,q.points FROM public.questions q
    WHERE q.exam_id=v_attempt.exam_id
      AND (v_attempt.category_id IS NULL OR q.category_id=v_attempt.category_id)
      AND (jsonb_array_length(v_selected_categories)=0 OR q.category_id IN (SELECT value::uuid FROM jsonb_array_elements_text(v_selected_categories))) AND (jsonb_array_length(v_selected_questions)=0 OR q.id IN (SELECT value::uuid FROM jsonb_array_elements_text(v_selected_questions)))
    ORDER BY q.sort_order,q.id
  LOOP
    v_option:=NULL;
    IF v_time_expired THEN
      SELECT aa.selected_option_id INTO v_option
      FROM public.attempt_answers aa WHERE aa.attempt_id=p_attempt_id AND aa.question_id=v_q.id;
    ELSE
      FOR v_item IN SELECT value FROM jsonb_array_elements(p_answers) LOOP
        IF v_item->>'question_id'=v_q.id::text THEN
          IF COALESCE(v_item->>'selected_option_id','') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' THEN
            v_option:=(v_item->>'selected_option_id')::uuid;
          END IF;
          EXIT;
        END IF;
      END LOOP;
      IF v_option IS NOT NULL AND NOT EXISTS(SELECT 1 FROM public.options WHERE id=v_option AND question_id=v_q.id) THEN v_option:=NULL; END IF;
      INSERT INTO public.attempt_answers(attempt_id,question_id,selected_option_id)
        VALUES(p_attempt_id,v_q.id,v_option)
        ON CONFLICT(attempt_id,question_id) DO UPDATE SET selected_option_id=excluded.selected_option_id;
    END IF;

    v_max:=v_max+v_q.points;
    IF v_option IS NOT NULL THEN
      v_answered:=v_answered+1;
      IF EXISTS(SELECT 1 FROM public.answer_keys WHERE question_id=v_q.id AND correct_option_id=v_option) THEN
        v_score:=v_score+v_q.points;v_correct:=v_correct+1;
      ELSE
        v_wrong:=v_wrong+1;
      END IF;
    END IF;
  END LOOP;
  v_score:=v_score-floor(v_wrong/3.0);

  SELECT COALESCE(jsonb_agg(jsonb_build_object(
    'category_id',x.category_id,
    'category_name',x.category_name,
    'score',x.category_score,
    'max_score',x.category_max,
    'correct_count',x.correct_count,
    'incorrect_count',x.wrong_count,
    'unanswered_count',x.total_count-x.answered_count,
    'total_questions',x.total_count,
    'percentage',CASE WHEN x.category_max>0 THEN round((x.category_score/x.category_max)*100,2) ELSE 0 END
  ) ORDER BY x.category_name),'[]'::jsonb)
  INTO v_categories
  FROM (
    SELECT q.category_id,COALESCE(c.name,'بدون دسته‌بندی') AS category_name,
      SUM(q.points)::numeric AS category_max,
      (SUM(CASE WHEN aa.selected_option_id=ak.correct_option_id THEN q.points ELSE 0 END)
       - floor((COUNT(*) FILTER(WHERE aa.selected_option_id IS NOT NULL AND aa.selected_option_id<>ak.correct_option_id))/3.0))::numeric AS category_score,
      COUNT(*) FILTER(WHERE aa.selected_option_id=ak.correct_option_id)::integer AS correct_count,
      COUNT(*) FILTER(WHERE aa.selected_option_id IS NOT NULL AND aa.selected_option_id<>ak.correct_option_id)::integer AS wrong_count,
      COUNT(*)::integer AS total_count,
      COUNT(*) FILTER(WHERE aa.selected_option_id IS NOT NULL)::integer AS answered_count
    FROM public.questions q
    LEFT JOIN public.exam_categories c ON c.id=q.category_id
    LEFT JOIN public.attempt_answers aa ON aa.attempt_id=p_attempt_id AND aa.question_id=q.id
    LEFT JOIN public.answer_keys ak ON ak.question_id=q.id
    WHERE q.exam_id=v_attempt.exam_id
      AND (v_attempt.category_id IS NULL OR q.category_id=v_attempt.category_id)
      AND (jsonb_array_length(v_selected_categories)=0 OR q.category_id IN (SELECT value::uuid FROM jsonb_array_elements_text(v_selected_categories))) AND (jsonb_array_length(v_selected_questions)=0 OR q.id IN (SELECT value::uuid FROM jsonb_array_elements_text(v_selected_questions)))
    GROUP BY q.category_id,c.name
    HAVING COUNT(*) FILTER(WHERE aa.selected_option_id IS NOT NULL)>0
  ) x;

  UPDATE public.exam_attempts SET status='submitted',submitted_at=now(),score=v_score,max_score=v_max,category_results=v_categories WHERE id=p_attempt_id;
  RETURN jsonb_build_object(
    'score',v_score,'max_score',v_max,'correct_count',v_correct,'incorrect_count',v_wrong,
    'unanswered_count',v_total-v_answered,'total_questions',v_total,'answered_count',v_answered,
    'percentage',CASE WHEN v_max>0 THEN round(v_score/v_max*100,2) ELSE 0 END,
    'category_breakdown',v_categories
  );
END;
$function$
;
CREATE OR REPLACE FUNCTION private.publish_due_exams()
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'private', 'pg_temp'
AS $function$
DECLARE
  v_published_count integer := 0;
  v_graded_count integer := 0;
  v_attempt record;
BEGIN
  FOR v_attempt IN
    SELECT a.id,a.user_id FROM public.exam_attempts a
    JOIN public.exams e ON e.id=a.exam_id
    WHERE a.status='in_progress'
      AND now()>=a.started_at+make_interval(mins=>COALESCE(e.duration_minutes,0)+COALESCE(e.time_extension_minutes,0))
    ORDER BY a.started_at LIMIT 500 FOR UPDATE OF a SKIP LOCKED
  LOOP
    BEGIN
      PERFORM public.grade_exam_attempt(v_attempt.id,v_attempt.user_id,'[]'::jsonb);
      v_graded_count:=v_graded_count+1;
    EXCEPTION WHEN OTHERS THEN
      RAISE WARNING 'Auto-submit failed for expired attempt %: %',v_attempt.id,SQLERRM;
    END;
  END LOOP;

  UPDATE public.exams e SET published=true
  WHERE e.published=false AND COALESCE(e.archived,false)=false
    AND e.publish_at IS NOT NULL AND e.publish_at<=now()
    AND EXISTS(SELECT 1 FROM public.questions q WHERE q.exam_id=e.id)
    AND NOT EXISTS(
      SELECT 1 FROM public.questions q WHERE q.exam_id=e.id
        AND (q.category_id IS NULL
          OR NOT EXISTS(SELECT 1 FROM public.exam_category_settings s WHERE s.exam_id=e.id AND s.category_id=q.category_id)
          OR NOT EXISTS(SELECT 1 FROM public.answer_keys ak WHERE ak.question_id=q.id))
    );
  GET DIAGNOSTICS v_published_count=ROW_COUNT;
  RETURN v_published_count+v_graded_count;
END;
$function$
;

ALTER TABLE public.exam_activity_logs DROP CONSTRAINT IF EXISTS exam_activity_logs_event_type_check;
ALTER TABLE public.exam_activity_logs ADD CONSTRAINT exam_activity_logs_event_type_check
CHECK (event_type = ANY (ARRAY['login','logout','exam_started','exam_submitted','heartbeat','exam_locked','exam_unlocked','time_extended','settings_changed','publication_changed','backup_created','backup_restored','admin_password_reset']::text[]));
