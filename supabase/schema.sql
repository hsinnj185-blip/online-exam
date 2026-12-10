-- LEGACY BASELINE SNAPSHOT — NOT the complete current production schema.
-- Do not use this file alone to create a fresh production database.
-- The live project contains additional tables, columns, RLS policies, functions and triggers
-- that must be reconstructed from the complete applied migration history first.
-- Existing hosted projects must use their recorded versioned migrations, not re-run this snapshot.
-- Supabase Auth schema (auth.users and auth.uid()) must already exist.

create schema if not exists private;
revoke all on schema private from PUBLIC, anon;
grant usage on schema private to authenticated, service_role;

create table public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  full_name text not null default '',
  role text not null default 'participant' check (role in ('participant','admin')),
  created_at timestamptz not null default now(),
  username text check (username is null or username ~ '^[a-z0-9._-]{3,24}$'),
  phone text check (phone is null or phone ~ '^(09[0-9]{9}|\+989[0-9]{9})$')
);
create unique index profiles_username_lower_uidx on public.profiles(lower(username)) where username is not null;

create table public.exams (
  id uuid primary key default gen_random_uuid(),
  title text not null,
  description text not null default '',
  duration_minutes integer not null default 30 check (duration_minutes between 1 and 600),
  published boolean not null default false,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now()
);
create index exams_created_by_idx on public.exams(created_by);

create table public.questions (
  id uuid primary key default gen_random_uuid(),
  exam_id uuid not null references public.exams(id) on delete cascade,
  prompt text not null,
  points numeric(7,2) not null default 1 check (points > 0),
  sort_order integer not null default 0,
  created_at timestamptz not null default now()
);
create index questions_exam_sort_idx on public.questions(exam_id,sort_order);

create table public.options (
  id uuid primary key default gen_random_uuid(),
  question_id uuid not null references public.questions(id) on delete cascade,
  option_text text not null,
  sort_order integer not null default 0
);
create index options_question_sort_idx on public.options(question_id,sort_order);

create table public.answer_keys (
  question_id uuid primary key references public.questions(id) on delete cascade,
  correct_option_id uuid not null references public.options(id) on delete cascade
);
create index answer_keys_correct_option_idx on public.answer_keys(correct_option_id);

