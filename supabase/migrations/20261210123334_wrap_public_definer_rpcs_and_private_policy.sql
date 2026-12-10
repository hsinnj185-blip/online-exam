-- Keep exposed RPC wrappers invoker-safe; elevated implementation stays in the private schema.
CREATE OR REPLACE FUNCTION private.get_exam_answer_keys_for_attempt(p_attempt_id uuid)
 RETURNS TABLE(question_id uuid, correct_option_id uuid)
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'private', 'pg_temp'
AS $function$
DECLARE
  v_exam_id uuid;
  v_owner uuid;
  v_status text;
  v_visible_at timestamptz;
  v_question_ids uuid[];
  v_started_at timestamptz;
  v_duration_minutes integer;
BEGIN
  IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Authentication required'; END IF;

  SELECT a.exam_id,a.user_id,a.status,e.show_correct_answers_at,a.question_ids,
         a.started_at,COALESCE(e.duration_minutes,0)+COALESCE(e.time_extension_minutes,0)
    INTO v_exam_id,v_owner,v_status,v_visible_at,v_question_ids,
         v_started_at,v_duration_minutes
  FROM public.exam_attempts a
  JOIN public.exams e ON e.id=a.exam_id
  WHERE a.id=p_attempt_id;

  IF NOT FOUND OR v_status<>'submitted' THEN
    RAISE EXCEPTION 'Submitted attempt not found';
  END IF;
  IF v_owner<>auth.uid() AND NOT private.is_admin() THEN
    RAISE EXCEPTION 'Not authorized';
  END IF;

  IF v_owner=auth.uid() AND NOT private.is_admin() AND
     (v_started_at IS NULL OR v_duration_minutes<=0 OR
      now()<v_started_at+make_interval(mins=>v_duration_minutes)) THEN
    RAISE EXCEPTION 'Attempt timer has not ended';
  END IF;

  IF v_owner=auth.uid() AND NOT private.is_admin() AND
     v_visible_at IS NOT NULL AND now()<v_visible_at THEN
    RAISE EXCEPTION 'Correct answers are not available yet';
  END IF;

  RETURN QUERY
    SELECT ak.question_id,ak.correct_option_id
    FROM public.answer_keys ak
    JOIN public.questions q ON q.id=ak.question_id
    WHERE q.exam_id=v_exam_id
      AND (cardinality(v_question_ids)=0 OR q.id=ANY(v_question_ids));
END;
$function$
;
REVOKE ALL ON FUNCTION private.get_exam_answer_keys_for_attempt(uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION private.get_exam_answer_keys_for_attempt(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION private.heartbeat_exam_attempt(p_attempt_id uuid)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'pg_temp'
AS $function$
begin
  update public.exam_attempts
  set last_seen_at = now()
  where id = p_attempt_id
    and user_id = auth.uid()
    and status = 'in_progress';
  return found;
end;
$function$
;
REVOKE ALL ON FUNCTION private.heartbeat_exam_attempt(uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION private.heartbeat_exam_attempt(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.get_exam_answer_keys_for_attempt(p_attempt_id uuid)
RETURNS TABLE(question_id uuid,correct_option_id uuid)
LANGUAGE sql STABLE SECURITY INVOKER
SET search_path TO 'public','private','pg_temp'
AS $function$
  SELECT * FROM private.get_exam_answer_keys_for_attempt(p_attempt_id);
$function$;
REVOKE ALL ON FUNCTION public.get_exam_answer_keys_for_attempt(uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.get_exam_answer_keys_for_attempt(uuid) TO authenticated;

CREATE OR REPLACE FUNCTION public.heartbeat_exam_attempt(p_attempt_id uuid)
RETURNS boolean
LANGUAGE sql VOLATILE SECURITY INVOKER
SET search_path TO 'public','private','pg_temp'
AS $function$
  SELECT private.heartbeat_exam_attempt(p_attempt_id);
$function$;
REVOKE ALL ON FUNCTION public.heartbeat_exam_attempt(uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION public.heartbeat_exam_attempt(uuid) TO authenticated;

DROP POLICY IF EXISTS "private username reservations service role only" ON private.username_reservations;
CREATE POLICY "private username reservations service role only"
ON private.username_reservations FOR ALL TO service_role
USING (true) WITH CHECK (true);
