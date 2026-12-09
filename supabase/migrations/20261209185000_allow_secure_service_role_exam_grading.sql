-- Final grading is performed by the authenticated submit-exam Edge Function using service_role.
-- The grader already validates p_user_id against the locked attempt owner. Allow its service-role
-- writes through the attempt_answers ownership trigger while retaining status, exam window,
-- question membership, and option membership checks.
CREATE OR REPLACE FUNCTION private.enforce_exam_access_window()
RETURNS trigger
LANGUAGE plpgsql
SET search_path TO 'public', 'private', 'pg_temp'
AS $function$
DECLARE
  v_published boolean;
  v_archived boolean;
  v_starts_at timestamptz;
  v_ends_at timestamptz;
  v_exam_id uuid;
  v_owner uuid;
  v_status text;
  v_question_exam_id uuid;
  v_request_role text;
BEGIN
  v_request_role := COALESCE(current_setting('request.jwt.claim.role', true), '');

  IF TG_TABLE_NAME = 'exam_attempts' THEN
    IF NEW.status <> 'in_progress' THEN RETURN NEW; END IF;
    v_exam_id := NEW.exam_id;
    SELECT published, archived, starts_at, ends_at
      INTO v_published, v_archived, v_starts_at, v_ends_at
      FROM public.exams WHERE id = v_exam_id;
    IF NOT FOUND OR NOT COALESCE(v_published,false) OR COALESCE(v_archived,false) THEN
      RAISE EXCEPTION 'Exam is not available' USING ERRCODE = 'P0001';
    END IF;
    IF v_starts_at IS NOT NULL AND now() < v_starts_at THEN
      RAISE EXCEPTION 'Exam has not started yet' USING ERRCODE = 'P0001';
    END IF;
    IF v_ends_at IS NOT NULL AND now() > v_ends_at THEN
      RAISE EXCEPTION 'Exam access window has ended' USING ERRCODE = 'P0001';
    END IF;
    NEW.started_at := now();
    NEW.last_seen_at := now();
    RETURN NEW;
  ELSIF TG_TABLE_NAME = 'attempt_answers' THEN
    SELECT a.user_id, a.status, a.exam_id
      INTO v_owner, v_status, v_exam_id
      FROM public.exam_attempts a WHERE a.id = NEW.attempt_id;
    IF NOT FOUND
       OR (v_request_role <> 'service_role' AND v_owner IS DISTINCT FROM auth.uid())
       OR v_status <> 'in_progress' THEN
      RAISE EXCEPTION 'Attempt is not writable' USING ERRCODE = 'P0001';
    END IF;
    SELECT e.published, e.archived, e.starts_at, e.ends_at
      INTO v_published, v_archived, v_starts_at, v_ends_at
      FROM public.exams e WHERE e.id = v_exam_id;
    IF NOT FOUND OR NOT COALESCE(v_published,false) OR COALESCE(v_archived,false)
       OR (v_starts_at IS NOT NULL AND now() < v_starts_at)
       OR (v_ends_at IS NOT NULL AND now() > v_ends_at) THEN
      RAISE EXCEPTION 'Exam access window is closed' USING ERRCODE = 'P0001';
    END IF;
    SELECT exam_id INTO v_question_exam_id FROM public.questions WHERE id = NEW.question_id;
    IF NOT FOUND OR v_question_exam_id <> v_exam_id THEN
      RAISE EXCEPTION 'Question does not belong to this exam' USING ERRCODE = 'P0001';
    END IF;
    IF NEW.selected_option_id IS NOT NULL AND NOT EXISTS (
      SELECT 1 FROM public.options o WHERE o.id = NEW.selected_option_id AND o.question_id = NEW.question_id
    ) THEN
      RAISE EXCEPTION 'Selected option is invalid' USING ERRCODE = 'P0001';
    END IF;
    RETURN NEW;
  END IF;
  RETURN NEW;
END;
$function$;
