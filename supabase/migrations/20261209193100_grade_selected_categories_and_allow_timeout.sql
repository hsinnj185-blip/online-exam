CREATE OR REPLACE FUNCTION public.grade_exam_attempt(p_attempt_id uuid, p_user_id uuid, p_answers jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
DECLARE
  v_attempt public.exam_attempts%rowtype;
  v_duration integer;
  v_published boolean;
  v_archived boolean;
  v_starts timestamptz;
  v_ends timestamptz;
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
  v_selected_categories jsonb := '[]'::jsonb;
  v_time_expired boolean := false;
BEGIN
  IF p_user_id IS NULL OR p_attempt_id IS NULL THEN RAISE EXCEPTION 'Invalid attempt'; END IF;
  IF jsonb_typeof(p_answers) <> 'array' OR jsonb_array_length(p_answers) > 1000 THEN RAISE EXCEPTION 'Invalid answers'; END IF;
  SELECT * INTO v_attempt FROM public.exam_attempts WHERE id=p_attempt_id FOR UPDATE;
  IF NOT FOUND OR v_attempt.user_id <> p_user_id THEN RAISE EXCEPTION 'Attempt not found'; END IF;
  IF v_attempt.status <> 'in_progress' THEN RAISE EXCEPTION 'Attempt already submitted'; END IF;

  v_selected_categories := COALESCE(v_attempt.category_results->'selected_category_ids','[]'::jsonb);
  IF jsonb_typeof(v_selected_categories) <> 'array' THEN RAISE EXCEPTION 'Invalid category selection'; END IF;

  SELECT duration_minutes,published,archived,starts_at,ends_at
    INTO v_duration,v_published,v_archived,v_starts,v_ends
    FROM public.exams WHERE id=v_attempt.exam_id;
  IF NOT COALESCE(v_published,false) OR COALESCE(v_archived,false) THEN RAISE EXCEPTION 'Exam is not available'; END IF;
  IF v_starts IS NOT NULL AND now()<v_starts THEN RAISE EXCEPTION 'Exam is not available yet'; END IF;
  IF v_ends IS NOT NULL AND v_attempt.started_at>v_ends THEN RAISE EXCEPTION 'Exam is not available'; END IF;
  v_time_expired := now()>v_attempt.started_at+make_interval(mins=>v_duration);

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
      AND (jsonb_array_length(v_selected_categories)=0 OR q.category_id IN (SELECT value::uuid FROM jsonb_array_elements_text(v_selected_categories)));
  IF v_total=0 THEN RAISE EXCEPTION 'Exam has no questions'; END IF;

  FOR v_q IN SELECT q.id,q.points FROM public.questions q
    WHERE q.exam_id=v_attempt.exam_id
      AND (v_attempt.category_id IS NULL OR q.category_id=v_attempt.category_id)
      AND (jsonb_array_length(v_selected_categories)=0 OR q.category_id IN (SELECT value::uuid FROM jsonb_array_elements_text(v_selected_categories)))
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

    IF v_option IS NOT NULL THEN
      v_answered:=v_answered+1;
      v_max:=v_max+v_q.points;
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
      SUM(CASE WHEN aa.selected_option_id IS NOT NULL THEN q.points ELSE 0 END)::numeric AS category_max,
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
      AND (jsonb_array_length(v_selected_categories)=0 OR q.category_id IN (SELECT value::uuid FROM jsonb_array_elements_text(v_selected_categories)))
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
