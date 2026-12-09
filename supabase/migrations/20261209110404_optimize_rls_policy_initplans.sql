do $$
declare p record; v text;
begin
  for p in
    select schemaname, tablename, policyname, qual, with_check
    from pg_policies
    where schemaname='public'
      and (coalesce(qual,'') like '%auth.uid()%'
        or coalesce(qual,'') like '%is_admin()%'
        or coalesce(qual,'') like '%current_role()%'
        or coalesce(with_check,'') like '%auth.uid()%'
        or coalesce(with_check,'') like '%is_admin()%'
        or coalesce(with_check,'') like '%current_role()%')
  loop
    if p.qual is not null then
      v := replace(p.qual, 'auth.uid()', '(select auth.uid())');
      v := replace(v, 'is_admin()', '(select public.is_admin())');
      v := replace(v, '"current_role"()', '(select public.current_role())');
      execute format('alter policy %I on %I.%I using (%s)', p.policyname, p.schemaname, p.tablename, v);
    end if;
    if p.with_check is not null then
      v := replace(p.with_check, 'auth.uid()', '(select auth.uid())');
      v := replace(v, 'is_admin()', '(select public.is_admin())');
      v := replace(v, '"current_role"()', '(select public.current_role())');
      execute format('alter policy %I on %I.%I with check (%s)', p.policyname, p.schemaname, p.tablename, v);
    end if;
  end loop;
end $$;