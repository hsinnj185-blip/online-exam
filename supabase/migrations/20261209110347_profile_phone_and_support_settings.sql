alter table public.profiles add column if not exists phone text;
alter table public.profiles drop constraint if exists profiles_phone_format;
alter table public.profiles add constraint profiles_phone_format check (phone is null or phone ~ '^(09[0-9]{9}|\+989[0-9]{9})$');

create table if not exists public.app_settings (
  key text primary key,
  value text not null default '',
  updated_at timestamptz not null default now(),
  updated_by uuid references auth.users(id)
);
alter table public.app_settings enable row level security;
grant select,insert,update,delete on public.app_settings to authenticated;

drop policy if exists "Admins manage app settings" on public.app_settings;
drop policy if exists "Authenticated read support contact" on public.app_settings;
drop policy if exists "Admins insert app settings" on public.app_settings;
drop policy if exists "Admins update app settings" on public.app_settings;
drop policy if exists "Admins delete app settings" on public.app_settings;
drop policy if exists "Read support contact or admin settings" on public.app_settings;
create policy "Read support contact or admin settings" on public.app_settings
  for select to authenticated using (key='support_phone' or public.is_admin());
create policy "Admins insert app settings" on public.app_settings
  for insert to authenticated with check (public.is_admin());
create policy "Admins update app settings" on public.app_settings
  for update to authenticated using (public.is_admin()) with check (public.is_admin());
create policy "Admins delete app settings" on public.app_settings
  for delete to authenticated using (public.is_admin());