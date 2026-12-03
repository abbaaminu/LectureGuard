-- ============================================================================
-- LectureGuard — independent face-identity RLS / privacy verification (v3)
--
-- Written from scratch for this audit. It applies every migration in
-- supabase/migrations (001 through 011) to a disposable PostgreSQL 16
-- database, seeds three teachers / four students, then impersonates anon, a
-- student, two assigned teachers, an unassigned teacher and an admin.
--
-- Run from the repository root against a FRESH database:
--   createdb lectureguard_qa
--   psql -X -v ON_ERROR_STOP=1 -d lectureguard_qa -f qa/rls_verify_v3.sql
--
-- The cluster roles anon/authenticated are created when missing (outside the
-- transaction). Everything else runs inside one transaction and is rolled
-- back. Every assertion raises on failure; successful checks print PASS.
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

CREATE SCHEMA auth;
CREATE TABLE auth.users (
  id uuid PRIMARY KEY,
  email text,
  raw_user_meta_data jsonb NOT NULL DEFAULT '{}'::jsonb,
  raw_app_meta_data jsonb NOT NULL DEFAULT '{}'::jsonb
);
CREATE FUNCTION auth.uid() RETURNS uuid
LANGUAGE sql STABLE
AS $$ SELECT NULLIF(current_setting('request.jwt.claim.sub', true), '')::uuid $$;
GRANT USAGE ON SCHEMA auth TO anon, authenticated;
GRANT EXECUTE ON FUNCTION auth.uid() TO anon, authenticated;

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
\ir ../supabase/migrations/012_face_template_key_validation_and_rotation.sql
\ir ../supabase/migrations/013_audit_admin_face_revoke.sql
\ir ../supabase/migrations/014_authenticated_only_policies_and_helpers.sql

-- ----------------------------------------------------------------------------
-- Assertion helpers. SECURITY INVOKER: every dynamic statement runs with the
-- current SET ROLE, so RLS and GRANT checks are real.
-- ----------------------------------------------------------------------------
CREATE SCHEMA qa;
GRANT USAGE ON SCHEMA qa TO PUBLIC;

CREATE FUNCTION qa.ok_int(p_label text, p_actual bigint, p_expected bigint)
RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  IF p_actual IS DISTINCT FROM p_expected THEN
    RAISE EXCEPTION 'FAIL %: expected %, got %', p_label, p_expected, p_actual;
  END IF;
  RAISE NOTICE 'PASS % = %', p_label, p_actual;
END
$$;

CREATE FUNCTION qa.ok_bool(p_label text, p_actual boolean, p_expected boolean)
RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  IF p_actual IS DISTINCT FROM p_expected THEN
    RAISE EXCEPTION 'FAIL %: expected %, got %', p_label, p_expected, p_actual;
  END IF;
  RAISE NOTICE 'PASS % = %', p_label, p_actual;
END
$$;

CREATE FUNCTION qa.expect_error(p_label text, p_sql text, p_state text)
RETURNS void LANGUAGE plpgsql AS $$
BEGIN
  BEGIN
    EXECUTE p_sql;
  EXCEPTION WHEN OTHERS THEN
    IF SQLSTATE = p_state THEN
      RAISE NOTICE 'PASS % (SQLSTATE %)', p_label, SQLSTATE;
      RETURN;
    END IF;
    RAISE EXCEPTION 'FAIL %: expected SQLSTATE %, got % (%)',
      p_label, p_state, SQLSTATE, SQLERRM;
  END;
  RAISE EXCEPTION 'FAIL %: statement unexpectedly succeeded', p_label;
END
$$;

GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA qa TO PUBLIC;


