-- Username availability is checked only by the trusted register-user Edge Function.
-- Prevent public/authenticated callers from enumerating registered usernames.
revoke all on function public.check_username_available(text) from public, anon, authenticated;
grant execute on function public.check_username_available(text) to service_role;
