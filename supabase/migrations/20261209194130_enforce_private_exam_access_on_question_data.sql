drop policy if exists "questions published or admin read" on public.questions;
create policy "questions published or assigned exam read" on public.questions for select to authenticated
using ((select private.is_admin()) or exists(
  select 1 from public.exams e where e.id=questions.exam_id and e.published=true and not coalesce(e.archived,false)
    and (e.starts_at is null or now()>=e.starts_at) and (e.ends_at is null or now()<=e.ends_at)
    and (not coalesce(e.private_exam,false) or exists(select 1 from public.exam_allowed_users au where au.exam_id=e.id and au.user_id=(select auth.uid())))
));

drop policy if exists "options published or admin read" on public.options;
create policy "options published or assigned exam read" on public.options for select to authenticated
using ((select private.is_admin()) or exists(
  select 1 from public.questions q join public.exams e on e.id=q.exam_id
  where q.id=options.question_id and e.published=true and not coalesce(e.archived,false)
    and (e.starts_at is null or now()>=e.starts_at) and (e.ends_at is null or now()<=e.ends_at)
    and (not coalesce(e.private_exam,false) or exists(select 1 from public.exam_allowed_users au where au.exam_id=e.id and au.user_id=(select auth.uid())))
));

drop policy if exists "category settings authenticated read" on public.exam_category_settings;
create policy "category settings assigned exam read" on public.exam_category_settings for select to authenticated
using ((select private.is_admin()) or exists(
  select 1 from public.exams e where e.id=exam_category_settings.exam_id and e.published=true and not coalesce(e.archived,false)
    and (not coalesce(e.private_exam,false) or exists(select 1 from public.exam_allowed_users au where au.exam_id=e.id and au.user_id=(select auth.uid())))
));