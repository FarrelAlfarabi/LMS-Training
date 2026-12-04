-- Security and data privacy fixes from the December 2026 review.
-- Apply after 0001_schema.sql. Safe to run on an empty project.

-- ---------- 1. Nobody signed out can call our functions ----------
revoke execute on all functions in schema public from public, anon;
alter default privileges in schema public revoke execute on functions from public, anon;
grant execute on function my_company(), is_admin() to authenticated;
grant execute on function update_my_profile(text, boolean, boolean), complete_step(uuid), submit_test(uuid, text, jsonb),
  leaderboard(), assign_course(uuid, uuid[], timestamptz), claim_invite() to authenticated;
revoke execute on function award_points(uuid, int, text, text) from authenticated;

-- ---------- 2. Invite emails always stored in lower case ----------
-- The activate function and claim_invite() compare emails; mixed case made invited people unable to log in.
update invites set email = lower(trim(email)) where email <> lower(trim(email));
create or replace function invites_lower_email() returns trigger language plpgsql as $$
begin new.email := lower(trim(new.email)); return new; end $$;
drop trigger if exists invites_lower_email on invites;
create trigger invites_lower_email before insert or update of email on invites
  for each row execute function invites_lower_email();

-- ---------- 3. Column limits on what people can change directly ----------
-- Admins edit name, division, job title and role. Only the employee changes phone, consent and the leaderboard choice
-- (through update_my_profile), so HR cannot tick "consent" on someone's behalf.
revoke update on profiles from authenticated;
grant update (full_name, dept, title, role) on profiles to authenticated;
-- Employees may only mark their own notifications as read, not rewrite their text.
revoke update on notifications from authenticated;
grant update (read_at) on notifications to authenticated;

-- Surveys: the app saves with upsert, which needs an update rule. Only for a course of my own company.
drop policy if exists "own insert" on surveys;
create policy "own insert" on surveys for insert
  with check (user_id = auth.uid() and exists (select 1 from courses c where c.id = course_id and c.company_id = my_company()));
create policy "own update" on surveys for update using (user_id = auth.uid())
  with check (user_id = auth.uid() and exists (select 1 from courses c where c.id = course_id and c.company_id = my_company()));

-- ---------- 4. Step order and test rules are checked on the server ----------
-- Before this, anyone could call complete_step / submit_test directly and skip videos, open the post test early,
-- or retake a post test after passing.

