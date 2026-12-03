-- ============================================================================
-- 014 — Scope RLS policies and definer helpers to authenticated clients
--
-- Every policy created by 001-013 implicitly targeted PUBLIC. The predicates
-- all require auth.uid() or a helper that returns NULL/false for an anonymous
-- request, so no row leaked. This migration makes that defence explicit:
-- policies apply to `authenticated` only, and the five SECURITY DEFINER helpers
-- used by those policies are no longer executable by PUBLIC or anon.
--
-- Table SELECT grants to anon are intentionally retained. Supabase clients send
-- the anon key before sign-in; with no anon policy the result is an empty set
-- (zero rows) instead of a permission error that the UI renders as a failure.
-- ============================================================================

ALTER POLICY "profiles_select_own_or_admin" ON public.profiles
  TO authenticated;
ALTER POLICY "profiles_admin_insert" ON public.profiles
  TO authenticated;
ALTER POLICY "profiles_admin_update" ON public.profiles
  TO authenticated;

ALTER POLICY "students_admin_select" ON public.students
  TO authenticated;
ALTER POLICY "students_teacher_read_enrolled" ON public.students
  TO authenticated;
ALTER POLICY "students_self_read" ON public.students
  TO authenticated;

ALTER POLICY "lectures_admin_all" ON public.lectures
  TO authenticated;
ALTER POLICY "lectures_teacher_own" ON public.lectures
  TO authenticated;
ALTER POLICY "lectures_student_enrolled" ON public.lectures
  TO authenticated;
ALTER POLICY "lectures_teacher_update_own_schedule" ON public.lectures
  TO authenticated;

ALTER POLICY "enrollments_admin_select" ON public.enrollments
  TO authenticated;
ALTER POLICY "enrollments_teacher_own_lecture" ON public.enrollments
  TO authenticated;
ALTER POLICY "enrollments_student_own" ON public.enrollments
  TO authenticated;

ALTER POLICY "sessions_admin_all" ON public.attendance_sessions
  TO authenticated;
ALTER POLICY "sessions_teacher_manage_own" ON public.attendance_sessions
  TO authenticated;
ALTER POLICY "sessions_student_read_enrolled" ON public.attendance_sessions
  TO authenticated;

ALTER POLICY "records_admin_all" ON public.attendance_records
  TO authenticated;
ALTER POLICY "records_teacher_manage_assigned_classes"
  ON public.attendance_records TO authenticated;
ALTER POLICY "records_student_read_own_only" ON public.attendance_records
  TO authenticated;

ALTER POLICY "school_settings_authenticated_read" ON public.school_settings
  TO authenticated;
ALTER POLICY "school_settings_admin_update" ON public.school_settings
  TO authenticated;

-- ----------------------------------------------------------------------------
-- Definer helpers: authenticated-only EXECUTE
-- ----------------------------------------------------------------------------

REVOKE ALL ON FUNCTION public.current_user_role()
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.current_user_role()
  TO authenticated;

REVOKE ALL ON FUNCTION public.my_student_id()
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.my_student_id()
  TO authenticated;

REVOKE ALL ON FUNCTION public.teaches_lecture(uuid, uuid)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.teaches_lecture(uuid, uuid)
  TO authenticated;

REVOKE ALL ON FUNCTION public.is_enrolled_in(uuid, uuid)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.is_enrolled_in(uuid, uuid)
  TO authenticated;

REVOKE ALL ON FUNCTION public.teacher_can_manage_student_biometrics(uuid)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.teacher_can_manage_student_biometrics(uuid)
  TO authenticated;

ALTER POLICY "biometric_audit_admin_select"
  ON public.student_biometric_audit TO authenticated;

ALTER POLICY "biometric_consents_admin_select"
  ON public.student_biometric_consents TO authenticated;
ALTER POLICY "biometric_consents_teacher_insert"
  ON public.student_biometric_consents TO authenticated;
ALTER POLICY "biometric_consents_teacher_select"
  ON public.student_biometric_consents TO authenticated;

ALTER POLICY "face_templates_teacher_insert"
  ON public.student_face_templates TO authenticated;
ALTER POLICY "face_templates_teacher_select"
  ON public.student_face_templates TO authenticated;
