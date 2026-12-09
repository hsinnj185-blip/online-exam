-- Allow authenticated participants to read category assignments and admins to manage them.
-- RLS policies restrict writes on this table to administrators.
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.exam_category_settings TO authenticated;

-- Edge Functions using the service role also need SQL privileges; RLS is bypassed by service_role.
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE public.exam_category_settings TO service_role;