create table public.exam_attempts (
  id uuid primary key default gen_random_uuid(),
  exam_id uuid not null references public.exams(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  started_at timestamptz not null default now(),
  submitted_at timestamptz,
  score numeric(9,2),
  max_score numeric(9,2),
  status text not null default 'in_progress' check (status in ('in_progress','submitted'))
);
create index attempts_exam_idx on public.exam_attempts(exam_id,started_at desc);
create index attempts_user_idx on public.exam_attempts(user_id,started_at desc);

create table public.attempt_answers (
  id uuid primary key default gen_random_uuid(),
  attempt_id uuid not null references public.exam_attempts(id) on delete cascade,
  question_id uuid not null references public.questions(id) on delete cascade,
  selected_option_id uuid references public.options(id) on delete set null,
  unique(attempt_id,question_id)
);
create index attempt_answers_question_idx on public.attempt_answers(question_id);
create index attempt_answers_selected_option_idx on public.attempt_answers(selected_option_id);

create table public.app_settings (
  key text primary key,
  value text not null default '',
  updated_at timestamptz not null default now(),
  updated_by uuid references auth.users(id)
);
create index app_settings_updated_by_idx on public.app_settings(updated_by);

grant usage on schema public to authenticated;
grant select,insert,update,delete on public.profiles,public.exams,public.questions,public.options,public.answer_keys,public.exam_attempts,public.attempt_answers,public.app_settings to authenticated;

alter table public.profiles enable row level security;
alter table public.exams enable row level security;
alter table public.questions enable row level security;
alter table public.options enable row level security;
alter table public.answer_keys enable row level security;
alter table public.exam_attempts enable row level security;
alter table public.attempt_answers enable row level security;
alter table public.app_settings enable row level security;

create or replace function private.is_admin()
returns boolean language sql stable security definer set search_path=''
as $$ select exists(select 1 from public.profiles where id=auth.uid() and role='admin'); $$;
create or replace function private.current_role()
returns text language sql stable security definer set search_path=''
as $$ select role from public.profiles where id=auth.uid(); $$;
revoke all on function private.is_admin() from PUBLIC,anon;
revoke all on function private.current_role() from PUBLIC,anon;
grant execute on function private.is_admin() to authenticated,service_role;
grant execute on function private.current_role() to authenticated,service_role;

create or replace function public.handle_new_user()
returns trigger language plpgsql security definer set search_path=public
as $$
declare new_username text;
begin
  new_username := lower(coalesce(new.raw_user_meta_data->>'username',''));
  if new_username !~ '^[a-z0-9._-]{3,24}$' then
    raise exception 'A valid username is required';
  end if;
  insert into public.profiles(id,username,full_name)
  values(new.id,new_username,coalesce(nullif(new.raw_user_meta_data->>'full_name',''),new_username))
  on conflict(id) do nothing;
  return new;
end;
$$;
revoke all on function public.handle_new_user() from PUBLIC,anon,authenticated;

create or replace function public.guard_exam_attempt_insert()
returns trigger language plpgsql security definer set search_path=public
as $$
begin
  if new.user_id <> auth.uid() then raise exception 'user_id must match authenticated user'; end if;
  if not exists(select 1 from public.exams where id=new.exam_id and published=true) then raise exception 'exam is not published'; end if;
  new.started_at := now();
  new.status := 'in_progress';
  new.submitted_at := null;
  new.score := null;
  new.max_score := null;
  return new;
end;
$$;
revoke all on function public.guard_exam_attempt_insert() from PUBLIC,anon,authenticated;

create or replace function public.grade_exam_attempt(p_attempt_id uuid,p_user_id uuid,p_answers jsonb)
returns jsonb language plpgsql security definer set search_path=public,pg_temp
as $$
declare
  v_attempt public.exam_attempts%rowtype;
  v_duration integer;
  v_published boolean;
  v_q record;
  v_item jsonb;
  v_option uuid;
  v_score numeric := 0;
  v_max numeric := 0;
  v_total integer := 0;
  v_correct integer := 0;
begin
  if p_user_id is null or p_attempt_id is null then raise exception 'Invalid attempt'; end if;
  if jsonb_typeof(p_answers)<>'array' or jsonb_array_length(p_answers)>1000 then raise exception 'Invalid answers'; end if;
  select * into v_attempt from public.exam_attempts where id=p_attempt_id for update;
  if not found or v_attempt.user_id<>p_user_id then raise exception 'Attempt not found'; end if;
  if v_attempt.status<>'in_progress' then raise exception 'Attempt already submitted'; end if;
  select duration_minutes,published into v_duration,v_published from public.exams where id=v_attempt.exam_id;
  if not coalesce(v_published,false) then raise exception 'Exam is not available'; end if;
  if now()>v_attempt.started_at+make_interval(mins=>v_duration)+interval '2 minutes' then raise exception 'Time limit exceeded'; end if;
  select count(*),coalesce(sum(points),0) into v_total,v_max from public.questions where exam_id=v_attempt.exam_id;
  if v_total=0 then raise exception 'Exam has no questions'; end if;
  for v_q in select id,points from public.questions where exam_id=v_attempt.exam_id order by sort_order,id loop
    v_option:=null;
    for v_item in select value from jsonb_array_elements(p_answers) loop
      if v_item->>'question_id'=v_q.id::text then
        if coalesce(v_item->>'selected_option_id','') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then v_option:=(v_item->>'selected_option_id')::uuid; end if;
        exit;
      end if;
    end loop;
    if v_option is not null and not exists(select 1 from public.options where id=v_option and question_id=v_q.id) then v_option:=null; end if;
    insert into public.attempt_answers(attempt_id,question_id,selected_option_id) values(p_attempt_id,v_q.id,v_option)
    on conflict(attempt_id,question_id) do update set selected_option_id=excluded.selected_option_id;
    if v_option is not null and exists(select 1 from public.answer_keys where question_id=v_q.id and correct_option_id=v_option) then
      v_score:=v_score+v_q.points;v_correct:=v_correct+1;
    end if;
  end loop;
  update public.exam_attempts set status='submitted',submitted_at=now(),score=v_score,max_score=v_max where id=p_attempt_id;
  return jsonb_build_object('score',v_score,'max_score',v_max,'correct_count',v_correct,'total_questions',v_total);
end;
$$;
revoke all on function public.grade_exam_attempt(uuid,uuid,jsonb) from PUBLIC,anon,authenticated;
grant execute on function public.grade_exam_attempt(uuid,uuid,jsonb) to service_role;

create trigger on_auth_user_created after insert on auth.users for each row execute function public.handle_new_user();
create trigger guard_exam_attempt_insert before insert on public.exam_attempts for each row execute function public.guard_exam_attempt_insert();

create policy "admin answer keys delete" on public.answer_keys for delete to authenticated using ((select private.is_admin()));
create policy "admin answer keys insert" on public.answer_keys for insert to authenticated with check ((select private.is_admin()));
create policy "admin answer keys only" on public.answer_keys for select to authenticated using ((select private.is_admin()));
create policy "admin answer keys update" on public.answer_keys for update to authenticated using ((select private.is_admin())) with check ((select private.is_admin()));

create policy "Admins delete app settings" on public.app_settings for delete to authenticated using ((select private.is_admin()));
create policy "Admins insert app settings" on public.app_settings for insert to authenticated with check ((select private.is_admin()));
create policy "Admins update app settings" on public.app_settings for update to authenticated using ((select private.is_admin())) with check ((select private.is_admin()));
create policy "Read support contact or admin settings" on public.app_settings for select to authenticated using (key='support_phone' or (select private.is_admin()));

create policy "admin answers delete" on public.attempt_answers for delete to authenticated using ((select private.is_admin()));
create policy "own answers insert before submit" on public.attempt_answers for insert to authenticated with check (exists(select 1 from public.exam_attempts a where a.id=attempt_answers.attempt_id and a.user_id=(select auth.uid()) and a.status='in_progress'));
create policy "own answers or admin read" on public.attempt_answers for select to authenticated using ((select private.is_admin()) or exists(select 1 from public.exam_attempts a where a.id=attempt_answers.attempt_id and a.user_id=(select auth.uid())));
create policy "own answers update before submit" on public.attempt_answers for update to authenticated using (exists(select 1 from public.exam_attempts a where a.id=attempt_answers.attempt_id and a.user_id=(select auth.uid()) and a.status='in_progress')) with check (exists(select 1 from public.exam_attempts a where a.id=attempt_answers.attempt_id and a.user_id=(select auth.uid()) and a.status='in_progress'));

create policy "admin attempts update" on public.exam_attempts for update to authenticated using ((select private.is_admin())) with check ((select private.is_admin()));
create policy "own attempts create" on public.exam_attempts for insert to authenticated with check (user_id=(select auth.uid()) and status='in_progress' and score is null and submitted_at is null);
create policy "own or admin attempts read" on public.exam_attempts for select to authenticated using (user_id=(select auth.uid()) or (select private.is_admin()));

create policy "admin exams delete" on public.exams for delete to authenticated using ((select private.is_admin()));
create policy "admin exams insert" on public.exams for insert to authenticated with check ((select private.is_admin()));
create policy "admin exams update" on public.exams for update to authenticated using ((select private.is_admin())) with check ((select private.is_admin()));
create policy "published exams or admin read" on public.exams for select to authenticated using (published or (select private.is_admin()));

create policy "admin options delete" on public.options for delete to authenticated using ((select private.is_admin()));
create policy "admin options insert" on public.options for insert to authenticated with check ((select private.is_admin()));
create policy "admin options update" on public.options for update to authenticated using ((select private.is_admin())) with check ((select private.is_admin()));
create policy "options published or admin read" on public.options for select to authenticated using ((select private.is_admin()) or exists(select 1 from public.questions q join public.exams e on e.id=q.exam_id where q.id=options.question_id and e.published));

create policy "profile self or admin read" on public.profiles for select to authenticated using (id=(select auth.uid()) or (select private.is_admin()));
create policy "profile self update name" on public.profiles for update to authenticated using ((select auth.uid())=id) with check ((select auth.uid())=id and role=private."current_role"());

create policy "admin questions delete" on public.questions for delete to authenticated using ((select private.is_admin()));
create policy "admin questions insert" on public.questions for insert to authenticated with check ((select private.is_admin()));
create policy "admin questions update" on public.questions for update to authenticated using ((select private.is_admin())) with check ((select private.is_admin()));
create policy "questions published or admin read" on public.questions for select to authenticated using ((select private.is_admin()) or exists(select 1 from public.exams e where e.id=questions.exam_id and e.published));