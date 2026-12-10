-- After a participant starts an attempt, they may read only the server-assigned
-- question set. Before starting, the published exam remains readable for loading.
DROP POLICY IF EXISTS "questions published or assigned exam read" ON public.questions;
CREATE POLICY "questions published or assigned exam read"
ON public.questions FOR SELECT TO authenticated
USING (
  (SELECT private.is_admin())
  OR (
    EXISTS (
      SELECT 1 FROM public.exams e
      WHERE e.id=questions.exam_id AND e.published=true
        AND NOT COALESCE(e.archived,false)
        AND (e.starts_at IS NULL OR now()>=e.starts_at)
        AND (e.ends_at IS NULL OR now()<=e.ends_at)
        AND (NOT COALESCE(e.private_exam,false) OR EXISTS (
          SELECT 1 FROM public.exam_allowed_users au
          WHERE au.exam_id=e.id AND au.user_id=(SELECT auth.uid())
        ))
    )
    AND NOT EXISTS (
      SELECT 1 FROM public.exam_attempts a
      WHERE a.exam_id=questions.exam_id AND a.user_id=(SELECT auth.uid())
    )
  )
  OR (SELECT private.can_access_attempt_question(questions.id,NULL,false))
);

DROP POLICY IF EXISTS "options published or assigned exam read" ON public.options;
CREATE POLICY "options published or assigned exam read"
ON public.options FOR SELECT TO authenticated
USING (
  (SELECT private.is_admin())
  OR (
    EXISTS (
      SELECT 1 FROM public.questions q
      JOIN public.exams e ON e.id=q.exam_id
      WHERE q.id=options.question_id AND e.published=true
        AND NOT COALESCE(e.archived,false)
        AND (e.starts_at IS NULL OR now()>=e.starts_at)
        AND (e.ends_at IS NULL OR now()<=e.ends_at)
        AND (NOT COALESCE(e.private_exam,false) OR EXISTS (
          SELECT 1 FROM public.exam_allowed_users au
          WHERE au.exam_id=e.id AND au.user_id=(SELECT auth.uid())
        ))
    )
    AND NOT EXISTS (
      SELECT 1 FROM public.questions q2
      JOIN public.exam_attempts a ON a.exam_id=q2.exam_id
      WHERE q2.id=options.question_id AND a.user_id=(SELECT auth.uid())
    )
  )
  OR (SELECT private.can_access_attempt_question(options.question_id,NULL,false))
);
