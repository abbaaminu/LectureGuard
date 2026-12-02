-- ============================================================================
-- LectureGuard QA v3 — independent RLS / privacy verification
--
-- Written from scratch for the v3 review. Applies every migration in
-- supabase/migrations to a disposable PostgreSQL 16 database, seeds a
-- two-teacher / two-student school, then impersonates anon, student, teacher
-- and admin to check row visibility, write denial, face-template privacy,
-- consent withdrawal and retention purge.
--
-- Requirements:
--   * The cluster roles `anon` and `authenticated` must exist (the section
--     below creates them when missing, outside the test transaction).
--   * Run from the repository root so the relative \ir paths resolve:
--       psql -v ON_ERROR_STOP=1 -f qa/rls_verify_v3.sql
--   * PostgreSQL 16 is required by the migrations (gen_random_uuid, pgcrypto).
--
-- Every assertion prints PASS; the first failure aborts with a FAIL message.
-- The transaction is rolled back, leaving the database untouched.
-- ============================================================================
\set ON_ERROR_STOP on
\pset pager off

DO $$
BEGIN
  IF current_setting('server_version_num')::int < 160000 THEN
    RAISE EXCEPTION 'PostgreSQL 16+ required, found %',
      current_setting('server_version');
  END IF;
END
$$;

-- Cluster-level roles (cannot be created inside the test transaction).
DO $$
BEGIN
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'anon') THEN
    CREATE ROLE anon NOLOGIN;
  END IF;
  IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'authenticated') THEN
    CREATE ROLE authenticated NOLOGIN;
  END IF;
END
$$;

BEGIN;

-- Supabase-provided objects used by the migrations. Only the columns the
-- migrations reference are modelled here.
CREATE SCHEMA IF NOT EXISTS auth;
CREATE TABLE IF NOT EXISTS auth.users (
  id UUID PRIMARY KEY,
  email TEXT,
  raw_user_meta_data JSONB DEFAULT '{}'::jsonb,
  raw_app_meta_data JSONB DEFAULT '{}'::jsonb
);
CREATE OR REPLACE FUNCTION auth.uid() RETURNS UUID
LANGUAGE sql STABLE
AS $$ SELECT NULLIF(current_setting('request.jwt.claim.sub', TRUE), '')::uuid $$;
GRANT USAGE ON SCHEMA auth TO anon, authenticated;

\echo '--- applying supabase/migrations/*.sql in order'
\ir ../supabase/migrations/001_lectureguard_schema.sql
\ir ../supabase/migrations/002_fix_rls_and_views.sql
\ir ../supabase/migrations/003_school_settings_and_analytics.sql
\ir ../supabase/migrations/004_harden_teacher_submission_logs.sql
\ir ../supabase/migrations/005_school_settings_left_join.sql
\ir ../supabase/migrations/006_grants_and_role_provisioning.sql
\ir ../supabase/migrations/007_teacher_update_own_lecture_schedule.sql
\ir ../supabase/migrations/008_teacher_enrollment_and_staff_scope.sql
\ir ../supabase/migrations/009_student_face_identity.sql
\ir ../supabase/migrations/010_teacher_revoke_student_face_templates.sql
\ir ../supabase/migrations/011_face_privacy_and_cloud_sync.sql

-- ----------------------------------------------------------------------------
-- Assertion helpers
-- ----------------------------------------------------------------------------
CREATE FUNCTION pg_temp.ok_int(p_label TEXT, p_actual BIGINT, p_expected BIGINT)
RETURNS VOID LANGUAGE plpgsql AS $$
BEGIN
  IF p_actual IS DISTINCT FROM p_expected THEN
    RAISE EXCEPTION 'FAIL %: expected % but got %', p_label, p_expected, p_actual;
  END IF;
  RAISE NOTICE 'PASS %', p_label;
END
$$;

CREATE FUNCTION pg_temp.ok_true(p_label TEXT, p_actual BOOLEAN)
RETURNS VOID LANGUAGE plpgsql AS $$
BEGIN
  IF p_actual IS DISTINCT FROM TRUE THEN
    RAISE EXCEPTION 'FAIL %: expected true but got %', p_label, p_actual;
  END IF;
  RAISE NOTICE 'PASS %', p_label;
