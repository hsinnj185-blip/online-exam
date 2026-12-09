CREATE OR REPLACE FUNCTION private.enforce_exam_access_window()
RETURNS trigger
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path = public, private, pg_temp
AS $$
DECLARE
  v_published boolean;
  v_archived boolean;
  v_starts_at timestamptz;
  v_ends_at timestamptz;
  v_exam_id uuid;
  v_owner uuid;
  v_status text;
  v_question_exam_id uuid;
BEGIN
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
    SELECT a.user_id, a.status, a.exam_id INTO v_owner, v_status, v_exam_id
      FROM public.exam_attempts a WHERE a.id = NEW.attempt_id;
    IF NOT FOUND OR v_owner IS DISTINCT FROM auth.uid() OR v_status <> 'in_progress' THEN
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
    ) THEN RAISE EXCEPTION 'Selected option is invalid' USING ERRCODE = 'P0001'; END IF;
    RETURN NEW;
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS exam_attempts_access_window_guard ON public.exam_attempts;
CREATE TRIGGER exam_attempts_access_window_guard
BEFORE INSERT ON public.exam_attempts
FOR EACH ROW EXECUTE FUNCTION private.enforce_exam_access_window();

DROP TRIGGER IF EXISTS attempt_answers_access_window_guard ON public.attempt_answers;
CREATE TRIGGER attempt_answers_access_window_guard
BEFORE INSERT OR UPDATE ON public.attempt_answers
FOR EACH ROW EXECUTE FUNCTION private.enforce_exam_access_window();

DROP POLICY IF EXISTS "questions published or admin read" ON public.questions;
CREATE POLICY "questions published or admin read" ON public.questions FOR SELECT TO authenticated
USING ((SELECT private.is_admin()) OR EXISTS (
  SELECT 1 FROM public.exams e WHERE e.id=questions.exam_id AND e.published
    AND NOT COALESCE(e.archived,false)
    AND (e.starts_at IS NULL OR now()>=e.starts_at)
    AND (e.ends_at IS NULL OR now()<=e.ends_at)
));

DROP POLICY IF EXISTS "options published or admin read" ON public.options;
CREATE POLICY "options published or admin read" ON public.options FOR SELECT TO authenticated
USING ((SELECT private.is_admin()) OR EXISTS (
  SELECT 1 FROM public.questions q JOIN public.exams e ON e.id=q.exam_id
  WHERE q.id=options.question_id AND e.published AND NOT COALESCE(e.archived,false)
    AND (e.starts_at IS NULL OR now()>=e.starts_at)
    AND (e.ends_at IS NULL OR now()<=e.ends_at)
));

DROP POLICY IF EXISTS "own answers insert before submit" ON public.attempt_answers;
CREATE POLICY "own answers insert before submit" ON public.attempt_answers FOR INSERT TO authenticated
WITH CHECK (EXISTS (
  SELECT 1 FROM public.exam_attempts a JOIN public.exams e ON e.id=a.exam_id
  WHERE a.id=attempt_answers.attempt_id AND a.user_id=(SELECT auth.uid()) AND a.status='in_progress'
    AND e.published AND NOT COALESCE(e.archived,false)
    AND (e.starts_at IS NULL OR now()>=e.starts_at)
    AND (e.ends_at IS NULL OR now()<=e.ends_at)
));

DROP POLICY IF EXISTS "own answers update before submit" ON public.attempt_answers;
CREATE POLICY "own answers update before submit" ON public.attempt_answers FOR UPDATE TO authenticated
USING (EXISTS (
  SELECT 1 FROM public.exam_attempts a JOIN public.exams e ON e.id=a.exam_id
  WHERE a.id=attempt_answers.attempt_id AND a.user_id=(SELECT auth.uid()) AND a.status='in_progress'
    AND e.published AND NOT COALESCE(e.archived,false)
    AND (e.starts_at IS NULL OR now()>=e.starts_at)
    AND (e.ends_at IS NULL OR now()<=e.ends_at)
))
WITH CHECK (EXISTS (
  SELECT 1 FROM public.exam_attempts a JOIN public.exams e ON e.id=a.exam_id
  WHERE a.id=attempt_answers.attempt_id AND a.user_id=(SELECT auth.uid()) AND a.status='in_progress'
    AND e.published AND NOT COALESCE(e.archived,false)
    AND (e.starts_at IS NULL OR now()>=e.starts_at)
    AND (e.ends_at IS NULL OR now()<=e.ends_at)
));
