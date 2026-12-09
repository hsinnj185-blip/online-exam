grant update on public.exam_allowed_users to authenticated;
drop policy if exists "users write own activity logs" on public.exam_activity_logs;
create policy "users write own activity logs" on public.exam_activity_logs
for insert to authenticated
with check (
  actor_id=(select auth.uid())
  and (
    event_type in ('login','logout','exam_started','exam_submitted','heartbeat')
    or ((event_type in ('backup_created','backup_restored')) and (select private.is_admin()))
  )
);