-- True when every step before p_step in its course is done by the signed in person.
create or replace function steps_before_done(p_step uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select not exists (
    select 1 from steps s
    join steps me on me.id = p_step and me.course_id = s.course_id
    where s.position < me.position
      and not exists (select 1 from step_progress sp where sp.user_id = auth.uid() and sp.step_id = s.id))
$$;
revoke execute on function steps_before_done(uuid) from public, anon, authenticated;

create or replace function complete_step(p_step uuid)
returns int language plpgsql security definer set search_path = public as $$
declare s steps; c courses;
begin
  select * into s from steps where id = p_step;
  if s.id is null then raise exception 'step not found'; end if;
  select * into c from courses where id = s.course_id;
  if my_company() is null or c.company_id is distinct from my_company() or not c.published then raise exception 'not allowed'; end if;
  if s.kind not in ('video','pdf') then raise exception 'tests are submitted with submit_test'; end if;
  if not steps_before_done(p_step) then raise exception 'finish the earlier steps first'; end if;
  insert into step_progress(user_id, step_id) values (auth.uid(), p_step) on conflict do nothing;
  return award_points(auth.uid(), s.points, 'Menyelesaikan ' || s.title, 'step:' || p_step);
end $$;

create or replace function submit_test(p_course uuid, p_kind text, p_answers jsonb)
returns json language plpgsql security definer set search_path = public as $$
declare
  c courses; s steps; total int; correct int := 0; score int; v_mark int; used int;
  is_pass boolean; earned int := 0; q record; i int := 0; cert_no text; review jsonb := '[]'::jsonb;
  new_cert boolean := false;
begin
  if p_kind not in ('pre','post') then raise exception 'unknown test'; end if;
  if jsonb_typeof(p_answers) is distinct from 'array' then raise exception 'answers must be a list'; end if;
  select * into c from courses where id = p_course;
  if my_company() is null or c.company_id is distinct from my_company() or not c.published then raise exception 'not allowed'; end if;
  select * into s from steps where course_id = p_course and kind = p_kind order by position limit 1;
  if s.id is null then raise exception 'this class has no % test', p_kind; end if;
  if not steps_before_done(s.id) then raise exception 'finish the earlier steps first'; end if;
  -- One submission at a time per person and course, so two quick clicks cannot use two attempts or beat the limit.
  perform pg_advisory_xact_lock(hashtextextended(auth.uid()::text || p_course::text, 0));
  if exists (select 1 from step_progress where user_id = auth.uid() and step_id = s.id) then raise exception 'test already done'; end if;

  v_mark := coalesce(c.pass_mark, (select pass_mark from companies where id = c.company_id));
  select count(*) into used from attempts where user_id = auth.uid() and course_id = p_course and test_kind = p_kind;
  if p_kind = 'post' and used >= c.max_attempts then raise exception 'no attempts left'; end if;
  if p_kind = 'pre' and used >= 1 then raise exception 'pre test already done'; end if;

  select count(*) into total from questions where course_id = p_course and test_kind = p_kind;
  if total = 0 then raise exception 'no questions yet'; end if;
  for q in select qu.id, qu.position, k.answer from questions qu left join question_keys k on k.question_id = qu.id
           where qu.course_id = p_course and qu.test_kind = p_kind order by qu.position loop
    if jsonb_typeof(p_answers->i) = 'number' and (p_answers->>i)::int = q.answer then correct := correct + 1; end if;
    review := review || jsonb_build_object('chosen', p_answers->i, 'answer', q.answer);
    i := i + 1;
  end loop;
  score := round(correct * 100.0 / total);
  is_pass := case when p_kind = 'post' then score >= v_mark else null end;

  insert into attempts(user_id, course_id, test_kind, score, passed, answers)
  values (auth.uid(), p_course, p_kind, score, is_pass, p_answers);

  if p_kind = 'pre' or is_pass then
    insert into step_progress(user_id, step_id) values (auth.uid(), s.id) on conflict do nothing;
    earned := award_points(auth.uid(), s.points, case when p_kind = 'pre' then 'Mengerjakan pre test ' else 'Lulus post test ' end || c.title, 'test:' || s.id);
  end if;

  if is_pass then
    -- Certificate numbers count up per company; the lock stops two people getting the same number.
    perform pg_advisory_xact_lock(hashtextextended('cert:' || c.company_id::text, 0));
    cert_no := upper((select mark from companies where id = c.company_id)) || '-' || to_char(now(), 'YYYY') || '-' ||
               lpad((select count(*) + 1 from certificates ce join courses co on co.id = ce.course_id where co.company_id = c.company_id)::text, 4, '0');
    insert into certificates(user_id, course_id, number, score) values (auth.uid(), p_course, cert_no, score)
    on conflict (user_id, course_id) do nothing;
    get diagnostics i = row_count;
    new_cert := i > 0;
    if new_cert then
      insert into notifications(user_id, title, body, link) values (auth.uid(), 'Sertifikat terbit', c.title, '/certificates');
    end if;
  end if;

  return json_build_object('score', score, 'correct', correct, 'total', total, 'pass_mark', v_mark,
    'passed', is_pass, 'points', earned, 'attempts_used', used + 1, 'max_attempts', c.max_attempts,
    'review', case when p_kind = 'post' and (is_pass or used + 1 >= c.max_attempts) then review
                   else (select jsonb_agg(jsonb_build_object('chosen', r->'chosen')) from jsonb_array_elements(review) r) end);
end $$;

-- ---------- 5. Leaderboard: a hidden person is really hidden ----------
-- Before: the name was hidden but the person's id and division were still sent, and "Karyawan P." (division initial)
-- pointed at one person in a small team. A null division also turned the label into an empty name.
create or replace function leaderboard()
returns table(rank bigint, user_id uuid, name text, dept text, points bigint, is_me boolean)
language sql stable security definer set search_path = public as $$
  select rank() over (order by coalesce(sum(l.amount),0) desc) as rank,
         case when p.hide_on_leaderboard and p.id <> auth.uid() then null else p.id end,
         case when p.hide_on_leaderboard and p.id <> auth.uid() then 'Nama disembunyikan' else p.full_name end,
         case when p.hide_on_leaderboard and p.id <> auth.uid() then null else p.dept end,
         coalesce(sum(l.amount),0),
         p.id = auth.uid()
  from profiles p left join points_ledger l on l.user_id = p.id
  where p.company_id = my_company() and p.role = 'learner'
  group by p.id order by 5 desc, 3;
$$;

-- ---------- 6. Assign: no double notifications when a name is picked twice ----------
create or replace function assign_course(p_course uuid, p_users uuid[], p_due timestamptz)
returns int language plpgsql security definer set search_path = public as $$
declare n int; t text; ids uuid[];
begin
  if not is_admin() then raise exception 'not allowed'; end if;
  select title into t from courses where id = p_course and company_id = my_company();
  if t is null then raise exception 'course not found'; end if;
  select array_agg(distinct p.id) into ids from unnest(p_users) u join profiles p on p.id = u and p.company_id = my_company();
  if ids is null then return 0; end if;
  insert into assignments(company_id, course_id, user_id, due_at)
  select my_company(), p_course, u, p_due from unnest(ids) u
  on conflict (course_id, user_id) do update set due_at = excluded.due_at;
  get diagnostics n = row_count;
  insert into notifications(user_id, title, body, link)
  select u, 'Kelas baru ditugaskan', t || case when p_due is null then '' else ' · tenggat ' || to_char(p_due at time zone 'Asia/Jakarta', 'DD Mon YYYY') end, '/class/' || p_course
  from unnest(ids) u;
  return n;
end $$;

-- ---------- 7. First login only for a confirmed email ----------
create or replace function claim_invite()
returns void language plpgsql security definer set search_path = public as $$
declare inv invites; em text; confirmed timestamptz;
begin
  if auth.uid() is null then raise exception 'not signed in'; end if;
  if exists (select 1 from profiles where id = auth.uid()) then return; end if;
  select email, email_confirmed_at into em, confirmed from auth.users where id = auth.uid();
  if confirmed is null then raise exception 'email not confirmed'; end if;
  select * into inv from invites where email = lower(em) and status = 'sent' order by created_at limit 1;
  if inv.id is null then raise exception 'no invite for this email'; end if;
  insert into profiles(id, company_id, full_name, email, dept, title, role)
  values (auth.uid(), inv.company_id, inv.full_name, lower(em), inv.dept, inv.title, inv.role);
  update invites set status = 'active', user_id = auth.uid() where id = inv.id;
end $$;

-- ---------- 8. Save a test in one go ----------
-- The app used to delete every question and then insert the new ones in separate calls. If the second call failed,
-- the test was left empty. This does both in one transaction. Runs with the caller's rights, so row level security applies.
create or replace function save_questions(p_course uuid, p_kind text, p_items jsonb)
returns int language plpgsql security invoker set search_path = public as $$
declare it jsonb; pos int := 0; qid uuid;
begin
  if not is_admin() then raise exception 'not allowed'; end if;
  if p_kind not in ('pre','post') then raise exception 'unknown test'; end if;
  if not exists (select 1 from courses where id = p_course and company_id = my_company()) then raise exception 'course not found'; end if;
  delete from questions where course_id = p_course and test_kind = p_kind;
  for it in select value from jsonb_array_elements(coalesce(p_items, '[]'::jsonb)) loop
    if jsonb_array_length(it->'options') < 2 then raise exception 'question % needs at least 2 options', pos + 1; end if;
    if (it->>'answer')::int not between 0 and jsonb_array_length(it->'options') - 1 then raise exception 'question % has no valid answer', pos + 1; end if;
    insert into questions(course_id, test_kind, position, body, options)
    values (p_course, p_kind, pos, it->>'body', array(select jsonb_array_elements_text(it->'options')))
    returning id into qid;
    insert into question_keys(question_id, answer) values (qid, (it->>'answer')::int);
    pos := pos + 1;
  end loop;
  return pos;
end $$;
grant execute on function save_questions(uuid, text, jsonb) to authenticated;

-- ---------- 9. File storage: private training files, one folder per company ----------
-- Before: the bucket was public (anyone with a link could watch internal training videos), and any company's HR admin
-- could upload to or delete files of every other company.
update storage.buckets set public = false where id = 'course-media';
drop policy if exists "admins upload media" on storage.objects;
drop policy if exists "admins delete media" on storage.objects;
create policy "company reads own media" on storage.objects for select to authenticated
  using (bucket_id = 'course-media' and (storage.foldername(name))[1] = my_company()::text);
create policy "admins upload own media" on storage.objects for insert to authenticated
  with check (bucket_id = 'course-media' and is_admin() and (storage.foldername(name))[1] = my_company()::text);
create policy "admins delete own media" on storage.objects for delete to authenticated
  using (bucket_id = 'course-media' and is_admin() and (storage.foldername(name))[1] = my_company()::text);

-- Company logos are not secret, so they stay public, but only a company's own admin can write its folder.
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('company-logos', 'company-logos', true, 1048576, array['image/png','image/jpeg','image/webp'])
on conflict (id) do nothing;
create policy "admins upload own logo" on storage.objects for insert to authenticated
  with check (bucket_id = 'company-logos' and is_admin() and (storage.foldername(name))[1] = my_company()::text);
create policy "admins delete own logo" on storage.objects for delete to authenticated
  using (bucket_id = 'company-logos' and is_admin() and (storage.foldername(name))[1] = my_company()::text);
