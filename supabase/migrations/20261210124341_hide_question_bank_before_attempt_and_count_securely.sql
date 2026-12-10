CREATE OR REPLACE FUNCTION private.get_exam_question_count(p_exam_id uuid,p_category_ids uuid[])
RETURNS integer
LANGUAGE plpgsql STABLE SECURITY DEFINER
SET search_path TO 'pg_catalog','public','auth','private'
SET row_security TO 'off'
AS $function$
DECLARE
  v_exam public.exams%ROWTYPE;
  v_count integer;
BEGIN
  IF auth.uid() IS NULL THEN
    RAISE EXCEPTION 'Authentication required' USING errcode='42501';
  END IF;
  SELECT * INTO v_exam FROM public.exams WHERE id=p_exam_id;
  IF NOT FOUND OR NOT COALESCE(v_exam.published,false) OR COALESCE(v_exam.archived,false)
     OR COALESCE(v_exam.emergency_locked,false)
     OR (v_exam.starts_at IS NOT NULL AND now()<v_exam.starts_at)
     OR (v_exam.ends_at IS NOT NULL AND now()>v_exam.ends_at) THEN
    RAISE EXCEPTION 'Exam is not available' USING errcode='P0001';
  END IF;
  IF COALESCE(v_exam.private_exam,false)
     AND NOT EXISTS(SELECT 1 FROM public.exam_allowed_users au WHERE au.exam_id=p_exam_id AND au.user_id=auth.uid()) THEN
    RAISE EXCEPTION 'This is a private exam' USING errcode='42501';
  END IF;
  IF EXISTS(SELECT 1 FROM public.exam_attempts a WHERE a.exam_id=p_exam_id AND a.user_id=auth.uid()) THEN
    RAISE EXCEPTION 'An attempt already exists for this exam' USING errcode='P0001';
  END IF;
  IF COALESCE(cardinality(p_category_ids),0)=0 THEN
    RAISE EXCEPTION 'At least one category must be selected' USING errcode='P0001';
  END IF;
  IF EXISTS(
    SELECT 1 FROM unnest(p_category_ids) selected(category_id)
    WHERE NOT EXISTS(
      SELECT 1 FROM public.exam_category_settings s
      WHERE s.exam_id=p_exam_id AND s.category_id=selected.category_id
    )
  ) THEN
    RAISE EXCEPTION 'One or more selected categories are not configured for this exam' USING errcode='P0001';
  END IF;
  SELECT count(*)::integer INTO v_count
  FROM public.questions q
  WHERE q.exam_id=p_exam_id AND q.category_id=ANY(p_category_ids);
  RETURN LEAST(v_count,LEAST(COALESCE(NULLIF(v_exam.question_limit,0),10000),10000));
END;
$function$;
REVOKE ALL ON FUNCTION private.get_exam_question_count(uuid,uuid[]) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION private.get_exam_question_count(uuid,uuid[]) TO authenticated;

CREATE OR REPLACE FUNCTION public.get_exam_question_count(p_exam_id uuid,p_category_ids uuid[])
RETURNS integer
LANGUAGE sql STABLE SECURITY INVOKER
SET search_path TO 'public','private','pg_temp'
AS $function$
  SELECT private.get_exam_question_count(p_exam_id,p_category_ids);
$function$;
REVOKE ALL ON FUNCTION public.get_exam_question_count(uuid,uuid[]) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.get_exam_question_count(uuid,uuid[]) TO authenticated;

DROP POLICY IF EXISTS "questions published or assigned exam read" ON public.questions;
CREATE POLICY "questions published or assigned exam read"
ON public.questions FOR SELECT TO authenticated
USING (
  (SELECT private.is_admin())
  OR (SELECT private.can_access_attempt_question(questions.id,NULL,false))
);

DROP POLICY IF EXISTS "options published or assigned exam read" ON public.options;
CREATE POLICY "options published or assigned exam read"
ON public.options FOR SELECT TO authenticated
USING (
  (SELECT private.is_admin())
  OR (SELECT private.can_access_attempt_question(options.question_id,NULL,false))
);
