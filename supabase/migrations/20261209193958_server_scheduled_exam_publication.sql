create extension if not exists pg_cron;

create or replace function private.publish_due_exams()
returns integer language plpgsql security definer
set search_path=public,private,pg_temp
as $function$
declare v_published_count integer;
begin
  update public.exams e set published=true
  where e.published=false and coalesce(e.archived,false)=false
    and e.publish_at is not null and e.publish_at<=now()
    and exists(select 1 from public.questions q where q.exam_id=e.id)
    and not exists(
      select 1 from public.questions q where q.exam_id=e.id
        and (q.category_id is null
          or not exists(select 1 from public.exam_category_settings s where s.exam_id=e.id and s.category_id=q.category_id)
          or not exists(select 1 from public.answer_keys ak where ak.question_id=q.id))
    );
  get diagnostics v_published_count=row_count;
  return v_published_count;
end;
$function$;
revoke all on function private.publish_due_exams() from public,anon,authenticated;

create or replace function private.log_exam_admin_changes()
returns trigger language plpgsql security definer set search_path=public,private,pg_temp
as $function$
declare v_type text;
begin
  if old.emergency_locked is distinct from new.emergency_locked then v_type:=case when new.emergency_locked then 'exam_locked' else 'exam_unlocked' end;
  elsif old.published is distinct from new.published then v_type:='publication_changed';
  elsif old.time_extension_minutes is distinct from new.time_extension_minutes then v_type:='time_extended';
  else v_type:='settings_changed'; end if;
  insert into public.exam_activity_logs(actor_id,exam_id,event_type,metadata)
  values(auth.uid(),new.id,v_type,jsonb_build_object('published',new.published,'emergency_locked',new.emergency_locked,'time_extension_minutes',new.time_extension_minutes,'private_exam',new.private_exam,'participant_limit',new.participant_limit,'show_correct_answers_at',new.show_correct_answers_at));
  return new;
end;
$function$;
revoke all on function private.log_exam_admin_changes() from public,anon,authenticated;

do $$
declare v_job_id bigint;
begin
  select jobid into v_job_id from cron.job where jobname='konkorinu-publish-due-exams' limit 1;
  if v_job_id is not null then perform cron.unschedule(v_job_id); end if;
  perform cron.schedule('konkorinu-publish-due-exams','* * * * *','select private.publish_due_exams();');
end $$;