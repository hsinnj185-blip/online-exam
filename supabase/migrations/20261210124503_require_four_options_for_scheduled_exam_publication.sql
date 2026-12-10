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
          OR NOT EXISTS(SELECT 1 FROM public.answer_keys ak WHERE ak.question_id=q.id)
          OR (SELECT count(*) FROM public.options o WHERE o.question_id=q.id)<>4)
    );
  GET DIAGNOSTICS v_published_count=ROW_COUNT;
  RETURN v_published_count+v_graded_count;
END;
$function$
;
