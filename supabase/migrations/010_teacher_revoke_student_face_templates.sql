CREATE OR REPLACE FUNCTION public.teacher_revoke_student_face_templates(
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
     OR NOT public.teacher_can_manage_student_biometrics(p_student_id) THEN
    RAISE EXCEPTION 'Only the assigned teacher can revoke this student''s face templates.'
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

REVOKE ALL ON FUNCTION public.teacher_revoke_student_face_templates(UUID)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.teacher_revoke_student_face_templates(UUID)
  TO authenticated;

CREATE OR REPLACE FUNCTION public.sync_student_face_enrolled_at()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
  UPDATE public.students
  SET face_enrolled_at = (
    SELECT MAX(template.created_at)
    FROM public.student_face_templates AS template
    WHERE template.student_id = NEW.student_id
      AND template.revoked_at IS NULL
  )
  WHERE id = NEW.student_id;
  RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.sync_student_face_enrolled_at()
  FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS sync_student_face_enrolled_at
  ON public.student_face_templates;
CREATE TRIGGER sync_student_face_enrolled_at
  AFTER INSERT OR UPDATE OF created_at, revoked_at
  ON public.student_face_templates
  FOR EACH ROW
  EXECUTE FUNCTION public.sync_student_face_enrolled_at();