END
$$;

CREATE FUNCTION pg_temp.ok_denied(p_label TEXT, p_sql TEXT)
RETURNS VOID LANGUAGE plpgsql AS $$
BEGIN
  BEGIN
    EXECUTE p_sql;
  EXCEPTION WHEN insufficient_privilege THEN
    RAISE NOTICE 'PASS % (denied with 42501)', p_label;
    RETURN;
  END;
  RAISE EXCEPTION 'FAIL %: statement was allowed but should have been denied',
    p_label;
END
$$;

\echo '--- schema and privilege shape'
SELECT pg_temp.ok_int('11 migrations applied: 11 public tables',
  (SELECT count(*) FROM information_schema.tables
    WHERE table_schema = 'public' AND table_type = 'BASE TABLE'), 11);
SELECT pg_temp.ok_int('face identity columns present',
  (SELECT count(*) FROM information_schema.columns
    WHERE table_schema = 'public'
      AND ((table_name = 'students' AND column_name = 'departed_at')
        OR (table_name = 'attendance_records'
            AND column_name IN ('identity_method', 'match_score'))
        OR (table_name = 'school_settings'
            AND column_name = 'face_template_retention_months'))), 4);
SELECT pg_temp.ok_true('template audit trigger installed',
  EXISTS (SELECT 1 FROM pg_trigger
           WHERE tgname = 'audit_student_face_template_insert'
             AND NOT tgisinternal));
SELECT pg_temp.ok_true('anon may SELECT core tables',
  has_table_privilege('anon', 'public.students', 'SELECT')
  AND has_table_privilege('anon', 'public.attendance_records', 'SELECT'));
SELECT pg_temp.ok_true('anon cannot write core tables',
  NOT has_table_privilege('anon', 'public.students', 'INSERT')
  AND NOT has_table_privilege('anon', 'public.attendance_records', 'INSERT')
  AND NOT has_table_privilege('anon', 'public.attendance_records', 'UPDATE')
  AND NOT has_table_privilege('anon', 'public.student_biometric_consents',
                              'INSERT'));
SELECT pg_temp.ok_true('authenticated can write attendance',
  has_table_privilege('authenticated', 'public.attendance_records', 'INSERT')
  AND has_table_privilege('authenticated', 'public.students', 'UPDATE'));
SELECT pg_temp.ok_true('authenticated cannot rewrite face templates',
  NOT has_table_privilege('authenticated', 'public.student_face_templates',
                          'UPDATE')
  AND NOT has_table_privilege('authenticated', 'public.student_face_templates',
                              'DELETE'));
SELECT pg_temp.ok_true('school face key table is closed to clients',
  NOT has_table_privilege('authenticated', 'public.school_biometric_settings',
                          'SELECT')
  AND NOT has_table_privilege('anon', 'public.school_biometric_settings',
                              'SELECT'));
SELECT pg_temp.ok_true('biometric audit is append-only for clients',
  has_table_privilege('authenticated', 'public.student_biometric_audit',
                      'SELECT')
  AND NOT has_table_privilege('authenticated', 'public.student_biometric_audit',
                              'INSERT')
  AND NOT has_table_privilege('authenticated', 'public.student_biometric_audit',
                              'UPDATE')
  AND NOT has_table_privilege('authenticated', 'public.student_biometric_audit',
                              'DELETE'));
SELECT pg_temp.ok_true('anon cannot execute any face RPC',
  NOT has_function_privilege('anon',
    'public.ensure_school_face_template_key(text)', 'EXECUTE')
  AND NOT has_function_privilege('anon',
    'public.teacher_withdraw_student_biometric_consent(uuid)', 'EXECUTE')
  AND NOT has_function_privilege('anon',
    'public.admin_withdraw_and_purge_student_face_data(uuid,text)', 'EXECUTE')
  AND NOT has_function_privilege('anon',
    'public.purge_expired_face_templates()', 'EXECUTE'));

