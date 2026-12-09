drop policy if exists "exam allowed users admin manage" on public.exam_allowed_users;
drop policy if exists "participants read own exam access" on public.exam_allowed_users;
create policy "read own or admin exam access" on public.exam_allowed_users
for select to authenticated using ((select private.is_admin()) or user_id=(select auth.uid()));
create policy "admin insert exam access" on public.exam_allowed_users
for insert to authenticated with check ((select private.is_admin()));
create policy "admin update exam access" on public.exam_allowed_users
for update to authenticated using ((select private.is_admin())) with check ((select private.is_admin()));
create policy "admin delete exam access" on public.exam_allowed_users
for delete to authenticated using ((select private.is_admin()));

create index if not exists exam_activity_logs_attempt_id_idx on public.exam_activity_logs(attempt_id);
create index if not exists exam_allowed_users_user_id_idx on public.exam_allowed_users(user_id);
create index if not exists exam_attempts_category_id_idx on public.exam_attempts(category_id);
create index if not exists exam_category_settings_category_id_idx on public.exam_category_settings(category_id);
create index if not exists questions_category_id_idx on public.questions(category_id);