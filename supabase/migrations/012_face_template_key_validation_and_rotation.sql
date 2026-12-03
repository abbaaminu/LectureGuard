-- ============================================================================
-- 012 — Validate and rotate the school face-template key
--
-- The original key RPC accepted any 40-128 character string. An assigned
-- teacher could therefore first-write a value such as "!!!!…" that no client
-- can decode, which breaks cross-device template sync for the whole school.
--
-- This migration:
--   * accepts only a canonical base64url value that decodes to exactly 32
--     bytes (the AES-256 key length used by the Flutter client);
--   * refuses to serve a legacy invalid key, so clients fail closed with a
--     clear message instead of silently importing garbage;
--   * adds an administrator-only, audited rotation RPC that stores a new valid
--     key, revokes the old template envelopes, clears every affected
--     face_enrolled_at timestamp and writes metadata-only audit rows;
--   * exposes only the rotation timestamp to assigned teachers, never the key
--     itself, so a client can distinguish first adoption from a rotation.
-- ============================================================================

ALTER TABLE public.school_biometric_settings
  ADD COLUMN IF NOT EXISTS rotated_at TIMESTAMPTZ;

-- Base64url uses '-' and '_' instead of '+' and '/', and may be unpadded.
-- CASE makes the decode run only after the shape check, so malformed input
-- returns FALSE instead of raising "invalid input syntax for type bytea".
CREATE OR REPLACE FUNCTION public.is_valid_school_face_template_key(
  p_key TEXT
)
RETURNS BOOLEAN
LANGUAGE sql
IMMUTABLE
SET search_path = ''
AS $$
  SELECT CASE
    WHEN p_key IS NULL
      OR p_key !~ '^[A-Za-z0-9_-]{43}=?$' THEN FALSE
    ELSE octet_length(
      decode(
        translate(p_key, '-_', '+/')
          || repeat('=', (4 - length(p_key) % 4) % 4),
        'base64'
      )
    ) = 32
  END
$$;

REVOKE ALL ON FUNCTION public.is_valid_school_face_template_key(TEXT)
  FROM PUBLIC, anon, authenticated;


CREATE OR REPLACE FUNCTION public.ensure_school_face_template_key(
  p_key TEXT
)
RETURNS TEXT
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_key TEXT;
BEGIN
  IF auth.uid() IS NULL
     OR NOT COALESCE(public.current_user_role() = 'teacher', FALSE)
     OR NOT EXISTS (
       SELECT 1
       FROM public.enrollments AS enrollment
       JOIN public.lectures AS lecture ON lecture.id = enrollment.lecture_id
       WHERE lecture.teacher_id = auth.uid()
         AND enrollment.active = TRUE
     ) THEN
    RAISE EXCEPTION 'Only an assigned teacher can access the school face key.'
      USING ERRCODE = '42501';
  END IF;
  IF NOT public.is_valid_school_face_template_key(p_key) THEN
    RAISE EXCEPTION
      'The face-template key must be a base64url-encoded 32-byte value.'
      USING ERRCODE = '22023';
  END IF;

  INSERT INTO public.school_biometric_settings (
    id, face_template_key, created_by
  )
  VALUES (1, p_key, auth.uid())
  ON CONFLICT (id) DO NOTHING;

  SELECT settings.face_template_key
  INTO v_key
  FROM public.school_biometric_settings AS settings
  WHERE settings.id = 1;

  IF NOT public.is_valid_school_face_template_key(v_key) THEN
    RAISE EXCEPTION
      'The stored school face-template key is invalid; an administrator must rotate it.'
      USING ERRCODE = '22023';
  END IF;

  RETURN v_key;
END
$$;

REVOKE ALL ON FUNCTION public.ensure_school_face_template_key(TEXT)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.ensure_school_face_template_key(TEXT)
  TO authenticated;

