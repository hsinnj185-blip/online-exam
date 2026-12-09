create schema if not exists private;
revoke all on schema private from PUBLIC, anon;
grant usage on schema private to authenticated, service_role;

create or replace function private.is_admin()
returns boolean language sql stable security definer set search_path = ''
as $$ select exists (select 1 from public.profiles where id=auth.uid() and role='admin'); $$;
create or replace function private.current_role()
returns text language sql stable security definer set search_path = ''
as $$ select role from public.profiles where id=auth.uid(); $$;
revoke all on function private.is_admin() from PUBLIC, anon;
revoke all on function private.current_role() from PUBLIC, anon;
grant execute on function private.is_admin() to authenticated, service_role;
grant execute on function private.current_role() to authenticated, service_role;

do $$
declare p record; v text;
begin
  for p in select schemaname,tablename,policyname,qual,with_check from pg_policies
    where schemaname='public' and (coalesce(qual,'') like '%is_admin()%' or coalesce(with_check,'') like '%is_admin()%')
  loop
    if p.qual is not null then
      v := replace(p.qual,'is_admin()','private.is_admin()');
      execute format('alter policy %I on %I.%I using (%s)',p.policyname,p.schemaname,p.tablename,v);
    end if;
    if p.with_check is not null then
      v := replace(p.with_check,'is_admin()','private.is_admin()');
      execute format('alter policy %I on %I.%I with check (%s)',p.policyname,p.schemaname,p.tablename,v);
    end if;
  end loop;
end $$;

drop policy if exists "profile self update name" on public.profiles;
create policy "profile self update name" on public.profiles
  for update to authenticated
  using ((select auth.uid()) = id)
  with check ((select auth.uid()) = id and role = private.current_role());

drop function public.is_admin();
drop function public.current_role();