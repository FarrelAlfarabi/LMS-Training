-- Security checks for the database rules. Each block says what should happen.
-- Run with: bash supabase/tests/run.sh   (needs a local PostgreSQL 15 or 16; uses a stub of Supabase auth and storage)
\set ON_ERROR_STOP 0
\set QUIET 1
-- second company with its own admin, plus a file of company A
insert into companies(id,name,mark) values ('00000000-0000-0000-0000-0000000000bb','Other Co','OC');
insert into auth.users(id,email,email_confirmed_at) values ('00000000-0000-0000-0000-00000000b0b0','boss@other.example',now());
insert into profiles(id,company_id,full_name,email,role,consent_at) values ('00000000-0000-0000-0000-00000000b0b0','00000000-0000-0000-0000-0000000000bb','Other Boss','boss@other.example','admin',now());
insert into storage.objects(bucket_id,name) values ('course-media','4ee0506a-cb1b-5373-921e-18237f7af9e2/secret.mp4');
-- hidden person with no division
update profiles set dept = null where id = '248a9908-6080-5c6a-9abc-7aef86192e41';
-- unconfirmed signup that matches an invite
insert into auth.users(id,email,email_confirmed_at) values ('00000000-0000-0000-0000-00000000cccc','maya.anggraini@contohsejahtera.example',null);

\echo '== T1 leaderboard: rows for hidden people (as Rina)'
begin; set local role authenticated; set local request.jwt.claim.sub = '3496a3bf-e75b-56cc-b26e-2c09a7fe13a6';
select name, user_id is not null as has_id, dept from leaderboard() where name is null or name like 'Karyawan%' or name like 'Nama%';
rollback;

\echo '== T2 Rina opens post test of PDP class without doing any step (expect refused)'
begin; set local role authenticated; set local request.jwt.claim.sub = '3496a3bf-e75b-56cc-b26e-2c09a7fe13a6';
select (submit_test('22c7afaa-bbfa-5527-bd3b-5c0ee281187e','post','[0,0,0,0,0]'::jsonb))->>'score' as post_score_without_steps;
rollback;

\echo '== T3 Rina marks the last video done while earlier steps are open (expect refused)'
begin; set local role authenticated; set local request.jwt.claim.sub = '3496a3bf-e75b-56cc-b26e-2c09a7fe13a6';
select complete_step((select id from steps where course_id='22c7afaa-bbfa-5527-bd3b-5c0ee281187e' and kind in ('video','pdf') order by position desc limit 1)) as points;
rollback;

\echo '== T4 Other company admin deletes company A training file (expect 0 rows)'
begin; set local role authenticated; set local request.jwt.claim.sub = '00000000-0000-0000-0000-00000000b0b0';
with d as (delete from storage.objects where name like '4ee0506a%' returning 1) select count(*) as deleted_rows from d;
rollback;

\echo '== T5 HR admin ticks consent for an employee (expect refused)'
begin; set local role authenticated; set local request.jwt.claim.sub = '546387f0-5a9c-542a-8eaf-852bee23097d';
update profiles set consent_at = now(), hide_on_leaderboard = false where id = '7a93ca31-0934-5af4-a2e6-cecfa165f4ff';
rollback;

\echo '== T6 Rina rewrites the text of her own notification (expect refused)'
begin; set local role authenticated; set local request.jwt.claim.sub = '3496a3bf-e75b-56cc-b26e-2c09a7fe13a6';
update notifications set title = 'changed' where user_id = auth.uid();
rollback;

\echo '== T7 Rina sends a survey twice, the app way (upsert) (expect ok both times)'
begin; set local role authenticated; set local request.jwt.claim.sub = '3496a3bf-e75b-56cc-b26e-2c09a7fe13a6';
insert into surveys(user_id,course_id,rating) values (auth.uid(),'b3baf845-ab0b-538d-a059-40cd44b78902',4) on conflict (user_id,course_id) do update set rating = excluded.rating;
insert into surveys(user_id,course_id,rating) values (auth.uid(),'b3baf845-ab0b-538d-a059-40cd44b78902',5) on conflict (user_id,course_id) do update set rating = excluded.rating;
select 'survey rating now ' || rating from surveys where user_id = auth.uid() and course_id = 'b3baf845-ab0b-538d-a059-40cd44b78902';
rollback;

\echo '== T8 Rina retakes the post test of a class she already passed (expect refused)'
begin; set local role authenticated; set local request.jwt.claim.sub = '3496a3bf-e75b-56cc-b26e-2c09a7fe13a6';
update courses set max_attempts = 9 where id = 'b3baf845-ab0b-538d-a059-40cd44b78902';
select (submit_test('b3baf845-ab0b-538d-a059-40cd44b78902','post','[0,0,0,0,0]'::jsonb))->>'score' as retake_score;
rollback;

