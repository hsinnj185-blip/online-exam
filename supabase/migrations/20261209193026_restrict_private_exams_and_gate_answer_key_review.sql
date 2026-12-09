drop policy if exists "published exams or admin read" on public.exams;
create policy "published public or assigned exams read" on public.exams for select to authenticated
using ((select private.is_admin()) or (published=true and coalesce(archived,false)=false and (coalesce(private_exam,false)=false or exists(select 1 from public.exam_allowed_users au where au.exam_id=exams.id and au.user_id=(select auth.uid())))));

create or replace function public.get_exam_answer_keys_for_attempt(p_attempt_id uuid)
returns table(question_id uuid,correct_option_id uuid)
language plpgsql security definer set search_path=public,private,pg_temp
as $function$
declare v_exam_id uuid; v_owner uuid; v_status text; v_visible_at timestamptz;
begin
  if auth.uid() is null then raise exception 'Authentication required'; end if;
  select a.exam_id,a.user_id,a.status,e.show_correct_answers_at into v_exam_id,v_owner,v_status,v_visible_at
  from public.exam_attempts a join public.exams e on e.id=a.exam_id where a.id=p_attempt_id;
  if not found or v_status<>'submitted' then raise exception 'Submitted attempt not found'; end if;
  if v_owner<>auth.uid() and not private.is_admin() then raise exception 'Not authorized'; end if;
  if v_owner=auth.uid() and not private.is_admin() and v_visible_at is not null and now()<v_visible_at then raise exception 'Correct answers are not available yet'; end if;
  return query select ak.question_id,ak.correct_option_id from public.answer_keys ak join public.questions q on q.id=ak.question_id where q.exam_id=v_exam_id;
end;
$function$;
revoke all on function public.get_exam_answer_keys_for_attempt(uuid) from public,anon;
grant execute on function public.get_exam_answer_keys_for_attempt(uuid) to authenticated;