-- ----------------------------------------------------------------------------
-- Seed school: admin, two assigned teachers, one unassigned teacher, four
-- students (one departed >12 months ago, one enrolled in teacher 1's class).
-- ----------------------------------------------------------------------------
INSERT INTO auth.users (id, email, raw_user_meta_data, raw_app_meta_data) VALUES
  ('00000000-0000-0000-0000-000000000001', 'admin@qa.test',
   '{"full_name":"QA Admin"}', '{"role":"admin"}'),
  ('00000000-0000-0000-0000-000000000002', 'teacher1@qa.test',
   '{"full_name":"QA Teacher One"}', '{"role":"teacher"}'),
  ('00000000-0000-0000-0000-000000000003', 'teacher2@qa.test',
   '{"full_name":"QA Teacher Two"}', '{"role":"teacher"}'),
  ('00000000-0000-0000-0000-000000000004', 'teacher3@qa.test',
   '{"full_name":"QA Teacher Three"}', '{"role":"teacher"}'),
  ('00000000-0000-0000-0000-000000000005', 'student1@qa.test',
   '{"full_name":"QA Student One"}', '{"role":"student"}'),
  ('00000000-0000-0000-0000-000000000006', 'student2@qa.test',
   '{"full_name":"QA Student Two"}', '{"role":"student"}');

INSERT INTO public.students (
  id, profile_id, student_code, first_name, last_name, grade_level, homeroom,
  active, departed_at, created_at
) VALUES
  ('10000000-0000-0000-0000-000000000001',
   '00000000-0000-0000-0000-000000000005', 'QA-S1', 'Student', 'One',
   10, 'A', TRUE, NULL, NOW() - INTERVAL '1 year'),
  ('10000000-0000-0000-0000-000000000002',
   '00000000-0000-0000-0000-000000000006', 'QA-S2', 'Student', 'Two',
   11, 'B', TRUE, NULL, NOW() - INTERVAL '1 year'),
  ('10000000-0000-0000-0000-000000000003',
   NULL, 'QA-S3', 'Student', 'Three',
   12, 'C', FALSE, NOW() - INTERVAL '13 months', NOW() - INTERVAL '2 years'),
  ('10000000-0000-0000-0000-000000000004',
   NULL, 'QA-S4', 'Student', 'Four',
   10, 'A', TRUE, NULL, NOW() - INTERVAL '1 year');

INSERT INTO public.lectures (
  id, course_code, title, teacher_id, room_number, period_number, academic_term
) VALUES
  ('20000000-0000-0000-0000-000000000001', 'QA-BIO-1', 'QA Biology One',
   '00000000-0000-0000-0000-000000000002', 'A1', 1, '2026-QA'),
  ('20000000-0000-0000-0000-000000000002', 'QA-BIO-2', 'QA Biology Two',
   '00000000-0000-0000-0000-000000000003', 'B1', 2, '2026-QA');

INSERT INTO public.enrollments (lecture_id, student_id) VALUES
  ('20000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000001'),
  ('20000000-0000-0000-0000-000000000002', '10000000-0000-0000-0000-000000000002'),
  ('20000000-0000-0000-0000-000000000001', '10000000-0000-0000-0000-000000000004');

INSERT INTO public.attendance_sessions (
  id, lecture_id, teacher_id, session_date, device_id
) VALUES
  ('30000000-0000-0000-0000-000000000001',
   '20000000-0000-0000-0000-000000000001',
   '00000000-0000-0000-0000-000000000002', DATE '2026-11-01', 'qa-device-1'),
  ('30000000-0000-0000-0000-000000000002',
   '20000000-0000-0000-0000-000000000001',
   '00000000-0000-0000-0000-000000000002', DATE '2026-11-02', 'qa-device-1'),
  ('30000000-0000-0000-0000-000000000003',
   '20000000-0000-0000-0000-000000000001',
   '00000000-0000-0000-0000-000000000002', DATE '2026-11-03', 'qa-device-1'),
  ('30000000-0000-0000-0000-000000000004',
   '20000000-0000-0000-0000-000000000001',
   '00000000-0000-0000-0000-000000000002', DATE '2026-11-04', 'qa-device-1'),
  ('30000000-0000-0000-0000-000000000005',
   '20000000-0000-0000-0000-000000000001',
   '00000000-0000-0000-0000-000000000002', DATE '2026-11-05', 'qa-device-1'),
  ('30000000-0000-0000-0000-000000000006',
   '20000000-0000-0000-0000-000000000002',
   '00000000-0000-0000-0000-000000000003', DATE '2026-11-01', 'qa-device-2');

INSERT INTO public.student_biometric_consents (
  id, student_id, consent_given_by, consent_type, consented_at
) VALUES
  ('40000000-0000-0000-0000-000000000001',
   '10000000-0000-0000-0000-000000000001', 'Guardian One', 'guardian',
   TIMESTAMPTZ '2026-01-01 09:00:00+00'),
  ('40000000-0000-0000-0000-000000000002',
   '10000000-0000-0000-0000-000000000002', 'Student Two', 'self',
   TIMESTAMPTZ '2026-01-01 09:00:00+00'),
  ('40000000-0000-0000-0000-000000000003',
   '10000000-0000-0000-0000-000000000003', 'Guardian Three', 'guardian',
   TIMESTAMPTZ '2026-01-01 09:00:00+00'),
  ('40000000-0000-0000-0000-000000000004',
   '10000000-0000-0000-0000-000000000004', 'Guardian Four', 'guardian',
   TIMESTAMPTZ '2026-01-01 09:00:00+00');

-- LGE1-prefixed ciphertext envelopes, matching the Flutter upload format.
INSERT INTO public.student_face_templates (
  id, student_id, embedding, model_version, quality_score, created_by, created_at
) VALUES
  ('50000000-0000-0000-0000-000000000001',
   '10000000-0000-0000-0000-000000000001',
   decode(repeat('a1', 64), 'hex'), 'sface-2021dec', 0.91,
   '00000000-0000-0000-0000-000000000002',
   TIMESTAMPTZ '2026-01-02 09:00:00+00'),
  ('50000000-0000-0000-0000-000000000002',
   '10000000-0000-0000-0000-000000000002',
   decode(repeat('b2', 64), 'hex'), 'sface-2021dec', 0.88,
   '00000000-0000-0000-0000-000000000003',
   TIMESTAMPTZ '2026-01-02 09:00:00+00'),
  ('50000000-0000-0000-0000-000000000003',
   '10000000-0000-0000-0000-000000000003',
   decode(repeat('c3', 64), 'hex'), 'sface-2021dec', 0.80,
   '00000000-0000-0000-0000-000000000002',
   TIMESTAMPTZ '2026-01-02 09:00:00+00'),
  ('50000000-0000-0000-0000-000000000004',
   '10000000-0000-0000-0000-000000000004',
   decode(repeat('d4', 64), 'hex'), 'sface-2021dec', 0.86,
   '00000000-0000-0000-0000-000000000002',
   TIMESTAMPTZ '2026-01-02 09:00:00+00');


\echo '--- static privilege / schema checks (as owner)'
SELECT qa.ok_bool('authenticated can SELECT templates',
  has_table_privilege('authenticated', 'public.student_face_templates', 'SELECT'), TRUE);
SELECT qa.ok_bool('authenticated can INSERT templates',
  has_table_privilege('authenticated', 'public.student_face_templates', 'INSERT'), TRUE);
SELECT qa.ok_bool('authenticated cannot UPDATE templates',
  has_table_privilege('authenticated', 'public.student_face_templates', 'UPDATE'), FALSE);
SELECT qa.ok_bool('authenticated cannot DELETE templates',
  has_table_privilege('authenticated', 'public.student_face_templates', 'DELETE'), FALSE);
SELECT qa.ok_bool('anon can SELECT templates (RLS hides rows)',
  has_table_privilege('anon', 'public.student_face_templates', 'SELECT'), TRUE);
SELECT qa.ok_bool('anon cannot INSERT templates',
  has_table_privilege('anon', 'public.student_face_templates', 'INSERT'), FALSE);
SELECT qa.ok_bool('anon cannot SELECT the audit table',
  has_table_privilege('anon', 'public.student_biometric_audit', 'SELECT'), FALSE);
SELECT qa.ok_bool('authenticated cannot INSERT audit rows directly',
  has_table_privilege('authenticated', 'public.student_biometric_audit', 'INSERT'), FALSE);
SELECT qa.ok_bool('authenticated cannot read the school key table',
  has_table_privilege('authenticated', 'public.school_biometric_settings', 'SELECT'), FALSE);
SELECT qa.ok_bool('anon cannot execute the key RPC',
  has_function_privilege('anon',
    'public.ensure_school_face_template_key(text)', 'EXECUTE'), FALSE);
SELECT qa.ok_int('every RLS policy targets authenticated only',
  (SELECT count(*) FROM pg_policies
   WHERE schemaname = 'public'
     AND roles <> ARRAY['authenticated']::name[]), 0);
SELECT qa.ok_int('all 27 application policies are still present',
  (SELECT count(*) FROM pg_policies WHERE schemaname = 'public'), 27);
SELECT qa.ok_bool('anon cannot execute the role helper',
  has_function_privilege('anon', 'public.current_user_role()', 'EXECUTE'),
  FALSE);
SELECT qa.ok_bool('anon cannot execute the student-id helper',
  has_function_privilege('anon', 'public.my_student_id()', 'EXECUTE'), FALSE);
SELECT qa.ok_bool('anon cannot execute the lecture helper',
  has_function_privilege('anon', 'public.teaches_lecture(uuid,uuid)', 'EXECUTE'),
  FALSE);
SELECT qa.ok_bool('anon cannot execute the enrollment helper',
  has_function_privilege('anon', 'public.is_enrolled_in(uuid,uuid)', 'EXECUTE'),
  FALSE);
SELECT qa.ok_bool('anon cannot execute the biometric roster helper',
  has_function_privilege('anon',
    'public.teacher_can_manage_student_biometrics(uuid)', 'EXECUTE'), FALSE);
SELECT qa.ok_bool('authenticated can execute the role helper',
  has_function_privilege('authenticated', 'public.current_user_role()',
    'EXECUTE'), TRUE);
SELECT qa.ok_bool('authenticated can execute the biometric roster helper',
  has_function_privilege('authenticated',
    'public.teacher_can_manage_student_biometrics(uuid)', 'EXECUTE'), TRUE);
SELECT qa.ok_bool('anon cannot execute the retention purge',
  has_function_privilege('anon',
    'public.purge_expired_face_templates()', 'EXECUTE'), FALSE);
SELECT qa.ok_bool('admin page result exposes no embedding column',
  pg_get_function_result(
    'public.admin_biometric_student_page(text,integer,integer)'::regprocedure
  ) NOT ILIKE '%embedding%', TRUE);
SELECT qa.ok_bool('RLS is enabled on the template table',
  (SELECT relrowsecurity FROM pg_class
   WHERE oid = 'public.student_face_templates'::regclass), TRUE);
SELECT qa.ok_bool('RLS is enabled on the consent table',
  (SELECT relrowsecurity FROM pg_class
   WHERE oid = 'public.student_biometric_consents'::regclass), TRUE);
SELECT qa.ok_bool('RLS is enabled on the audit table',
  (SELECT relrowsecurity FROM pg_class
   WHERE oid = 'public.student_biometric_audit'::regclass), TRUE);
SELECT qa.ok_bool('RLS is enabled on the school key table',
  (SELECT relrowsecurity FROM pg_class
   WHERE oid = 'public.school_biometric_settings'::regclass), TRUE);
SELECT qa.ok_int('school key table has no permissive policy',
  (SELECT count(*) FROM pg_policies
   WHERE schemaname = 'public' AND tablename = 'school_biometric_settings'), 0);
SELECT qa.ok_bool('audit table has no embedding column',
  NOT EXISTS (
    SELECT 1 FROM information_schema.columns
    WHERE table_schema = 'public'
      AND table_name = 'student_biometric_audit'
      AND column_name ILIKE '%embedding%'
  ), TRUE);

-- ----------------------------------------------------------------------------
-- anon: no rows, no writes
-- ----------------------------------------------------------------------------
\echo '--- anon'
SELECT set_config('request.jwt.claim.sub', '', true);
SET ROLE anon;
SELECT qa.ok_int('anon template rows',
  (SELECT count(*) FROM public.student_face_templates), 0);
SELECT qa.ok_int('anon consent rows',
  (SELECT count(*) FROM public.student_biometric_consents), 0);
SELECT qa.expect_error('anon cannot insert a template',
  $sql$INSERT INTO public.student_face_templates
        (student_id, embedding, model_version, created_by)
        VALUES ('10000000-0000-0000-0000-000000000001',
                decode('00', 'hex'), 'sface-2021dec',
                '00000000-0000-0000-0000-000000000002')$sql$,
  '42501');
SELECT qa.expect_error('anon cannot insert a consent',
  $sql$INSERT INTO public.student_biometric_consents
        (student_id, consent_given_by, consent_type)
        VALUES ('10000000-0000-0000-0000-000000000001',
                'attacker', 'self')$sql$,
  '42501');
SELECT qa.expect_error('anon cannot read the school key table',
  $sql$SELECT face_template_key FROM public.school_biometric_settings$sql$,
  '42501');
SELECT qa.expect_error('anon cannot call the key RPC',
  $sql$SELECT public.ensure_school_face_template_key(repeat('a', 43) || '=')$sql$,
  '42501');
SELECT qa.expect_error('anon cannot call the role helper',
  $sql$SELECT public.current_user_role()$sql$,
  '42501');
SELECT qa.expect_error('anon cannot call the student-id helper',
  $sql$SELECT public.my_student_id()$sql$,
  '42501');
SELECT qa.expect_error('anon cannot call the lecture helper',
  $sql$SELECT public.teaches_lecture('20000000-0000-0000-0000-000000000001')$sql$,
  '42501');
SELECT qa.expect_error('anon cannot call the enrollment helper',
  $sql$SELECT public.is_enrolled_in(
    '20000000-0000-0000-0000-000000000001',
    '10000000-0000-0000-0000-000000000001')$sql$,
  '42501');
SELECT qa.expect_error('anon cannot call the biometric roster helper',
  $sql$SELECT public.teacher_can_manage_student_biometrics(
    '10000000-0000-0000-0000-000000000001')$sql$,
  '42501');
RESET ROLE;

-- ----------------------------------------------------------------------------
-- student: cannot see any face rows, cannot write
-- ----------------------------------------------------------------------------
\echo '--- student 1'
SELECT set_config('request.jwt.claim.sub',
  '00000000-0000-0000-0000-000000000005', true);
SET ROLE authenticated;
SELECT qa.ok_int('student template rows',
  (SELECT count(*) FROM public.student_face_templates), 0);
SELECT qa.ok_int('student consent rows',
  (SELECT count(*) FROM public.student_biometric_consents), 0);
SELECT qa.ok_int('student sees only their own roster row',
  (SELECT count(*) FROM public.students), 1);
SELECT qa.ok_int('student audit rows',
  (SELECT count(*) FROM public.student_biometric_audit), 0);
SELECT qa.expect_error('student cannot insert a template',
  $sql$INSERT INTO public.student_face_templates
        (student_id, embedding, model_version, created_by)
        VALUES ('10000000-0000-0000-0000-000000000001',
                decode('00', 'hex'), 'sface-2021dec',
                '00000000-0000-0000-0000-000000000005')$sql$,
  '42501');
SELECT qa.expect_error('student cannot insert a consent',
  $sql$INSERT INTO public.student_biometric_consents
        (student_id, consent_given_by, consent_type)
        VALUES ('10000000-0000-0000-0000-000000000001',
                'Student One', 'self')$sql$,
  '42501');
RESET ROLE;


-- ----------------------------------------------------------------------------
-- teacher 1: only their own students, consent-gated inserts
-- ----------------------------------------------------------------------------
\echo '--- teacher 1 (assigned to student 1 and student 4)'
SELECT set_config('request.jwt.claim.sub',
  '00000000-0000-0000-0000-000000000002', true);
SET ROLE authenticated;
SELECT qa.ok_int('teacher 1 template rows (students 1 and 4)',
  (SELECT count(*) FROM public.student_face_templates), 2);
SELECT qa.ok_int('teacher 1 consent rows (student 1 and 4)',
  (SELECT count(*) FROM public.student_biometric_consents), 2);
SELECT qa.ok_int('teacher 1 cannot see student 2 templates',
  (SELECT count(*) FROM public.student_face_templates
   WHERE student_id = '10000000-0000-0000-0000-000000000002'), 0);
SELECT qa.ok_int('teacher 1 cannot see student 2 consents',
  (SELECT count(*) FROM public.student_biometric_consents
   WHERE student_id = '10000000-0000-0000-0000-000000000002'), 0);
SELECT qa.ok_int('teacher 1 cannot see departed student 3',
  (SELECT count(*) FROM public.student_face_templates
   WHERE student_id = '10000000-0000-0000-0000-000000000003'), 0);
SELECT qa.ok_bool('teacher 1 manages student 1',
  public.teacher_can_manage_student_biometrics(
    '10000000-0000-0000-0000-000000000001'), TRUE);
SELECT qa.ok_bool('teacher 1 does not manage student 2',
  public.teacher_can_manage_student_biometrics(
    '10000000-0000-0000-0000-000000000002'), FALSE);
SELECT qa.ok_int('teacher 1 cannot read the biometric audit',
  (SELECT count(*) FROM public.student_biometric_audit), 0);
SELECT qa.ok_int('teacher 1 admin page returns no rows',
  (SELECT count(*) FROM public.admin_biometric_student_page(NULL, 50, 0)), 0);

-- Re-enrolment: a second active template for student 1 is allowed and the
-- insert trigger must label it re_enrolled.
INSERT INTO public.student_face_templates (
  id, student_id, embedding, model_version, quality_score, created_by
) VALUES (
  '50000000-0000-0000-0000-000000000005',
  '10000000-0000-0000-0000-000000000001',
  decode(repeat('e5', 64), 'hex'), 'sface-2021dec', 0.93,
  '00000000-0000-0000-0000-000000000002'
);
SELECT qa.ok_int('teacher 1 sees student 1 templates after re-enrol',
  (SELECT count(*) FROM public.student_face_templates
   WHERE student_id = '10000000-0000-0000-0000-000000000001'), 2);
SELECT qa.expect_error('created_by must equal auth.uid()',
  $sql$INSERT INTO public.student_face_templates
        (student_id, embedding, model_version, created_by)
        VALUES ('10000000-0000-0000-0000-000000000001',
                decode('00', 'hex'), 'sface-2021dec',
                '00000000-0000-0000-0000-000000000003')$sql$,
  '42501');
SELECT qa.expect_error('cannot insert a template for another teacher''s student',
  $sql$INSERT INTO public.student_face_templates
        (student_id, embedding, model_version, created_by)
        VALUES ('10000000-0000-0000-0000-000000000002',
                decode('00', 'hex'), 'sface-2021dec',
                '00000000-0000-0000-0000-000000000002')$sql$,
  '42501');
SELECT qa.expect_error('cannot insert a consent for another teacher''s student',
  $sql$INSERT INTO public.student_biometric_consents
        (student_id, consent_given_by, consent_type)
        VALUES ('10000000-0000-0000-0000-000000000002',
                'Teacher One', 'guardian')$sql$,
  '42501');

SELECT qa.expect_error('teacher cannot UPDATE templates directly',
  $sql$UPDATE public.student_face_templates
        SET revoked_at = NOW()
        WHERE student_id = '10000000-0000-0000-0000-000000000001'$sql$,
  '42501');
SELECT qa.expect_error('teacher cannot DELETE templates directly',
  $sql$DELETE FROM public.student_face_templates
        WHERE student_id = '10000000-0000-0000-0000-000000000001'$sql$,
  '42501');
SELECT qa.expect_error('cannot withdraw another teacher''s consent',
  $sql$SELECT public.teacher_withdraw_student_biometric_consent(
        '10000000-0000-0000-0000-000000000002')$sql$,
  '42501');
SELECT qa.ok_int('teacher 1 withdraws student 4 consent',
  public.teacher_withdraw_student_biometric_consent(
    '10000000-0000-0000-0000-000000000004'), 1);
SELECT qa.ok_int('student 4 consent row remains auditable',
  (SELECT count(*) FROM public.student_biometric_consents
   WHERE student_id = '10000000-0000-0000-0000-000000000004'), 1);
SELECT qa.expect_error('no template insert after consent withdrawal',
  $sql$INSERT INTO public.student_face_templates
        (student_id, embedding, model_version, created_by)
        VALUES ('10000000-0000-0000-0000-000000000004',
                decode('00', 'hex'), 'sface-2021dec',
                '00000000-0000-0000-0000-000000000002')$sql$,
  '42501');

-- School key: an assigned teacher can bootstrap/read the canonical key.
SELECT public.ensure_school_face_template_key(repeat('A', 43) || '=') AS qa_key
  \gset
SELECT qa.ok_int('school key length', length(:'qa_key'), 44);
SELECT qa.expect_error('too-short school key rejected',
  $sql$SELECT public.ensure_school_face_template_key('short')$sql$,
  '22023');
SELECT qa.expect_error('non-base64url school key rejected',
  $sql$SELECT public.ensure_school_face_template_key(repeat('!', 44))$sql$,
  '22023');
SELECT qa.expect_error('base64url value of the wrong byte length rejected',
  $sql$SELECT public.ensure_school_face_template_key(repeat('A', 44))$sql$,
  '22023');
SELECT qa.expect_error('teacher cannot read the key table directly',
  $sql$SELECT face_template_key FROM public.school_biometric_settings$sql$,
  '42501');
RESET ROLE;

-- ----------------------------------------------------------------------------
-- teacher 2 and unassigned teacher 3
-- ----------------------------------------------------------------------------
\echo '--- teacher 2 / teacher 3'
SELECT set_config('request.jwt.claim.sub',
  '00000000-0000-0000-0000-000000000003', true);
SET ROLE authenticated;
SELECT qa.ok_int('teacher 2 sees only student 2 templates',
  (SELECT count(*) FROM public.student_face_templates), 1);
SELECT qa.ok_int('teacher 2 sees no student 1 templates',
  (SELECT count(*) FROM public.student_face_templates
   WHERE student_id = '10000000-0000-0000-0000-000000000001'), 0);
SELECT qa.ok_int('teacher 2 sees only student 2 consent',
  (SELECT count(*) FROM public.student_biometric_consents), 1);
SELECT public.ensure_school_face_template_key(repeat('B', 43) || '=') = :'qa_key'
  AS qa_same_key \gset
SELECT qa.ok_bool('all assigned teachers receive the same school key',
  :'qa_same_key'::boolean, TRUE);
RESET ROLE;

SELECT set_config('request.jwt.claim.sub',
  '00000000-0000-0000-0000-000000000004', true);
SET ROLE authenticated;
SELECT qa.ok_int('unassigned teacher sees no templates',
  (SELECT count(*) FROM public.student_face_templates), 0);
SELECT qa.ok_int('unassigned teacher sees no consents',
  (SELECT count(*) FROM public.student_biometric_consents), 0);
SELECT qa.ok_int('unassigned teacher cannot use the admin page',
  (SELECT count(*) FROM public.admin_biometric_student_page(NULL, 50, 0)), 0);
SELECT qa.expect_error('unassigned teacher cannot get the school key',
  $sql$SELECT public.ensure_school_face_template_key(repeat('C', 43) || '=')$sql$,
  '42501');
RESET ROLE;


-- ----------------------------------------------------------------------------
-- admin: consent metadata yes, template ciphertext no, no direct writes
-- ----------------------------------------------------------------------------
\echo '--- admin'
SELECT set_config('request.jwt.claim.sub',
  '00000000-0000-0000-0000-000000000001', true);
SET ROLE authenticated;
SELECT qa.ok_int('admin sees every consent row',
  (SELECT count(*) FROM public.student_biometric_consents), 4);
SELECT qa.ok_int('admin sees no template rows',
  (SELECT count(*) FROM public.student_face_templates), 0);
SELECT qa.ok_int('admin sees the audit trail',
  (SELECT count(*) FROM public.student_biometric_audit), 6);
SELECT qa.ok_int('admin page lists every student',
  (SELECT count(*) FROM public.admin_biometric_student_page(NULL, 50, 0)), 4);
SELECT qa.ok_int('student 1 is reported as active with 2 templates',
  (SELECT active_template_count
   FROM public.admin_biometric_student_page(NULL, 50, 0)
   WHERE student_id = '10000000-0000-0000-0000-000000000001'), 2);
SELECT qa.ok_int('student 1 consent status is active',
  (SELECT CASE consent_status WHEN 'active' THEN 1 ELSE 0 END
   FROM public.admin_biometric_student_page(NULL, 50, 0)
   WHERE student_id = '10000000-0000-0000-0000-000000000001'), 1);
SELECT qa.ok_int('admin reads zero template ciphertext rows',
  (SELECT count(*) FROM public.student_face_templates), 0);
SELECT qa.expect_error('admin cannot UPDATE consents directly',
  $sql$UPDATE public.student_biometric_consents
        SET withdrawn_at = NOW()
        WHERE student_id = '10000000-0000-0000-0000-000000000001'$sql$,
  '42501');
SELECT qa.expect_error('admin cannot DELETE templates directly',
  $sql$DELETE FROM public.student_face_templates
        WHERE student_id = '10000000-0000-0000-0000-000000000001'$sql$,
  '42501');
SELECT qa.expect_error('admin cannot read the school key table',
  $sql$SELECT face_template_key FROM public.school_biometric_settings$sql$,
  '42501');
SELECT qa.expect_error('admin cannot call the teacher key RPC',
  $sql$SELECT public.ensure_school_face_template_key(repeat('D', 43) || '=')$sql$,
  '42501');
SELECT qa.ok_bool('admin can execute the retention purge',
  has_function_privilege('authenticated',
    'public.purge_expired_face_templates()', 'EXECUTE'), TRUE);


-- Admin revocation is a definer RPC. It must update rows without ever
-- returning ciphertext; the admin page then reports zero active templates.
SELECT qa.ok_int('admin revokes both student 1 templates',
  public.admin_revoke_student_face_templates(
    '10000000-0000-0000-0000-000000000001'), 2);
SELECT qa.ok_int('admin page reports zero active templates after revoke',
  (SELECT active_template_count
   FROM public.admin_biometric_student_page(NULL, 50, 0)
   WHERE student_id = '10000000-0000-0000-0000-000000000001'), 0);
SELECT qa.ok_bool('admin page clears face_enrolled_at after revoke',
  (SELECT face_enrolled_at IS NULL
   FROM public.admin_biometric_student_page(NULL, 50, 0)
   WHERE student_id = '10000000-0000-0000-0000-000000000001'), TRUE);
SELECT qa.ok_int('revocation writes an audit row',
  (SELECT count(*) FROM public.student_biometric_audit), 7);
SELECT qa.ok_int('revocation audit action is recorded',
  (SELECT count(*) FROM public.student_biometric_audit
   WHERE action = 'revoked'
     AND student_id = '10000000-0000-0000-0000-000000000001'), 1);

-- Administrative purge of student 2 (withdrawn + template deleted).
SELECT qa.ok_int('admin purge deletes student 2 template',
  public.admin_withdraw_and_purge_student_face_data(
    '10000000-0000-0000-0000-000000000002', 'qa purge'), 1);
SELECT qa.ok_int('student 2 consent is now withdrawn',
  (SELECT CASE consent_status WHEN 'withdrawn' THEN 1 ELSE 0 END
   FROM public.admin_biometric_student_page(NULL, 50, 0)
   WHERE student_id = '10000000-0000-0000-0000-000000000002'), 1);
SELECT qa.ok_int('student 2 has no active templates',
  (SELECT active_template_count
   FROM public.admin_biometric_student_page(NULL, 50, 0)
   WHERE student_id = '10000000-0000-0000-0000-000000000002'), 0);

-- Retention: student 3 left 13 months ago and has an active consent.
SELECT qa.ok_int('retention purge removes the departed student template',
  public.purge_expired_face_templates(), 1);
SELECT qa.ok_int('departed student 3 has no active templates',
  (SELECT active_template_count
   FROM public.admin_biometric_student_page(NULL, 50, 0)
   WHERE student_id = '10000000-0000-0000-0000-000000000003'), 0);
SELECT qa.ok_int('retention purge withdraws the departed student consent',
  (SELECT CASE consent_status WHEN 'withdrawn' THEN 1 ELSE 0 END
   FROM public.admin_biometric_student_page(NULL, 50, 0)
   WHERE student_id = '10000000-0000-0000-0000-000000000003'), 1);

-- Purge student 1's revoked rows too, then verify no embedding material ever
-- reached the audit table.
SELECT qa.ok_int('admin purge deletes student 1 revoked envelopes',
  public.admin_withdraw_and_purge_student_face_data(
    '10000000-0000-0000-0000-000000000001', 'qa final purge'), 2);
SELECT qa.ok_int('audit rows never mention embedding bytes',
  (SELECT count(*) FROM public.student_biometric_audit
   WHERE details::text ILIKE '%embedding%'
      OR details::text ILIKE '%cipher%'
      OR details::text ILIKE '%nonce%'), 0);
SELECT qa.ok_int('audit contains enrol, re-enrol, revoke and purge actions',
  (SELECT count(DISTINCT action) FROM public.student_biometric_audit
   WHERE action IN ('enrolled', 're_enrolled', 'consent_withdrawn',
                    'purged', 'retention_purged', 'revoked')), 6);
RESET ROLE;

\echo '--- post-purge state (as owner)'
SELECT qa.ok_int('server holds no template for student 1',
  (SELECT count(*) FROM public.student_face_templates
   WHERE student_id = '10000000-0000-0000-0000-000000000001'), 0);
SELECT qa.ok_int('server holds no template for student 2',
  (SELECT count(*) FROM public.student_face_templates
   WHERE student_id = '10000000-0000-0000-0000-000000000002'), 0);
SELECT qa.ok_int('server holds no template for student 3',
  (SELECT count(*) FROM public.student_face_templates
   WHERE student_id = '10000000-0000-0000-0000-000000000003'), 0);
SELECT qa.ok_int('server holds no template for student 4',
  (SELECT count(*) FROM public.student_face_templates
   WHERE student_id = '10000000-0000-0000-0000-000000000004'), 0);
SELECT qa.ok_int('all four consents are withdrawn',
  (SELECT count(*) FROM public.student_biometric_consents
   WHERE withdrawn_at IS NOT NULL), 4);
SELECT qa.ok_int('face_enrolled_at cleared for every student',
  (SELECT count(*) FROM public.students WHERE face_enrolled_at IS NOT NULL), 0);


-- ----------------------------------------------------------------------------
-- attendance_records.identity_method: allowed set and RLS
-- ----------------------------------------------------------------------------
\echo '--- identity_method'
SELECT set_config('request.jwt.claim.sub',
  '00000000-0000-0000-0000-000000000002', true);
SET ROLE authenticated;
INSERT INTO public.attendance_records (
  session_id, lecture_id, student_id, status, checked_in_at,
  biometric_verified, biometric_method, identity_method, match_score,
  device_recorded_at
) VALUES
  ('30000000-0000-0000-0000-000000000001',
   '20000000-0000-0000-0000-000000000001',
   '10000000-0000-0000-0000-000000000001', 'present', NOW(),
   TRUE, 'face_match', 'face_match', 0.62, NOW()),
  ('30000000-0000-0000-0000-000000000002',
   '20000000-0000-0000-0000-000000000001',
   '10000000-0000-0000-0000-000000000001', 'present', NOW(),
   TRUE, 'fingerprint', 'device_biometric', NULL, NOW()),
  ('30000000-0000-0000-0000-000000000003',
   '20000000-0000-0000-0000-000000000001',
   '10000000-0000-0000-0000-000000000001', 'present', NOW(),
   FALSE, 'manual_override', 'teacher_pin_override', NULL, NOW()),
  ('30000000-0000-0000-0000-000000000004',
   '20000000-0000-0000-0000-000000000001',
   '10000000-0000-0000-0000-000000000001', 'present', NOW(),
   FALSE, NULL, 'manual', NULL, NOW());
SELECT qa.ok_int('all four documented identity methods accepted',
  (SELECT count(*) FROM public.attendance_records), 4);
SELECT qa.expect_error('unknown identity method rejected',
  $sql$INSERT INTO public.attendance_records
        (session_id, lecture_id, student_id, status, identity_method)
        VALUES ('30000000-0000-0000-0000-000000000005',
                '20000000-0000-0000-0000-000000000001',
                '10000000-0000-0000-0000-000000000001',
                'present', 'unknown_method')$sql$,
  '23514');
SELECT qa.expect_error('legacy fingerprint label rejected as identity_method',
  $sql$INSERT INTO public.attendance_records
        (session_id, lecture_id, student_id, status, identity_method)
        VALUES ('30000000-0000-0000-0000-000000000005',
                '20000000-0000-0000-0000-000000000001',
                '10000000-0000-0000-0000-000000000001',
                'present', 'fingerprint')$sql$,
  '23514');
SELECT qa.expect_error('empty identity method rejected',
  $sql$INSERT INTO public.attendance_records
        (session_id, lecture_id, student_id, status, identity_method)
        VALUES ('30000000-0000-0000-0000-000000000005',
                '20000000-0000-0000-0000-000000000001',
                '10000000-0000-0000-0000-000000000001',
                'present', '')$sql$,
  '23514');
RESET ROLE;

SELECT set_config('request.jwt.claim.sub',
  '00000000-0000-0000-0000-000000000003', true);
SET ROLE authenticated;
SELECT qa.expect_error('teacher 2 cannot write into teacher 1''s session',
  $sql$INSERT INTO public.attendance_records
        (session_id, lecture_id, student_id, status, identity_method)
        VALUES ('30000000-0000-0000-0000-000000000001',
                '20000000-0000-0000-0000-000000000001',
                '10000000-0000-0000-0000-000000000002',
                'present', 'manual')$sql$,
  '42501');
RESET ROLE;

SELECT set_config('request.jwt.claim.sub',
  '00000000-0000-0000-0000-000000000005', true);
SET ROLE authenticated;
SELECT qa.ok_int('student sees their own four records',
  (SELECT count(*) FROM public.attendance_records), 4);
RESET ROLE;

SELECT set_config('request.jwt.claim.sub', '', true);
SET ROLE anon;
SELECT qa.ok_int('anon sees no attendance records',
  (SELECT count(*) FROM public.attendance_records), 0);
RESET ROLE;

-- ----------------------------------------------------------------------------
-- Key-format hardening: malformed values must be rejected before the
-- first-writer insert, and the canonical key must stay unchanged.
-- ----------------------------------------------------------------------------
\echo '--- key format'
RESET ROLE;
SELECT set_config('request.jwt.claim.sub',
  '00000000-0000-0000-0000-000000000002', true);
SET ROLE authenticated;
SELECT qa.expect_error('non-base64url first-writer key rejected',
  $sql$SELECT public.ensure_school_face_template_key(repeat('!', 44))$sql$,
  '22023');
SELECT qa.expect_error('base64url first-writer key with wrong byte count rejected',
  $sql$SELECT public.ensure_school_face_template_key(repeat('A', 44))$sql$,
  '22023');
SELECT qa.ok_bool('rejected first-writer did not replace the canonical key',
  public.ensure_school_face_template_key(repeat('B', 43) || '=') = :'qa_key',
  TRUE);
SELECT qa.expect_error('teacher cannot rotate the school key',
  $sql$SELECT public.rotate_school_face_template_key(repeat('E', 43) || '=')$sql$,
  '42501');
RESET ROLE;

-- Rotation needs one active envelope to revoke. Re-create it as the owner
-- after the earlier purge tests so the audit and revocation counts are exact.
INSERT INTO public.student_face_templates (
  id, student_id, embedding, model_version, quality_score, created_by
) VALUES (
  '50000000-0000-0000-0000-000000000099',
  '10000000-0000-0000-0000-000000000004',
  decode(repeat('e5', 64), 'hex'), 'sface-2021dec', 0.90,
  '00000000-0000-0000-0000-000000000002'
);
UPDATE public.students
SET face_enrolled_at = NOW()
WHERE id = '10000000-0000-0000-0000-000000000004';

SELECT set_config('request.jwt.claim.sub',
  '00000000-0000-0000-0000-000000000001', true);
SET ROLE authenticated;
SELECT qa.expect_error('admin rotation rejects a malformed key',
  $sql$SELECT public.rotate_school_face_template_key(repeat('!', 44))$sql$,
  '22023');
SELECT * FROM public.rotate_school_face_template_key(
  repeat('E', 43) || '='
) \gset qa_rotate_
SELECT qa.ok_int('key rotation revokes the active envelope',
  :'qa_rotate_revoked_template_count'::int, 1);
SELECT qa.ok_int('key rotation reports the affected student count',
  :'qa_rotate_affected_student_count'::int, 1);
SELECT qa.ok_int('key rotation writes a metadata audit row',
  (SELECT count(*) FROM public.student_biometric_audit
   WHERE action = 'key_rotated'), 1);
SELECT qa.ok_int('key rotation leaves no active templates for student 4',
  (SELECT active_template_count
   FROM public.admin_biometric_student_page(NULL, 50, 0)
   WHERE student_id = '10000000-0000-0000-0000-000000000004'), 0);
SELECT qa.ok_bool('key rotation clears the affected face_enrolled_at',
  (SELECT face_enrolled_at IS NULL
   FROM public.admin_biometric_student_page(NULL, 50, 0)
   WHERE student_id = '10000000-0000-0000-0000-000000000004'), TRUE);
SELECT qa.expect_error('admin cannot read the rotation status as a teacher',
  $sql$SELECT public.school_face_template_key_rotated_at()$sql$,
  '42501');
RESET ROLE;

SELECT set_config('request.jwt.claim.sub',
  '00000000-0000-0000-0000-000000000002', true);
SET ROLE authenticated;
SELECT qa.ok_bool('assigned teacher sees the rotation timestamp',
  public.school_face_template_key_rotated_at() IS NOT NULL, TRUE);
SELECT qa.ok_bool('teacher receives the new key without reading the table',
  public.ensure_school_face_template_key(repeat('B', 43) || '=') =
    repeat('E', 43) || '=', TRUE);
RESET ROLE;

-- ----------------------------------------------------------------------------
-- Final function-grant checks
-- ----------------------------------------------------------------------------
\echo '--- function grants'
SELECT qa.ok_bool('authenticated can execute teacher withdrawal',
  has_function_privilege('authenticated',
    'public.teacher_withdraw_student_biometric_consent(uuid)', 'EXECUTE'), TRUE);
SELECT qa.ok_bool('anon cannot execute teacher withdrawal',
  has_function_privilege('anon',
    'public.teacher_withdraw_student_biometric_consent(uuid)', 'EXECUTE'), FALSE);
SELECT qa.ok_bool('authenticated can execute admin purge',
  has_function_privilege('authenticated',
    'public.admin_withdraw_and_purge_student_face_data(uuid,text)', 'EXECUTE'),
  TRUE);
SELECT qa.ok_bool('anon cannot execute admin purge',
  has_function_privilege('anon',
    'public.admin_withdraw_and_purge_student_face_data(uuid,text)', 'EXECUTE'),
  FALSE);
SELECT qa.ok_bool('anon cannot execute admin page',
  has_function_privilege('anon',
    'public.admin_biometric_student_page(text,integer,integer)', 'EXECUTE'),
  FALSE);
SELECT qa.ok_bool('authenticated can execute key rotation (admin-gated inside)',
  has_function_privilege('authenticated',
    'public.rotate_school_face_template_key(text)', 'EXECUTE'), TRUE);
SELECT qa.ok_bool('anon cannot execute key rotation',
  has_function_privilege('anon',
    'public.rotate_school_face_template_key(text)', 'EXECUTE'), FALSE);

ROLLBACK;
\echo 'qa/rls_verify_v3.sql passed'