-- ----------------------------------------------------------------------------
-- Fixtures (inserted as the migration owner; RLS does not apply to the owner).
-- ----------------------------------------------------------------------------
INSERT INTO auth.users (id, email, raw_user_meta_data, raw_app_meta_data)
VALUES
  ('11111111-1111-4111-8111-111111111111', 'admin@example.test',
   '{"full_name":"Ada Admin"}', '{"role":"admin"}'),
  ('22222222-2222-4222-8222-222222222222', 'teacher1@example.test',
   '{"full_name":"Tom Teacher"}', '{"role":"teacher"}'),
  ('33333333-3333-4333-8333-333333333333', 'teacher2@example.test',
   '{"full_name":"Tara Teacher"}', '{"role":"teacher"}'),
  ('44444444-4444-4444-8444-444444444444', 'student1@example.test',
   '{"full_name":"Sam Student"}', '{"role":"student"}'),
  ('55555555-5555-4555-8555-555555555555', 'student2@example.test',
   '{"full_name":"Sara Student"}', '{"role":"student"}');

SELECT pg_temp.ok_int('profiles provisioned from trusted app metadata',
  (SELECT count(*) FROM public.profiles
    WHERE role IN ('admin', 'teacher', 'student')), 5);
SELECT pg_temp.ok_true('self-asserted metadata cannot promote a profile',
  NOT EXISTS (SELECT 1 FROM public.profiles
               WHERE email = 'student1@example.test' AND role <> 'student'));

INSERT INTO public.students (id, profile_id, student_code, first_name,
  last_name, grade_level, homeroom)
VALUES
  ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
   '44444444-4444-4444-8444-444444444444', 'STU-1', 'Sam', 'Student', 11,
   'HR-A'),
  ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',
   '55555555-5555-4555-8555-555555555555', 'STU-2', 'Sara', 'Student', 12,
   'HR-B');

INSERT INTO public.lectures (id, course_code, title, teacher_id, room_number,
  period_number, academic_term)
VALUES
  ('cccccccc-cccc-4ccc-8ccc-cccccccccccc', 'BIO-1', 'Biology 1',
   '22222222-2222-4222-8222-222222222222', 'R1', 3, '2026-T2'),
  ('dddddddd-dddd-4ddd-8ddd-dddddddddddd', 'CHE-2', 'Chemistry 2',
   '33333333-3333-4333-8333-333333333333', 'R2', 4, '2026-T2');

INSERT INTO public.enrollments (lecture_id, student_id) VALUES
  ('cccccccc-cccc-4ccc-8ccc-cccccccccccc',
   'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'),
  ('dddddddd-dddd-4ddd-8ddd-dddddddddddd',
   'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb');

INSERT INTO public.attendance_sessions (id, lecture_id, teacher_id,
  session_date, state, device_id)
VALUES
  ('eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee',
   'cccccccc-cccc-4ccc-8ccc-cccccccccccc',
   '22222222-2222-4222-8222-222222222222', DATE '2026-11-30', 'completed',
   'device-t1'),
  ('ffffffff-ffff-4fff-8fff-ffffffffffff',
   'cccccccc-cccc-4ccc-8ccc-cccccccccccc',
   '22222222-2222-4222-8222-222222222222', DATE '2026-12-01', 'completed',
   'device-t1'),
  ('1a1a1a1a-1a1a-4a1a-8a1a-1a1a1a1a1a1a',
   'dddddddd-dddd-4ddd-8ddd-dddddddddddd',
   '33333333-3333-4333-8333-333333333333', DATE '2026-11-30', 'completed',
   'device-t2');

INSERT INTO public.attendance_records (id, session_id, lecture_id, student_id,
  status, checked_in_at, biometric_verified, biometric_method,
  identity_method, match_score)
