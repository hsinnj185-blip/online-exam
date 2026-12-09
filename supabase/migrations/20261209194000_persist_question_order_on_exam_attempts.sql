alter table public.exam_attempts add column if not exists question_ids uuid[] not null default '{}'::uuid[];
DO $$
DECLARE v_def text; v_old text; v_new text;
BEGIN
  v_def:=pg_get_functiondef('public.grade_exam_attempt(uuid,uuid,jsonb)'::regprocedure);
  v_old:='v_selected_questions := COALESCE(v_attempt.category_results->''selected_question_ids'',''[]''::jsonb);';
  v_new:='v_selected_questions := CASE WHEN cardinality(v_attempt.question_ids)>0 THEN to_jsonb(v_attempt.question_ids) ELSE COALESCE(v_attempt.category_results->''selected_question_ids'',''[]''::jsonb) END;';
  IF position(v_old in v_def)=0 THEN RAISE EXCEPTION 'Selected question metadata assignment not found'; END IF;
  EXECUTE replace(v_def,v_old,v_new);
END $$;