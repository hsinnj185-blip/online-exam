DO $$
DECLARE v_def text; v_old text := 'SELECT duration_minutes,published,archived,starts_at,ends_at'; v_new text := 'SELECT duration_minutes + time_extension_minutes,published,archived,starts_at,ends_at';
BEGIN
  v_def := pg_get_functiondef('public.grade_exam_attempt(uuid,uuid,jsonb)'::regprocedure);
  IF position(v_old in v_def)=0 THEN RAISE EXCEPTION 'Expected grading duration query was not found; no function changed'; END IF;
  EXECUTE replace(v_def,v_old,v_new);
END $$;