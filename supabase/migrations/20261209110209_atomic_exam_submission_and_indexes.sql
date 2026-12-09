create index if not exists answer_keys_correct_option_idx on public.answer_keys(correct_option_id);
create index if not exists app_settings_updated_by_idx on public.app_settings(updated_by);
create index if not exists attempt_answers_question_idx on public.attempt_answers(question_id);
create index if not exists attempt_answers_selected_option_idx on public.attempt_answers(selected_option_id);
create index if not exists exams_created_by_idx on public.exams(created_by);

revoke execute on function public.is_admin() from PUBLIC, anon;
revoke execute on function public.current_role() from PUBLIC, anon;
grant execute on function public.is_admin() to authenticated;
grant execute on function public.current_role() to authenticated;

create or replace function public.grade_exam_attempt(
  p_attempt_id uuid,
  p_user_id uuid,
  p_answers jsonb
) returns jsonb
language plpgsql
security definer
set search_path = public, pg_temp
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
  if p_user_id is null or p_attempt_id is null then
    raise exception 'Invalid attempt';
  end if;
  if jsonb_typeof(p_answers) <> 'array' or jsonb_array_length(p_answers) > 1000 then
    raise exception 'Invalid answers';
  end if;

  select * into v_attempt
  from public.exam_attempts
  where id = p_attempt_id
  for update;

  if not found or v_attempt.user_id <> p_user_id then
    raise exception 'Attempt not found';
  end if;
  if v_attempt.status <> 'in_progress' then
    raise exception 'Attempt already submitted';
  end if;

  select duration_minutes, published
  into v_duration, v_published
  from public.exams
  where id = v_attempt.exam_id;

  if not coalesce(v_published,false) then
    raise exception 'Exam is not available';
  end if;
  if now() > v_attempt.started_at + make_interval(mins => v_duration) + interval '2 minutes' then
    raise exception 'Time limit exceeded';
  end if;

  select count(*), coalesce(sum(points),0)
  into v_total, v_max
  from public.questions
  where exam_id = v_attempt.exam_id;
  if v_total = 0 then
    raise exception 'Exam has no questions';
  end if;

  for v_q in
    select id, points from public.questions
    where exam_id = v_attempt.exam_id
    order by sort_order, id
  loop
    v_option := null;
    for v_item in select value from jsonb_array_elements(p_answers)
    loop
      if v_item->>'question_id' = v_q.id::text then
        if coalesce(v_item->>'selected_option_id','') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
          v_option := (v_item->>'selected_option_id')::uuid;
        end if;
        exit;
      end if;
    end loop;

    if v_option is not null and not exists (
      select 1 from public.options
      where id = v_option and question_id = v_q.id
    ) then
      v_option := null;
    end if;

    insert into public.attempt_answers(attempt_id, question_id, selected_option_id)
    values (p_attempt_id, v_q.id, v_option)
    on conflict (attempt_id, question_id)
    do update set selected_option_id = excluded.selected_option_id;

    if v_option is not null and exists (
      select 1 from public.answer_keys
      where question_id = v_q.id and correct_option_id = v_option
    ) then
      v_score := v_score + v_q.points;
      v_correct := v_correct + 1;
    end if;
  end loop;

  update public.exam_attempts
  set status = 'submitted',
      submitted_at = now(),
      score = v_score,
      max_score = v_max
  where id = p_attempt_id;

  return jsonb_build_object(
    'score', v_score,
    'max_score', v_max,
    'correct_count', v_correct,
    'total_questions', v_total
  );
end;
$$;

revoke all on function public.grade_exam_attempt(uuid,uuid,jsonb) from PUBLIC, anon, authenticated;
grant execute on function public.grade_exam_attempt(uuid,uuid,jsonb) to service_role;