VALUES
  ('2a2a2a2a-2a2a-4a2a-8a2a-2a2a2a2a2a2a',
   'eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee',
   'cccccccc-cccc-4ccc-8ccc-cccccccccccc',
   'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 'present', NOW(), TRUE,
   'face_id', 'face_match', 0.91),
  ('3a3a3a3a-3a3a-4a3a-8a3a-3a3a3a3a3a3a',
   '1a1a1a1a-1a1a-4a1a-8a1a-1a1a1a1a1a1a',
   'dddddddd-dddd-4ddd-8ddd-dddddddddddd',
   'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', 'late', NOW(), TRUE,
   'manual_override', 'teacher_pin_override', NULL);

SELECT pg_temp.ok_int('fixtures inserted (2 students + 2 lectures + 3 sessions '
  || '+ 2 records + 2 enrollments)',
  (SELECT count(*) FROM public.students)
  + (SELECT count(*) FROM public.lectures)
  + (SELECT count(*) FROM public.attendance_sessions)
  + (SELECT count(*) FROM public.attendance_records)
  + (SELECT count(*) FROM public.enrollments), 11);


-- ----------------------------------------------------------------------------
-- Teacher 1: owns Biology 1 and student 1
-- ----------------------------------------------------------------------------
\echo '--- persona: teacher 1'
RESET ROLE;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub',
  '22222222-2222-4222-8222-222222222222', TRUE);

SELECT pg_temp.ok_int('teacher sees only own lecture',
  (SELECT count(*) FROM public.lectures), 1);
SELECT pg_temp.ok_int('teacher sees only own roster students',
  (SELECT count(*) FROM public.students), 1);
SELECT pg_temp.ok_int('teacher sees own two sessions',
  (SELECT count(*) FROM public.attendance_sessions), 2);
SELECT pg_temp.ok_int('teacher sees own roster attendance records',
  (SELECT count(*) FROM public.attendance_records), 1);
SELECT pg_temp.ok_int('teacher cannot see the other teacher''s student',
  (SELECT count(*) FROM public.students
    WHERE id = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'), 0);
SELECT pg_temp.ok_int('teacher sees no audit rows',
  (SELECT count(*) FROM public.student_biometric_audit), 0);
SELECT pg_temp.ok_int('teacher sees no other-roster consents or templates',
  (SELECT count(*) FROM public.student_biometric_consents)
  + (SELECT count(*) FROM public.student_face_templates), 0);

SELECT pg_temp.ok_int('teacher submission log RPC returns own sessions',
  (SELECT count(*) FROM public.teacher_submission_logs(50, 0)), 2);
SELECT pg_temp.ok_denied('teacher cannot read the submission-log view',
  'SELECT * FROM public.v_teacher_submission_logs LIMIT 1');

SELECT pg_temp.ok_denied('teacher cannot enroll a record for a non-roster '
  || 'student',
  $$INSERT INTO public.attendance_records
      (session_id, lecture_id, student_id, status)
    VALUES ('eeeeeeee-eeee-4eee-8eee-eeeeeeeeeeee',
            'cccccccc-cccc-4ccc-8ccc-cccccccccccc',
            'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', 'present')$$);
SELECT pg_temp.ok_denied('teacher cannot enroll outside enrolled roster '
  || 'via template insert',
  $$INSERT INTO public.student_face_templates
      (student_id, embedding, model_version, created_by)
    VALUES ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', '\x00'::bytea,
            'qa-model', '22222222-2222-4222-8222-222222222222')$$);
SELECT pg_temp.ok_denied('teacher cannot insert a template without consent',
  $$INSERT INTO public.student_face_templates
      (student_id, embedding, model_version, created_by)
    VALUES ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', '\x00'::bytea,
            'qa-model', '22222222-2222-4222-8222-222222222222')$$);

SELECT pg_temp.ok_int('teacher opens the school face key',
  length(public.ensure_school_face_template_key(repeat('k', 64))), 64);
SELECT pg_temp.ok_denied('teacher cannot read the school key table directly',
  'SELECT * FROM public.school_biometric_settings');
SELECT pg_temp.ok_denied('teacher cannot purge retained templates',
  'SELECT public.purge_expired_face_templates()');

-- Consent + template for the teacher's own student (the happy path).
INSERT INTO public.student_biometric_consents (student_id, consent_given_by,
  consent_type)
VALUES ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 'guardian@example.test',
        'guardian');

