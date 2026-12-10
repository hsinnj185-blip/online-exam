create schema if not exists private;
create table if not exists private.username_reservations (
  username text primary key,
  first_user_id uuid not null,
  reserved_at timestamptz not null default now()
);
alter table private.username_reservations enable row level security;
revoke all on table private.username_reservations from public, anon, authenticated;
insert into private.username_reservations(username, first_user_id)
select lower(btrim(username)), id from public.profiles
where username is not null and btrim(username) <> ''
on conflict (username) do nothing;
create unique index if not exists profiles_username_lower_uidx
on public.profiles (lower(username)) where username is not null;
create or replace function private.reserve_profile_username()
returns trigger language plpgsql security definer
set search_path = pg_catalog, public, private as $$
declare v_username text;
begin
  if new.username is null or btrim(new.username) = '' then return new; end if;
  v_username := lower(btrim(new.username)); new.username := v_username;
  if tg_op = 'UPDATE' and lower(coalesce(old.username, '')) = v_username then return new; end if;
  insert into private.username_reservations(username, first_user_id)
  values (v_username, new.id) on conflict (username) do nothing;
  if not found then raise exception 'نام کاربری قبلاً رزرو شده است.' using errcode = '23505'; end if;
  return new;
end; $$;
drop trigger if exists reserve_profile_username_before_write on public.profiles;
create trigger reserve_profile_username_before_write
before insert or update of username on public.profiles
for each row execute function private.reserve_profile_username();
create or replace function public.check_username_available(candidate_username text)
returns boolean language sql stable security definer
set search_path = public, private set row_security = off as $function$
  select candidate_username is not null
    and lower(btrim(candidate_username)) ~ '^[a-z0-9._-]{3,24}$'
    and not exists (select 1 from public.profiles where lower(username) = lower(btrim(candidate_username)))
    and not exists (select 1 from private.username_reservations where username = lower(btrim(candidate_username)));
$function$;
create or replace function public.admin_delete_exam(p_exam_id uuid)
returns jsonb language plpgsql security definer
set search_path = pg_catalog, public set row_security = off as $function$
declare v_attempt_count integer := 0; v_question_count integer := 0;
begin
  if p_exam_id is null then raise exception 'شناسه آزمون معتبر نیست.' using errcode = '22023'; end if;
  if not exists (select 1 from public.exams where id = p_exam_id) then raise exception 'آزمون پیدا نشد.' using errcode = 'P0002'; end if;
  select count(*) into v_attempt_count from public.exam_attempts where exam_id = p_exam_id;
  select count(*) into v_question_count from public.questions where exam_id = p_exam_id;
  delete from public.exam_activity_logs where exam_id = p_exam_id
    or attempt_id in (select id from public.exam_attempts where exam_id = p_exam_id);
  delete from public.attempt_answers where attempt_id in (select id from public.exam_attempts where exam_id = p_exam_id);
  delete from public.exam_attempts where exam_id = p_exam_id;
  delete from public.answer_keys where question_id in (select id from public.questions where exam_id = p_exam_id);
  delete from public.options where question_id in (select id from public.questions where exam_id = p_exam_id);
  delete from public.questions where exam_id = p_exam_id;
  delete from public.exam_category_settings where exam_id = p_exam_id;
  delete from public.exam_allowed_users where exam_id = p_exam_id;
  delete from public.exams where id = p_exam_id;
  return jsonb_build_object('success', true, 'deleted_attempts', v_attempt_count, 'deleted_questions', v_question_count);
end; $function$;
revoke all on function public.admin_delete_exam(uuid) from public, anon, authenticated;
grant execute on function public.admin_delete_exam(uuid) to service_role;
