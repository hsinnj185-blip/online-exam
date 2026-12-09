alter table public.exams
  add column if not exists emergency_locked boolean not null default false,
  add column if not exists private_exam boolean not null default false,
  add column if not exists participant_limit integer,
  add column if not exists time_extension_minutes integer not null default 0,
  add column if not exists show_correct_answers_at timestamptz,
  add column if not exists question_limit integer,
  add column if not exists randomize_questions boolean not null default false,
  add column if not exists randomize_options boolean not null default false,
  add column if not exists publish_at timestamptz;

alter table public.exams
  drop constraint if exists exams_participant_limit_check,
  add constraint exams_participant_limit_check check (participant_limit is null or participant_limit between 1 and 100000),
  drop constraint if exists exams_time_extension_minutes_check,
  add constraint exams_time_extension_minutes_check check (time_extension_minutes between 0 and 600),
  drop constraint if exists exams_question_limit_check,
  add constraint exams_question_limit_check check (question_limit is null or question_limit between 1 and 10000);

create table if not exists public.exam_allowed_users (
  exam_id uuid not null references public.exams(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (exam_id,user_id)
);
alter table public.exam_allowed_users enable row level security;
grant select,insert,delete on public.exam_allowed_users to authenticated;
drop policy if exists "exam allowed users admin manage" on public.exam_allowed_users;
create policy "exam allowed users admin manage" on public.exam_allowed_users for all to authenticated
using ((select private.is_admin())) with check ((select private.is_admin()));
drop policy if exists "participants read own exam access" on public.exam_allowed_users;
create policy "participants read own exam access" on public.exam_allowed_users for select to authenticated
using (user_id=(select auth.uid()));

create table if not exists public.exam_activity_logs (
  id bigint generated always as identity primary key,
  actor_id uuid references public.profiles(id) on delete set null,
  exam_id uuid references public.exams(id) on delete set null,
  attempt_id uuid references public.exam_attempts(id) on delete set null,
  event_type text not null check (event_type in ('login','logout','exam_started','exam_submitted','heartbeat','exam_locked','exam_unlocked','time_extended','settings_changed','publication_changed','backup_created','backup_restored')),
  metadata jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now()
);
create index if not exists exam_activity_logs_created_at_idx on public.exam_activity_logs(created_at desc);
create index if not exists exam_activity_logs_actor_created_idx on public.exam_activity_logs(actor_id,created_at desc);
create index if not exists exam_activity_logs_exam_created_idx on public.exam_activity_logs(exam_id,created_at desc);
alter table public.exam_activity_logs enable row level security;
grant select,insert on public.exam_activity_logs to authenticated;
drop policy if exists "admins read exam activity logs" on public.exam_activity_logs;
create policy "admins read exam activity logs" on public.exam_activity_logs for select to authenticated
using ((select private.is_admin()));
drop policy if exists "users write own activity logs" on public.exam_activity_logs;
create policy "users write own activity logs" on public.exam_activity_logs for insert to authenticated
with check (actor_id=(select auth.uid()) and event_type in ('login','logout','exam_started','exam_submitted','heartbeat'));

create or replace function private.enforce_exam_access_window()
returns trigger language plpgsql set search_path=public,private,pg_temp
as $function$
declare
  v_published boolean; v_archived boolean; v_locked boolean; v_private boolean;
  v_limit integer; v_starts_at timestamptz; v_ends_at timestamptz;
  v_exam_id uuid; v_owner uuid; v_status text; v_question_exam_id uuid;
  v_request_role text;
begin
  v_request_role:=coalesce(current_setting('request.jwt.claim.role',true),'');
  if tg_table_name='exam_attempts' then
    if new.status<>'in_progress' then return new; end if;
    v_exam_id:=new.exam_id;
    select published,archived,emergency_locked,private_exam,participant_limit,starts_at,ends_at
      into v_published,v_archived,v_locked,v_private,v_limit,v_starts_at,v_ends_at
      from public.exams where id=v_exam_id;
    if not found or not coalesce(v_published,false) or coalesce(v_archived,false) then raise exception 'Exam is not available' using errcode='P0001'; end if;
    if coalesce(v_locked,false) then raise exception 'Exam is temporarily locked by administrator' using errcode='P0001'; end if;
    if v_starts_at is not null and now()<v_starts_at then raise exception 'Exam has not started yet' using errcode='P0001'; end if;
    if v_ends_at is not null and now()>v_ends_at then raise exception 'Exam access window has ended' using errcode='P0001'; end if;
    if v_private and not exists(select 1 from public.exam_allowed_users au where au.exam_id=v_exam_id and au.user_id=new.user_id) then raise exception 'This is a private exam' using errcode='P0001'; end if;
    if tg_op='INSERT' and v_limit is not null then
      perform pg_advisory_xact_lock(hashtextextended('exam-capacity:'||v_exam_id::text,0));
      if (select count(*) from public.exam_attempts a where a.exam_id=v_exam_id)>=v_limit then raise exception 'Exam participant capacity has been reached' using errcode='P0001'; end if;
    end if;
    if tg_op='INSERT' then new.started_at:=now(); end if;
    new.last_seen_at:=now(); return new;
  elsif tg_table_name='attempt_answers' then
    select a.user_id,a.status,a.exam_id into v_owner,v_status,v_exam_id from public.exam_attempts a where a.id=new.attempt_id;
    if not found or (v_request_role<>'service_role' and current_user<>'postgres' and v_owner is distinct from auth.uid()) or v_status<>'in_progress' then raise exception 'Attempt is not writable' using errcode='P0001'; end if;
    select e.published,e.archived,e.starts_at,e.ends_at into v_published,v_archived,v_starts_at,v_ends_at from public.exams e where e.id=v_exam_id;
    if not found or not coalesce(v_published,false) or coalesce(v_archived,false) or (v_starts_at is not null and now()<v_starts_at) or (v_ends_at is not null and now()>v_ends_at) then raise exception 'Exam access window is closed' using errcode='P0001'; end if;
    select exam_id into v_question_exam_id from public.questions where id=new.question_id;
    if not found or v_question_exam_id<>v_exam_id then raise exception 'Question does not belong to this exam' using errcode='P0001'; end if;
    if new.selected_option_id is not null and not exists(select 1 from public.options o where o.id=new.selected_option_id and o.question_id=new.question_id) then raise exception 'Selected option is invalid' using errcode='P0001'; end if;
    return new;
  end if;
  return new;
end;
$function$;

create or replace function private.log_exam_attempt_activity()
returns trigger language plpgsql security definer set search_path=public,private,pg_temp
as $function$
begin
  if tg_op='INSERT' then
    insert into public.exam_activity_logs(actor_id,exam_id,attempt_id,event_type,metadata) values(new.user_id,new.exam_id,new.id,'exam_started',jsonb_build_object('started_at',new.started_at));
  elsif old.status is distinct from new.status and new.status='submitted' then
    insert into public.exam_activity_logs(actor_id,exam_id,attempt_id,event_type,metadata) values(new.user_id,new.exam_id,new.id,'exam_submitted',jsonb_build_object('submitted_at',new.submitted_at));
  end if;
  return new;
end;
$function$;
revoke all on function private.log_exam_attempt_activity() from public,anon,authenticated;
drop trigger if exists exam_attempt_activity_log on public.exam_attempts;
create trigger exam_attempt_activity_log after insert or update of status on public.exam_attempts for each row execute function private.log_exam_attempt_activity();

create or replace function private.log_exam_admin_changes()
returns trigger language plpgsql security definer set search_path=public,private,pg_temp
as $function$
declare v_type text;
begin
  if old.emergency_locked is distinct from new.emergency_locked then v_type:=case when new.emergency_locked then 'exam_locked' else 'exam_unlocked' end;
  elsif old.time_extension_minutes is distinct from new.time_extension_minutes then v_type:='time_extended';
  else v_type:='settings_changed'; end if;
  insert into public.exam_activity_logs(actor_id,exam_id,event_type,metadata)
  values(auth.uid(),new.id,v_type,jsonb_build_object('emergency_locked',new.emergency_locked,'time_extension_minutes',new.time_extension_minutes,'private_exam',new.private_exam,'participant_limit',new.participant_limit,'show_correct_answers_at',new.show_correct_answers_at));
  return new;
end;
$function$;
revoke all on function private.log_exam_admin_changes() from public,anon,authenticated;
drop trigger if exists exams_admin_change_log on public.exams;
create trigger exams_admin_change_log after update on public.exams for each row execute function private.log_exam_admin_changes();
