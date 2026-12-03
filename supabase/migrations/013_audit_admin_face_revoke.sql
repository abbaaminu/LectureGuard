-- ============================================================================
-- 013 — Audit the administrative face-template revoke path
--
-- admin_revoke_student_face_templates() changed revoked_at without leaving an
-- audit trail. The app usually calls the withdraw-and-purge RPC instead, but
-- the exposed revoke path is still a legitimate administrative action and must
-- be attributable. This migration adds a 'revoked' audit action and writes one
-- metadata-only row per call. It never copies an envelope, embedding or key.
-- ============================================================================

ALTER TABLE public.student_biometric_audit
  DROP CONSTRAINT IF EXISTS student_biometric_audit_action_check;
ALTER TABLE public.student_biometric_audit
  ADD CONSTRAINT student_biometric_audit_action_check
  CHECK (action IN (
    'enrolled',
    're_enrolled',
    'consent_withdrawn',
    'purged',
    'retention_purged',
    'key_rotated',
    'revoked'
  ));

CREATE OR REPLACE FUNCTION public.admin_revoke_student_face_templates(
  p_student_id UUID
)
RETURNS INTEGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_revoked INTEGER := 0;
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

  -- The trigger above also clears face_enrolled_at, but keeping this explicit
  -- makes the administrative action correct even if the trigger is removed.
  UPDATE public.students
  SET face_enrolled_at = NULL
  WHERE id = p_student_id;

  INSERT INTO public.student_biometric_audit (
    student_id, actor_id, action, details
  )
  VALUES (
    p_student_id,
    auth.uid(),
    'revoked',
    jsonb_build_object('template_count', v_revoked)
  );

  RETURN v_revoked;
END
$$;

REVOKE ALL ON FUNCTION public.admin_revoke_student_face_templates(UUID)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_revoke_student_face_templates(UUID)
  TO authenticated;

COMMENT ON FUNCTION public.admin_revoke_student_face_templates(UUID) IS
  'Admin-only revocation that marks active envelopes revoked, clears face_enrolled_at and writes a metadata-only audit row.';
