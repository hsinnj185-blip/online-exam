-- Safe question deletion: reject deleting a question once its exam has any attempt.
-- This migration is prepared for review only. It has NOT been applied to Production.

BEGIN;

CREATE OR REPLACE FUNCTION public.prevent_question_delete_with_exam_attempts()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, auth
SET row_security = off
AS $function$
BEGIN
  -- Preserve the existing parent-exam ON DELETE CASCADE workflow. A direct
  -- DELETE against public.questions fires at depth 1 and is guarded below.
  IF pg_trigger_depth() > 1 THEN
    RETURN OLD;
  END IF;

  -- Serialize question deletion against new attempt creation.
  PERFORM 1
  FROM public.exams
  WHERE id = OLD.exam_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION USING
      ERRCODE = 'P0002',
      MESSAGE = 'question_parent_exam_not_found';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.exam_attempts AS a
    WHERE a.exam_id = OLD.exam_id
  ) THEN
    RAISE EXCEPTION USING
      ERRCODE = 'P0001',
      MESSAGE = 'question_delete_blocked_exam_has_attempts';
  END IF;

  RETURN OLD;
END;
$function$;

CREATE TRIGGER prevent_question_delete_with_exam_attempts
BEFORE DELETE ON public.questions
FOR EACH ROW
EXECUTE FUNCTION public.prevent_question_delete_with_exam_attempts();


CREATE OR REPLACE FUNCTION public.guard_exam_attempt_question_ids()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, auth
SET row_security = off
AS $function$
DECLARE
  v_total integer;
  v_distinct integer;
BEGIN
  IF TG_OP = 'UPDATE'
     AND NEW.question_ids IS DISTINCT FROM OLD.question_ids THEN
    RAISE EXCEPTION USING
      ERRCODE = 'P0001',
      MESSAGE = 'attempt_question_ids_are_immutable';
  END IF;

  IF NEW.question_ids IS NULL THEN
    RAISE EXCEPTION USING
      ERRCODE = '23502',
      MESSAGE = 'attempt_question_ids_cannot_be_null';
  END IF;

  IF cardinality(NEW.question_ids) = 0 THEN
    IF NEW.status = 'in_progress' THEN
      RAISE EXCEPTION USING
        ERRCODE = 'P0001',
        MESSAGE = 'in_progress_attempt_requires_question_ids';
    END IF;
    RETURN NEW;
  END IF;

  -- KEY SHARE conflicts with the FOR UPDATE lock used by safe deletion.
  -- This is deliberately a separate, alphabetically-last BEFORE trigger so
  -- the existing access-window trigger first populates NEW.question_ids.
  PERFORM 1
  FROM public.exams
  WHERE id = NEW.exam_id
  FOR KEY SHARE;

  IF NOT FOUND THEN
    RAISE EXCEPTION USING
      ERRCODE = '23503',
      MESSAGE = 'attempt_exam_not_found';
  END IF;

  SELECT count(*), count(DISTINCT selected.question_id)
  INTO v_total, v_distinct
  FROM unnest(NEW.question_ids) AS selected(question_id);

  IF v_total <> v_distinct THEN
    RAISE EXCEPTION USING
      ERRCODE = 'P0001',
      MESSAGE = 'attempt_question_ids_contain_null_or_duplicates';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM unnest(NEW.question_ids) AS selected(question_id)
    LEFT JOIN public.questions AS q
      ON q.id = selected.question_id
     AND q.exam_id = NEW.exam_id
    WHERE q.id IS NULL
  ) THEN
    RAISE EXCEPTION USING
      ERRCODE = 'P0001',
      MESSAGE = 'attempt_question_ids_reference_missing_or_foreign_questions';
  END IF;

  RETURN NEW;
END;
$function$;

CREATE TRIGGER zz_exam_attempts_question_ids_guard
BEFORE INSERT OR UPDATE OF exam_id, question_ids
ON public.exam_attempts
FOR EACH ROW
EXECUTE FUNCTION public.guard_exam_attempt_question_ids();


CREATE OR REPLACE FUNCTION public.delete_question_safe(p_question_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, public, auth, private
SET row_security = off
AS $function$
DECLARE
  v_exam_id uuid;
  v_actor_id uuid;
  v_actor_role text;
  v_deleted integer;
BEGIN
  v_actor_id := auth.uid();
  IF v_actor_id IS NULL THEN
    RAISE EXCEPTION USING
      ERRCODE = '42501',
      MESSAGE = 'admin_authentication_required';
  END IF;

  SELECT p.role
  INTO v_actor_role
  FROM public.profiles AS p
  WHERE p.id = v_actor_id;

  IF v_actor_role IS DISTINCT FROM 'admin' THEN
    RAISE EXCEPTION USING
      ERRCODE = '42501',
      MESSAGE = 'admin_permission_required';
  END IF;

  -- Lock the question first, then its parent exam. The BEFORE DELETE guard
  -- runs after PostgreSQL has locked the question row, so this order avoids
  -- a question-row/exam-row lock inversion with direct DELETE statements.
  SELECT q.exam_id
  INTO v_exam_id
  FROM public.questions AS q
  WHERE q.id = p_question_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION USING
      ERRCODE = 'P0002',
      MESSAGE = 'question_not_found';
  END IF;

  -- Attempt creation takes KEY SHARE on this same exam row in the
  -- question_ids guard, preventing a delete/attempt race.
  PERFORM 1
  FROM public.exams AS e
  WHERE e.id = v_exam_id
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION USING
      ERRCODE = 'P0002',
      MESSAGE = 'question_parent_exam_not_found';
  END IF;

  -- Re-check the locked question after obtaining the parent lock.
  PERFORM 1
  FROM public.questions AS q
  WHERE q.id = p_question_id
    AND q.exam_id = v_exam_id;

  IF NOT FOUND THEN
    RAISE EXCEPTION USING
      ERRCODE = 'P0002',
      MESSAGE = 'question_not_found';
  END IF;

  IF EXISTS (
    SELECT 1
    FROM public.exam_attempts AS a
    WHERE a.exam_id = v_exam_id
  ) THEN
    RAISE EXCEPTION USING
      ERRCODE = 'P0001',
      MESSAGE = 'question_delete_blocked_exam_has_attempts';
  END IF;

  DELETE FROM public.questions
  WHERE id = p_question_id
    AND exam_id = v_exam_id;

  GET DIAGNOSTICS v_deleted = ROW_COUNT;
  IF v_deleted <> 1 THEN
    RAISE EXCEPTION USING
      ERRCODE = 'P0001',
      MESSAGE = 'question_delete_did_not_delete_exactly_one_row';
  END IF;

  RETURN jsonb_build_object(
    'deleted', true,
    'question_id', p_question_id,
    'exam_id', v_exam_id
  );
END;
$function$;

REVOKE ALL ON FUNCTION public.delete_question_safe(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.delete_question_safe(uuid) TO authenticated;

REVOKE ALL ON FUNCTION public.prevent_question_delete_with_exam_attempts() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.guard_exam_attempt_question_ids() FROM PUBLIC, anon, authenticated;

COMMIT;
