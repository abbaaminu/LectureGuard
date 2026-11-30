-- Data-model preparation for per-student face identity. Face capture and
-- matching remain client features to be implemented separately.

ALTER TABLE public.students
  ADD COLUMN IF NOT EXISTS face_enrolled_at TIMESTAMPTZ;

ALTER TABLE public.attendance_records
  ADD COLUMN IF NOT EXISTS identity_method TEXT
    CHECK (identity_method IN (
      'face_match',
      'device_biometric',
      'teacher_pin_override',
      'manual'
    )),
  ADD COLUMN IF NOT EXISTS match_score REAL;

CREATE TABLE IF NOT EXISTS public.student_face_templates (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  student_id UUID NOT NULL REFERENCES public.students(id) ON DELETE CASCADE,
  embedding BYTEA NOT NULL,
  model_version TEXT NOT NULL,
  quality_score REAL,
  created_by UUID NOT NULL REFERENCES public.profiles(id),
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  revoked_at TIMESTAMPTZ
);

CREATE INDEX IF NOT EXISTS idx_student_face_templates_student
  ON public.student_face_templates (student_id);

CREATE TABLE IF NOT EXISTS public.student_biometric_consents (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  student_id UUID NOT NULL REFERENCES public.students(id) ON DELETE CASCADE,
  consent_given_by TEXT NOT NULL,
  consent_type TEXT NOT NULL CHECK (consent_type IN ('self', 'guardian')),
  consented_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  withdrawn_at TIMESTAMPTZ
);

CREATE INDEX IF NOT EXISTS idx_student_biometric_consents_student
  ON public.student_biometric_consents (student_id);

ALTER TABLE public.student_face_templates ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.student_biometric_consents ENABLE ROW LEVEL SECURITY;

-- Definer access prevents policy evaluation from recursively invoking
-- enrollment, lecture, or student policies.
CREATE OR REPLACE FUNCTION public.teacher_can_manage_student_biometrics(
  p_student_id UUID
)
RETURNS BOOLEAN
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT COALESCE(public.current_user_role() = 'teacher', FALSE)
    AND EXISTS (
      SELECT 1
      FROM public.enrollments AS e
      JOIN public.lectures AS l ON l.id = e.lecture_id
      WHERE e.student_id = p_student_id
        AND e.active
        AND l.teacher_id = auth.uid()
    )
$$;

REVOKE ALL ON FUNCTION public.teacher_can_manage_student_biometrics(UUID)
  FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.teacher_can_manage_student_biometrics(UUID)
  TO anon, authenticated;

DROP POLICY IF EXISTS "face_templates_teacher_select" ON public.student_face_templates;
DROP POLICY IF EXISTS "face_templates_teacher_insert" ON public.student_face_templates;
CREATE POLICY "face_templates_teacher_select"
  ON public.student_face_templates
  FOR SELECT
  USING (public.teacher_can_manage_student_biometrics(student_id));
CREATE POLICY "face_templates_teacher_insert"
  ON public.student_face_templates
  FOR INSERT
  WITH CHECK (
    created_by = auth.uid()
    AND public.teacher_can_manage_student_biometrics(student_id)
  );

DROP POLICY IF EXISTS "biometric_consents_teacher_select" ON public.student_biometric_consents;
DROP POLICY IF EXISTS "biometric_consents_teacher_insert" ON public.student_biometric_consents;
DROP POLICY IF EXISTS "biometric_consents_admin_select" ON public.student_biometric_consents;
CREATE POLICY "biometric_consents_teacher_select"
  ON public.student_biometric_consents
  FOR SELECT
  USING (public.teacher_can_manage_student_biometrics(student_id));
CREATE POLICY "biometric_consents_teacher_insert"
  ON public.student_biometric_consents
  FOR INSERT
  WITH CHECK (public.teacher_can_manage_student_biometrics(student_id));
CREATE POLICY "biometric_consents_admin_select"
  ON public.student_biometric_consents
  FOR SELECT
  USING (public.current_user_role() = 'admin');

-- Match migration 006's client-role grants, while leaving RLS to authorize
-- individual rows. Templates deliberately have no admin SELECT policy.
GRANT SELECT ON TABLE
  public.student_face_templates,
  public.student_biometric_consents
  TO anon, authenticated;
GRANT INSERT ON TABLE
  public.student_face_templates,
  public.student_biometric_consents
  TO authenticated;
REVOKE INSERT, UPDATE, DELETE ON TABLE
  public.student_face_templates,
  public.student_biometric_consents
  FROM anon;
REVOKE UPDATE, DELETE ON TABLE
  public.student_face_templates,
  public.student_biometric_consents
  FROM authenticated;

-- Admin revocation updates templates without returning or exposing embedding
-- bytes. Admins have no policy that can SELECT from the template table.
CREATE OR REPLACE FUNCTION public.admin_revoke_student_face_templates(
  p_student_id UUID
)
RETURNS INTEGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_revoked INTEGER;
BEGIN
  IF auth.uid() IS NULL
     OR NOT COALESCE(public.current_user_role() = 'admin', FALSE) THEN
    RAISE EXCEPTION 'Only an administrator can revoke student face templates.'
      USING ERRCODE = '42501';
  END IF;

  UPDATE public.student_face_templates
  SET revoked_at = COALESCE(revoked_at, NOW())
  WHERE student_id = p_student_id
    AND revoked_at IS NULL;

  GET DIAGNOSTICS v_revoked = ROW_COUNT;
  RETURN v_revoked;
END;
$$;

REVOKE ALL ON FUNCTION public.admin_revoke_student_face_templates(UUID)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_revoke_student_face_templates(UUID)
  TO authenticated;
