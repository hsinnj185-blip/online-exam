DO $$
DECLARE
  v_def text;
  v_old text;
  v_new text;
BEGIN
  v_def:=pg_get_functiondef('public.grade_exam_attempt(uuid,uuid,jsonb)'::regprocedure);
  v_old:='v_selected_categories jsonb := ''[]''::jsonb;';
  v_new:='v_selected_categories jsonb := ''[]''::jsonb; v_selected_questions jsonb := ''[]''::jsonb;';
  IF position(v_old in v_def)=0 THEN RAISE EXCEPTION 'Selected-category declaration not found'; END IF;
  v_def:=replace(v_def,v_old,v_new);

  v_old:='v_selected_categories := COALESCE(v_attempt.category_results->''selected_category_ids'',''[]''::jsonb);';
  v_new:=v_old||E'\n  v_selected_questions := COALESCE(v_attempt.category_results->''selected_question_ids'',''[]''::jsonb);\n  IF jsonb_typeof(v_selected_questions) <> ''array'' THEN RAISE EXCEPTION ''Invalid question selection''; END IF;';
  IF position(v_old in v_def)=0 THEN RAISE EXCEPTION 'Selected-category assignment not found'; END IF;
  v_def:=replace(v_def,v_old,v_new);

  v_old:='AND (jsonb_array_length(v_selected_categories)=0 OR q.category_id IN (SELECT value::uuid FROM jsonb_array_elements_text(v_selected_categories)))';
  v_new:=v_old||' AND (jsonb_array_length(v_selected_questions)=0 OR q.id IN (SELECT value::uuid FROM jsonb_array_elements_text(v_selected_questions)))';
  IF position(v_old in v_def)=0 THEN RAISE EXCEPTION 'Question filter not found'; END IF;
  v_def:=replace(v_def,v_old,v_new);

  v_old:=E'    IF v_option IS NOT NULL THEN\n      v_answered:=v_answered+1;\n      v_max:=v_max+v_q.points;';
  v_new:=E'    v_max:=v_max+v_q.points;\n    IF v_option IS NOT NULL THEN\n      v_answered:=v_answered+1;';
  IF position(v_old in v_def)=0 THEN RAISE EXCEPTION 'Maximum score block not found'; END IF;
  v_def:=replace(v_def,v_old,v_new);

  v_old:='SUM(CASE WHEN aa.selected_option_id IS NOT NULL THEN q.points ELSE 0 END)::numeric AS category_max';
  v_new:='SUM(q.points)::numeric AS category_max';
  IF position(v_old in v_def)=0 THEN RAISE EXCEPTION 'Category maximum expression not found'; END IF;
  v_def:=replace(v_def,v_old,v_new);

  EXECUTE v_def;
END $$;