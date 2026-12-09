CREATE OR REPLACE FUNCTION private.enforce_one_attempt_per_exam()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
SET search_path = public, private, pg_temp
AS $$
BEGIN
 IF NEW.user_id IS NULL OR NEW.exam_id IS NULL THEN RAISE EXCEPTION 'Invalid attempt owner or exam'; END IF;
 IF COALESCE(current_setting('request.jwt.claim.role',true),'') <> 'service_role'
    AND current_user <> 'postgres' AND NEW.user_id IS DISTINCT FROM auth.uid() THEN
  RAISE EXCEPTION 'Attempt owner mismatch';
 END IF;
 PERFORM pg_advisory_xact_lock(hashtextextended(NEW.user_id::text || ':' || NEW.exam_id::text,0));
 IF EXISTS(SELECT 1 FROM public.exam_attempts a WHERE a.user_id=NEW.user_id AND a.exam_id=NEW.exam_id) THEN
  RAISE EXCEPTION 'Only one attempt is allowed per exam' USING ERRCODE='23505';
 END IF;
 RETURN NEW;
END;
$$;
DROP TRIGGER IF EXISTS exam_attempts_one_attempt_per_exam ON public.exam_attempts;
CREATE TRIGGER exam_attempts_one_attempt_per_exam BEFORE INSERT ON public.exam_attempts
FOR EACH ROW EXECUTE FUNCTION private.enforce_one_attempt_per_exam();