-- Assigned teachers need only the rotation timestamp to tell "this is the
-- first device adopting the school key" from "an administrator rotated it".
-- The old or new key is never returned by this function.
CREATE OR REPLACE FUNCTION public.school_face_template_key_rotated_at()
RETURNS TIMESTAMPTZ
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_rotated_at TIMESTAMPTZ;
BEGIN
  IF auth.uid() IS NULL
     OR NOT COALESCE(public.current_user_role() = 'teacher', FALSE)
     OR NOT EXISTS (
       SELECT 1
       FROM public.enrollments AS enrollment
       JOIN public.lectures AS lecture ON lecture.id = enrollment.lecture_id
       WHERE lecture.teacher_id = auth.uid()
         AND enrollment.active = TRUE
     ) THEN
    RAISE EXCEPTION 'Only an assigned teacher can read the key rotation state.'
      USING ERRCODE = '42501';
  END IF;

  SELECT settings.rotated_at
  INTO v_rotated_at
  FROM public.school_biometric_settings AS settings
  WHERE settings.id = 1;

  RETURN v_rotated_at;
END
$$;

REVOKE ALL ON FUNCTION public.school_face_template_key_rotated_at()
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.school_face_template_key_rotated_at()
  TO authenticated;

-- Reject new invalid values while allowing an already-poisoned installation to
-- be repaired by rotate_school_face_template_key(). NOT VALID deliberately does
-- not scan legacy rows; the ensure RPC below refuses to serve them.
ALTER TABLE public.school_biometric_settings
  DROP CONSTRAINT IF EXISTS school_biometric_settings_face_template_key_check;
ALTER TABLE public.school_biometric_settings
  ADD CONSTRAINT school_biometric_settings_face_template_key_format_check
  CHECK (public.is_valid_school_face_template_key(face_template_key))
  NOT VALID;

-- Adding a rotation action is metadata only; the audit table still has no
-- embedding/key column.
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
    'key_rotated'
  ));

CREATE OR REPLACE FUNCTION public.rotate_school_face_template_key(
  p_key TEXT
)
RETURNS TABLE (
  revoked_template_count INTEGER,
  affected_student_count INTEGER,
  rotated_at TIMESTAMPTZ
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_now TIMESTAMPTZ := NOW();
  v_revoked INTEGER := 0;
  v_students INTEGER := 0;
BEGIN
  IF auth.uid() IS NULL
     OR NOT COALESCE(public.current_user_role() = 'admin', FALSE) THEN
    RAISE EXCEPTION 'Only an administrator can rotate the school face key.'
      USING ERRCODE = '42501';
  END IF;
  IF NOT public.is_valid_school_face_template_key(p_key) THEN
    RAISE EXCEPTION
      'The face-template key must be a base64url-encoded 32-byte value.'
      USING ERRCODE = '22023';
  END IF;

  SELECT count(*), count(DISTINCT template.student_id)
  INTO v_revoked, v_students
  FROM public.student_face_templates AS template
  WHERE template.revoked_at IS NULL;

  -- Metadata-only audit for every affected student. The template envelopes
  -- themselves are not copied into the audit table.
  INSERT INTO public.student_biometric_audit (
    student_id, actor_id, action, details
  )
  SELECT
    template.student_id,
    auth.uid(),
    'key_rotated',
    jsonb_build_object(
      'template_count', count(*),
      'rotated_at', v_now
    )
  FROM public.student_face_templates AS template
  WHERE template.revoked_at IS NULL
  GROUP BY template.student_id;

  UPDATE public.student_face_templates
  SET revoked_at = v_now
  WHERE revoked_at IS NULL;

  UPDATE public.students
  SET face_enrolled_at = NULL
  WHERE id IN (
    SELECT template.student_id
    FROM public.student_face_templates AS template
    WHERE template.revoked_at = v_now
  );

  INSERT INTO public.school_biometric_settings (
    id, face_template_key, created_at, created_by, rotated_at
  )
  VALUES (1, p_key, v_now, auth.uid(), v_now)
  ON CONFLICT (id) DO UPDATE
  SET face_template_key = EXCLUDED.face_template_key,
      created_by = EXCLUDED.created_by,
      rotated_at = EXCLUDED.rotated_at;

  RETURN QUERY SELECT v_revoked, v_students, v_now;
END
$$;

REVOKE ALL ON FUNCTION public.rotate_school_face_template_key(TEXT)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.rotate_school_face_template_key(TEXT)
  TO authenticated;

COMMENT ON FUNCTION public.is_valid_school_face_template_key(TEXT) IS
  'TRUE only for a base64url string that decodes to exactly 32 bytes.';
COMMENT ON FUNCTION public.rotate_school_face_template_key(TEXT) IS
  'Admin-only audited key rotation. Revokes active envelopes and marks affected students for re-enrolment; never returns key material.';

