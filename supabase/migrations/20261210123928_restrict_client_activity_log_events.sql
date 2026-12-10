-- Participants may record only their own login/logout events.
-- Attempt start/submission events are emitted by the database trigger, not client inserts.
DROP POLICY IF EXISTS "users write own activity logs" ON public.exam_activity_logs;
CREATE POLICY "users write own activity logs"
ON public.exam_activity_logs FOR INSERT TO authenticated
WITH CHECK (
  actor_id=(SELECT auth.uid())
  AND (
    event_type IN ('login','logout')
    OR (
      event_type IN ('backup_created','backup_restored')
      AND (SELECT private.is_admin())
    )
  )
);
