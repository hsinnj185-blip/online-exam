create or replace function private.protect_administrator_account()
returns trigger language plpgsql security definer set search_path = pg_catalog, public as $$
declare protected_role text;
begin
 if tg_table_schema='public' and tg_table_name='profiles' then
  if tg_op='DELETE' and old.role='admin' then raise exception 'Administrator profiles cannot be deleted'; end if;
  if tg_op='UPDATE' and old.role='admin' and new.role is distinct from 'admin' then raise exception 'Administrator role cannot be removed'; end if;
  if tg_op='DELETE' then return old; end if;
  return new;
 elsif tg_table_schema='auth' and tg_table_name='users' and tg_op='DELETE' then
  select p.role into protected_role from public.profiles p where p.id=old.id;
  if protected_role='admin' then raise exception 'Administrator authentication accounts cannot be deleted'; end if;
  return old;
 end if;
 return coalesce(new,old);
end; $$;
drop trigger if exists protect_administrator_profile on public.profiles;
create trigger protect_administrator_profile before update of role or delete on public.profiles for each row execute function private.protect_administrator_account();
drop trigger if exists protect_administrator_auth_user on auth.users;
create trigger protect_administrator_auth_user before delete on auth.users for each row execute function private.protect_administrator_account();
update auth.users u set raw_app_meta_data=coalesce(u.raw_app_meta_data,'{}'::jsonb)||jsonb_build_object('role','admin')
where exists(select 1 from public.profiles p where p.id=u.id and p.role='admin');