\echo '== T9 Signed out visitor calls claim_invite (expect permission denied)'
begin; set local role anon; select claim_invite(); rollback;

\echo '== T10 Unconfirmed signup with an invited email claims the invite (expect refused)'
begin; set local role authenticated; set local request.jwt.claim.sub = '00000000-0000-0000-0000-00000000cccc';
select claim_invite(); select 'profile created for ' || full_name from profiles where id = auth.uid();
rollback;

\echo '== T12 Learner reads answer keys (expect 0)'
begin; set local role authenticated; set local request.jwt.claim.sub = '3496a3bf-e75b-56cc-b26e-2c09a7fe13a6';
select count(*) as keys_visible from question_keys;
rollback;

insert into storage.objects(bucket_id,name) values ('course-media','4ee0506a-cb1b-5373-921e-18237f7af9e2/x.mp4');
insert into companies(id,name,mark) values ('00000000-0000-0000-0000-0000000000bb','Other Co','OC') on conflict do nothing;
insert into auth.users(id,email,email_confirmed_at) values ('00000000-0000-0000-0000-00000000b0b0','boss@other.example',now()) on conflict do nothing;
insert into profiles(id,company_id,full_name,email,role,consent_at) values ('00000000-0000-0000-0000-00000000b0b0','00000000-0000-0000-0000-0000000000bb','Other Boss','boss@other.example','admin',now()) on conflict do nothing;
\echo '-- S1 company A admin deletes own file'
begin; set local role authenticated; set local request.jwt.claim.sub = '546387f0-5a9c-542a-8eaf-852bee23097d';
with d as (delete from storage.objects where name like '4ee0506a%' returning 1) select count(*) deleted from d; rollback;
\echo '-- S2 other company admin uploads into company A folder'
begin; set local role authenticated; set local request.jwt.claim.sub = '00000000-0000-0000-0000-00000000b0b0';
insert into storage.objects(bucket_id,name) values ('course-media','4ee0506a-cb1b-5373-921e-18237f7af9e2/fake.mp4'); select 'upload went through'; rollback;
\echo '-- S3 bucket public?'
select id, public from storage.buckets;

\echo '== A1 admin saves a test in one call; learner tries the same (expect 3, then refused)'
begin; set local role authenticated; set local request.jwt.claim.sub = '546387f0-5a9c-542a-8eaf-852bee23097d';
select save_questions('6e12e03f-c69b-5c31-876f-5dfb63eda860','pre','[{"body":"a","options":["x","y"],"answer":1},{"body":"b","options":["x","y","z"],"answer":2},{"body":"c","options":["x","y"],"answer":0}]');
set local request.jwt.claim.sub = '3496a3bf-e75b-56cc-b26e-2c09a7fe13a6';
select save_questions('6e12e03f-c69b-5c31-876f-5dfb63eda860','pre','[]');
rollback;
\echo '== A2 bad answer index is refused and nothing is deleted'
begin; set local role authenticated; set local request.jwt.claim.sub = '546387f0-5a9c-542a-8eaf-852bee23097d';
select save_questions('2f4e694a-43b3-5095-87fd-ede8baf7ce03','pre','[{"body":"a","options":["x","y"],"answer":5}]');
rollback;
select 'questions still there: ' || count(*) from questions where course_id='2f4e694a-43b3-5095-87fd-ede8baf7ce03' and test_kind='pre';
\echo '== A3 Rina finishes the stress class steps in order then passes post test'
begin; set local role authenticated; set local request.jwt.claim.sub = '3496a3bf-e75b-56cc-b26e-2c09a7fe13a6';
select s.kind, s.position, exists(select 1 from step_progress sp where sp.user_id=auth.uid() and sp.step_id=s.id) done from steps s where course_id='2f4e694a-43b3-5095-87fd-ede8baf7ce03' order by position;
reset role;
create temp table k as select jsonb_agg(k.answer order by q.position) a from questions q join question_keys k on k.question_id=q.id where q.course_id='2f4e694a-43b3-5095-87fd-ede8baf7ce03' and q.test_kind='post';
grant select on k to authenticated;
set local role authenticated;
select submit_test('2f4e694a-43b3-5095-87fd-ede8baf7ce03','post',(select a from k))::jsonb - 'review' as result;
select number from certificates where user_id = auth.uid() and course_id='2f4e694a-43b3-5095-87fd-ede8baf7ce03';
rollback;
