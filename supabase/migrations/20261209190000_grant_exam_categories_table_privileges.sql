-- REST access was blocked by missing SQL table grants even though RLS policies existed.
GRANT USAGE ON SCHEMA public TO authenticated, service_role;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.exam_categories TO authenticated;
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.exam_categories TO service_role;
