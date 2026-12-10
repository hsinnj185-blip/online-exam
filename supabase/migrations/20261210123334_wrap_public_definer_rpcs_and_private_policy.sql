-- Keep exposed RPC wrappers invoker-safe; elevated implementation stays in the private schema.
DO $$
DECLARE v_def text;
BEGIN
  v_def:=pg_get_functiondef('public.get_exam_answer_keys_for_attempt(uuid)'::regprocedure);
  v_def:=replace(v_def,'FUNCTION public.get_exam_answer_keys_for_attempt','FUNCTION private.get_exam_answer_keys_for_attempt');
  EXECUTE v_def;
  v_def:=pg_get_functiondef('public.heartbeat_exam_attempt(uuid)'::regprocedure);
  v_def:=replace(v_def,'FUNCTION public.heartbeat_exam_attempt','FUNCTION private.heartbeat_exam_attempt');
  EXECUTE v_def;
END $$;

REVOKE ALL ON FUNCTION private.get_exam_answer_keys_for_attempt(uuid) FROM PUBLIC,anon;
GRANT EXECUTE ON FUNCTION private.get_exam_answer_keys_for_attempt(uuid) TO authenticated;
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