INSERT INTO public.student_face_templates (student_id, embedding,
  model_version, quality_score, created_by)
VALUES ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',
        decode('02a1b2c3d4e5', 'hex'),
        'opencv-sface-2021dec-128-fp32-align2', 0.88,
        '22222222-2222-4222-8222-222222222222');

SELECT pg_temp.ok_int('teacher reads exactly one own template',
  (SELECT count(*) FROM public.student_face_templates), 1);
SELECT pg_temp.ok_int('enrollment trigger stamps face_enrolled_at',
  (SELECT count(*) FROM public.students
    WHERE id = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
      AND face_enrolled_at IS NOT NULL), 1);

SELECT pg_temp.ok_int('teacher revokes own template',
  public.teacher_revoke_student_face_templates(
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'), 1);

-- ----------------------------------------------------------------------------
-- Student 1: sees only their own record
-- ----------------------------------------------------------------------------
\echo '--- persona: student 1'
RESET ROLE;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub',
  '44444444-4444-4444-8444-444444444444', TRUE);

SELECT pg_temp.ok_int('student sees only their own student row',
  (SELECT count(*) FROM public.students), 1);
SELECT pg_temp.ok_int('student cannot read a classmate row',
  (SELECT count(*) FROM public.students
    WHERE id = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'), 0);
SELECT pg_temp.ok_int('student sees only their enrolled lecture',
  (SELECT count(*) FROM public.lectures), 1);
SELECT pg_temp.ok_int('student sees sessions for that lecture',
  (SELECT count(*) FROM public.attendance_sessions), 2);
SELECT pg_temp.ok_int('student sees only their own attendance record',
  (SELECT count(*) FROM public.attendance_records), 1);
SELECT pg_temp.ok_int('student cannot read a classmate attendance record',
  (SELECT count(*) FROM public.attendance_records
    WHERE student_id = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'), 0);
SELECT pg_temp.ok_int('student summary view exposes exactly one row',
  (SELECT count(*) FROM public.v_student_attendance_summary), 1);
SELECT pg_temp.ok_int('student summary view is own record',
  (SELECT count(*) FROM public.v_student_attendance_summary
    WHERE student_code = 'STU-1'), 1);
SELECT pg_temp.ok_int('student sees no face templates, consents or audit',
  (SELECT count(*) FROM public.student_face_templates)
  + (SELECT count(*) FROM public.student_biometric_consents)
  + (SELECT count(*) FROM public.student_biometric_audit), 0);

SELECT pg_temp.ok_denied('student cannot read the staff submission log',
  'SELECT * FROM public.v_teacher_submission_logs LIMIT 1');
SELECT pg_temp.ok_int('student submission-log RPC returns no rows',
  (SELECT count(*) FROM public.teacher_submission_logs(50, 0)), 0);

SELECT pg_temp.ok_denied('student cannot write attendance records',
  $$INSERT INTO public.attendance_records
      (session_id, lecture_id, student_id, status)
    VALUES ('ffffffff-ffff-4fff-8fff-ffffffffffff',
            'cccccccc-cccc-4ccc-8ccc-cccccccccccc',
            'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 'present')$$);
SELECT pg_temp.ok_denied('student cannot insert a face template',
  $$INSERT INTO public.student_face_templates
      (student_id, embedding, model_version, created_by)
    VALUES ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', '\x00'::bytea,
            'qa-model', '44444444-4444-4444-8444-444444444444')$$);
SELECT pg_temp.ok_denied('student cannot open the school face key',
  $$SELECT public.ensure_school_face_template_key(repeat('s', 64))$$);
SELECT pg_temp.ok_denied('student cannot withdraw consent',
  $$SELECT public.teacher_withdraw_student_biometric_consent(
      'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa')$$);
SELECT pg_temp.ok_denied('student cannot purge face data',
  $$SELECT public.admin_withdraw_and_purge_student_face_data(
      'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 'qa')$$);
SELECT pg_temp.ok_denied('student cannot run the retention purge',
  'SELECT public.purge_expired_face_templates()');

-- ----------------------------------------------------------------------------
-- Anonymous: no rows anywhere
-- ----------------------------------------------------------------------------
\echo '--- persona: anon'
RESET ROLE;
SET LOCAL ROLE anon;
SELECT set_config('request.jwt.claim.sub', '', TRUE);

SELECT pg_temp.ok_int('anon sees no core rows',
  (SELECT count(*) FROM public.students)
  + (SELECT count(*) FROM public.lectures)
  + (SELECT count(*) FROM public.enrollments)
  + (SELECT count(*) FROM public.attendance_sessions)
  + (SELECT count(*) FROM public.attendance_records), 0);
SELECT pg_temp.ok_int('anon sees no face templates or consents',
  (SELECT count(*) FROM public.student_face_templates)
  + (SELECT count(*) FROM public.student_biometric_consents), 0);
SELECT pg_temp.ok_denied('anon cannot read the biometric audit',
  'SELECT * FROM public.student_biometric_audit');
SELECT pg_temp.ok_denied('anon cannot execute the staff submission log',
  'SELECT * FROM public.teacher_submission_logs(10, 0)');
SELECT pg_temp.ok_denied('anon cannot run the retention purge',
  'SELECT public.purge_expired_face_templates()');
SELECT pg_temp.ok_denied('anon cannot open the school face key',
  $$SELECT public.ensure_school_face_template_key(repeat('a', 64))$$);

-- ----------------------------------------------------------------------------
-- Teacher 2: symmetrical isolation plus a second template for the admin tests
-- ----------------------------------------------------------------------------
\echo '--- persona: teacher 2'
RESET ROLE;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub',
  '33333333-3333-4333-8333-333333333333', TRUE);

SELECT pg_temp.ok_int('teacher 2 sees own roster only',
  (SELECT count(*) FROM public.students), 1);
SELECT pg_temp.ok_int('teacher 2 cannot read teacher 1 template',
  (SELECT count(*) FROM public.student_face_templates
    WHERE student_id = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'), 0);

INSERT INTO public.student_biometric_consents (student_id, consent_given_by,
  consent_type)
VALUES ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', 'self', 'self');
INSERT INTO public.student_face_templates (student_id, embedding,
  model_version, quality_score, created_by)
VALUES ('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', decode('02ffeeddccbbaa', 'hex'),
        'opencv-sface-2021dec-128-fp32-align2', 0.81,
        '33333333-3333-4333-8333-333333333333');

-- ----------------------------------------------------------------------------
-- Admin: school-wide reporting, no embedding access, purge authority
-- ----------------------------------------------------------------------------
\echo '--- persona: admin'
RESET ROLE;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub',
  '11111111-1111-4111-8111-111111111111', TRUE);

SELECT pg_temp.ok_int('admin sees the whole school',
  (SELECT count(*) FROM public.students)
  + (SELECT count(*) FROM public.attendance_sessions)
  + (SELECT count(*) FROM public.attendance_records), 7);
SELECT pg_temp.ok_int('admin cannot select face template bytes',
  (SELECT count(*) FROM public.student_face_templates), 0);
SELECT pg_temp.ok_int('admin sees both consents',
  (SELECT count(*) FROM public.student_biometric_consents), 2);
SELECT pg_temp.ok_int('admin sees both enrollment audit rows',
  (SELECT count(*) FROM public.student_biometric_audit), 2);
SELECT pg_temp.ok_int('admin submission log covers every session',
  (SELECT count(*) FROM public.teacher_submission_logs(50, 0)), 3);

SELECT pg_temp.ok_denied('admin cannot read the school face key table',
  'SELECT * FROM public.school_biometric_settings');
SELECT pg_temp.ok_denied('admin cannot impersonate a teacher for the key',
  $$SELECT public.ensure_school_face_template_key(repeat('x', 64))$$);

SELECT pg_temp.ok_int('admin purge deletes the student template',
  public.admin_withdraw_and_purge_student_face_data(
    'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb', 'QA purge'), 1);
SELECT pg_temp.ok_int('admin purge leaves no template rows',
  (SELECT count(*) FROM public.student_face_templates), 0);
SELECT pg_temp.ok_int('admin purge sets face_enrolled_at back to NULL',
  (SELECT count(*) FROM public.students
    WHERE id = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb'
      AND face_enrolled_at IS NULL), 1);
SELECT pg_temp.ok_int('admin purge writes a purged audit row',
  (SELECT count(*) FROM public.student_biometric_audit
    WHERE action = 'purged'), 1);
SELECT pg_temp.ok_int('admin may run the retention purge',
  public.purge_expired_face_templates(), 0);

-- ----------------------------------------------------------------------------
-- Consent withdrawal by the assigned teacher
-- ----------------------------------------------------------------------------
\echo '--- consent withdrawal'
RESET ROLE;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub',
  '22222222-2222-4222-8222-222222222222', TRUE);
SELECT pg_temp.ok_int('teacher withdraws the active consent',
  public.teacher_withdraw_student_biometric_consent(
    'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'), 1);
SELECT pg_temp.ok_int('withdrawal deletes the template bytes',
  (SELECT count(*) FROM public.student_face_templates), 0);

RESET ROLE;
SELECT set_config('request.jwt.claim.sub', '', TRUE);
SELECT pg_temp.ok_int('withdrawal clears face_enrolled_at',
  (SELECT count(*) FROM public.students
    WHERE id = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
      AND face_enrolled_at IS NULL), 1);
SELECT pg_temp.ok_int('withdrawal is audited',
  (SELECT count(*) FROM public.student_biometric_audit
    WHERE action = 'consent_withdrawn'), 1);
SELECT pg_temp.ok_int('audit never stores embedding or key material',
  (SELECT count(*) FROM public.student_biometric_audit
    WHERE details::text LIKE '%02a1b2c3d4e5%'
       OR details::text LIKE '%02ffeeddccbbaa%'
       OR details::text LIKE '%kkkk%'), 0);

-- ----------------------------------------------------------------------------
-- Retention purge for a departed student
-- ----------------------------------------------------------------------------
\echo '--- retention purge'
RESET ROLE;
SET LOCAL ROLE authenticated;
SELECT set_config('request.jwt.claim.sub',
  '22222222-2222-4222-8222-222222222222', TRUE);
INSERT INTO public.student_biometric_consents (student_id, consent_given_by,
  consent_type)
VALUES ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', 'guardian@example.test',
        'guardian');
INSERT INTO public.student_face_templates (student_id, embedding,
  model_version, quality_score, created_by)
VALUES ('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa', decode('02aabbccddee', 'hex'),
        'opencv-sface-2021dec-128-fp32-align2', 0.9,
        '22222222-2222-4222-8222-222222222222');

RESET ROLE;
UPDATE public.students
SET active = FALSE, departed_at = NOW() - INTERVAL '13 months'
WHERE id = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
SELECT set_config('request.jwt.claim.sub', '', TRUE);

SELECT pg_temp.ok_int('scheduler purge removes the expired template',
  public.purge_expired_face_templates(), 1);
SELECT pg_temp.ok_int('retention purge is audited',
  (SELECT count(*) FROM public.student_biometric_audit
    WHERE action = 'retention_purged'), 1);
SELECT pg_temp.ok_int('retention purge empties the template table',
  (SELECT count(*) FROM public.student_face_templates), 0);
SELECT pg_temp.ok_int('retention purge leaves no active consent',
  (SELECT count(*) FROM public.student_biometric_consents
    WHERE student_id = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
      AND withdrawn_at IS NULL), 0);
SELECT pg_temp.ok_int('retention purge clears face_enrolled_at',
  (SELECT count(*) FROM public.students
    WHERE id = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa'
      AND face_enrolled_at IS NULL), 1);
SELECT pg_temp.ok_int('every lifecycle action appears in the audit trail',
  (SELECT count(DISTINCT action)
     FROM public.student_biometric_audit
    WHERE action IN ('enrolled', 'purged', 'consent_withdrawn',
                     'retention_purged')), 4);

\echo '--- all v3 RLS assertions passed'
ROLLBACK;

