-- ============================================================================
-- 011 — Cloud sync and privacy controls for face data
--
-- Goals:
--   * Templates are synced only to/from teachers assigned to the student's
--     lecture, and only while an active consent exists.
--   * A school-scoped template key lets an assigned teacher's other device
--     decrypt downloaded templates. Only the encrypted envelope is stored in
--     the template table; the key is served through a definer RPC and is not
--     readable by admins or students.
--   * Consent withdrawal and administrative purges delete server templates and
--     write an audit record (never the embedding bytes).
--   * A retention setting and scheduled purge function remove templates for
--     students who left more than the configured number of months ago.
-- ============================================================================

ALTER TABLE public.students
  ADD COLUMN IF NOT EXISTS departed_at TIMESTAMPTZ;

ALTER TABLE public.school_settings
  ADD COLUMN IF NOT EXISTS face_template_retention_months INTEGER
    NOT NULL DEFAULT 12
    CHECK (face_template_retention_months BETWEEN 1 AND 120);

-- A school-wide key is required only for cross-device decryption. It is never
-- written into a template row or returned by the admin RPCs below.
CREATE TABLE IF NOT EXISTS public.school_biometric_settings (
  id SMALLINT PRIMARY KEY CHECK (id = 1),
  face_template_key TEXT NOT NULL
    CHECK (length(face_template_key) BETWEEN 40 AND 128),
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  created_by UUID REFERENCES public.profiles(id) ON DELETE SET NULL
);

ALTER TABLE public.school_biometric_settings ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON TABLE public.school_biometric_settings
  FROM PUBLIC, anon, authenticated;

-- Audit rows intentionally contain only metadata. Embeddings and encryption
-- material must never be copied into this table.
CREATE TABLE IF NOT EXISTS public.student_biometric_audit (
  id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  student_id UUID NOT NULL REFERENCES public.students(id) ON DELETE CASCADE,
  actor_id UUID REFERENCES public.profiles(id) ON DELETE SET NULL,
  action TEXT NOT NULL CHECK (action IN (
    'enrolled',
    're_enrolled',
    'consent_withdrawn',
    'purged',
    'retention_purged'
  )),
  template_id UUID,
  model_version TEXT,
  details JSONB NOT NULL DEFAULT '{}'::jsonb,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_biometric_audit_student
  ON public.student_biometric_audit (student_id, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_biometric_audit_created
  ON public.student_biometric_audit (created_at DESC);

ALTER TABLE public.student_biometric_audit ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "biometric_audit_admin_select"
  ON public.student_biometric_audit;
CREATE POLICY "biometric_audit_admin_select"
  ON public.student_biometric_audit
  FOR SELECT
  USING (public.current_user_role() = 'admin');

-- Migration 006 grants default privileges on future tables. Audit rows are
-- written only by definer functions/triggers, so client writes are revoked.
REVOKE ALL ON TABLE public.student_biometric_audit
  FROM PUBLIC, anon, authenticated;
GRANT SELECT ON TABLE public.student_biometric_audit TO authenticated;

-- ----------------------------------------------------------------------------
-- Consent-aware template policies
-- ----------------------------------------------------------------------------

DROP POLICY IF EXISTS "face_templates_teacher_select"
  ON public.student_face_templates;
DROP POLICY IF EXISTS "face_templates_teacher_insert"
  ON public.student_face_templates;
CREATE POLICY "face_templates_teacher_select"
  ON public.student_face_templates
  FOR SELECT
  USING (
    public.teacher_can_manage_student_biometrics(student_id)
    AND EXISTS (
      SELECT 1
      FROM public.student_biometric_consents AS consent
      WHERE consent.student_id = student_face_templates.student_id
        AND consent.withdrawn_at IS NULL
    )
  );
CREATE POLICY "face_templates_teacher_insert"
  ON public.student_face_templates
  FOR INSERT
  WITH CHECK (
    created_by = auth.uid()
    AND public.teacher_can_manage_student_biometrics(student_id)
    AND EXISTS (
      SELECT 1
      FROM public.student_biometric_consents AS consent
      WHERE consent.student_id = student_face_templates.student_id
        AND consent.withdrawn_at IS NULL
    )
  );

-- ----------------------------------------------------------------------------
-- Audit trigger for enrollment/re-enrollment
-- ----------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION public.audit_student_face_template_insert()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_re_enrolled BOOLEAN;
BEGIN
  SELECT EXISTS (
    SELECT 1
    FROM public.student_face_templates AS template
    WHERE template.student_id = NEW.student_id
      AND template.id <> NEW.id
  ) INTO v_re_enrolled;

  INSERT INTO public.student_biometric_audit (
    student_id,
    actor_id,
    action,
    template_id,
    model_version,
    details
  )
  VALUES (
    NEW.student_id,
    NEW.created_by,
    CASE WHEN v_re_enrolled THEN 're_enrolled' ELSE 'enrolled' END,
    NEW.id,
    NEW.model_version,
    jsonb_build_object('quality_score', NEW.quality_score)
  );

  RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.audit_student_face_template_insert()
  FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS audit_student_face_template_insert
  ON public.student_face_templates;
CREATE TRIGGER audit_student_face_template_insert
  AFTER INSERT
  ON public.student_face_templates
  FOR EACH ROW
  EXECUTE FUNCTION public.audit_student_face_template_insert();

-- A student becomes "departed" when the roster row is deactivated. Retention is
-- measured from that timestamp (or the student's creation time for legacy
-- inactive rows).
CREATE OR REPLACE FUNCTION public.set_student_departed_at()
RETURNS TRIGGER
LANGUAGE plpgsql
SET search_path = ''
AS $$
BEGIN
  IF TG_OP = 'INSERT' THEN
    -- OLD is not assigned for INSERT, so it must not be referenced here.
    NEW.departed_at := CASE
      WHEN NEW.active = FALSE THEN COALESCE(NEW.departed_at, NOW())
      ELSE NULL
    END;
  ELSIF NEW.active = TRUE THEN
    NEW.departed_at := NULL;
  ELSIF OLD.active = TRUE THEN
    NEW.departed_at := COALESCE(NEW.departed_at, NOW());
  END IF;
  RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.set_student_departed_at()
  FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS set_student_departed_at ON public.students;
CREATE TRIGGER set_student_departed_at
  BEFORE INSERT OR UPDATE OF active
  ON public.students
  FOR EACH ROW
  EXECUTE FUNCTION public.set_student_departed_at();

CREATE INDEX IF NOT EXISTS idx_students_departed_at
  ON public.students (departed_at)
  WHERE active = FALSE;

-- Legacy inactive rows never fired the trigger. Their creation date is the
-- best available retention clock and matches the purge function's fallback.
UPDATE public.students
SET departed_at = created_at
WHERE active = FALSE
  AND departed_at IS NULL;


-- ----------------------------------------------------------------------------
-- School template key
-- ----------------------------------------------------------------------------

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
  IF p_key IS NULL OR length(p_key) < 40 OR length(p_key) > 128 THEN
    RAISE EXCEPTION 'The face-template key is invalid.'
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

  RETURN v_key;
END;
$$;

REVOKE ALL ON FUNCTION public.ensure_school_face_template_key(TEXT)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.ensure_school_face_template_key(TEXT)
  TO authenticated;

-- ----------------------------------------------------------------------------
-- Consent withdrawal and purge
-- ----------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION public.teacher_withdraw_student_biometric_consent(
  p_student_id UUID
)
RETURNS INTEGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_withdrawn INTEGER;
  v_deleted INTEGER;
BEGIN
  IF auth.uid() IS NULL
     OR NOT public.teacher_can_manage_student_biometrics(p_student_id) THEN
    RAISE EXCEPTION 'Only the assigned teacher can withdraw this consent.'
      USING ERRCODE = '42501';
  END IF;

  UPDATE public.student_biometric_consents
  SET withdrawn_at = COALESCE(withdrawn_at, NOW())
  WHERE student_id = p_student_id
    AND withdrawn_at IS NULL;
  GET DIAGNOSTICS v_withdrawn = ROW_COUNT;

  SELECT count(*)
  INTO v_deleted
  FROM public.student_face_templates
  WHERE student_id = p_student_id;

  -- Withdrawal deletes the envelopes immediately instead of waiting for the
  -- nightly retention job. RLS would hide them, but they must not remain at
  -- rest after consent is gone.
  DELETE FROM public.student_face_templates
  WHERE student_id = p_student_id;

  UPDATE public.students
  SET face_enrolled_at = NULL
  WHERE id = p_student_id;

  INSERT INTO public.student_biometric_audit (
    student_id, actor_id, action, details
  )
  VALUES (
    p_student_id,
    auth.uid(),
    'consent_withdrawn',
    jsonb_build_object(
      'consents_withdrawn', v_withdrawn,
      'template_count', v_deleted
    )
  );

  RETURN v_withdrawn;
END;
$$;

REVOKE ALL ON FUNCTION public.teacher_withdraw_student_biometric_consent(UUID)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.teacher_withdraw_student_biometric_consent(UUID)
  TO authenticated;

CREATE OR REPLACE FUNCTION public.admin_withdraw_and_purge_student_face_data(
  p_student_id UUID,
  p_reason TEXT DEFAULT NULL
)
RETURNS INTEGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_deleted INTEGER;
  v_reason TEXT := NULLIF(btrim(COALESCE(p_reason, '')), '');
BEGIN
  IF auth.uid() IS NULL
     OR NOT COALESCE(public.current_user_role() = 'admin', FALSE) THEN
    RAISE EXCEPTION 'Only an administrator can purge face data.'
      USING ERRCODE = '42501';
  END IF;
  IF p_student_id IS NULL OR NOT EXISTS (
    SELECT 1 FROM public.students WHERE id = p_student_id
  ) THEN
    RAISE EXCEPTION 'The student does not exist.'
      USING ERRCODE = '22023';
  END IF;

  UPDATE public.student_biometric_consents
  SET withdrawn_at = COALESCE(withdrawn_at, NOW())
  WHERE student_id = p_student_id
    AND withdrawn_at IS NULL;

  SELECT count(*)
  INTO v_deleted
  FROM public.student_face_templates
  WHERE student_id = p_student_id;

  INSERT INTO public.student_biometric_audit (
    student_id, actor_id, action, details
  )
  VALUES (
    p_student_id,
    auth.uid(),
    'purged',
    jsonb_build_object(
      'reason', v_reason,
      'template_count', v_deleted
    )
  );

  DELETE FROM public.student_face_templates
  WHERE student_id = p_student_id;

  UPDATE public.students
  SET face_enrolled_at = NULL
  WHERE id = p_student_id;

  RETURN v_deleted;
END;
$$;

REVOKE ALL ON FUNCTION public.admin_withdraw_and_purge_student_face_data(
  UUID, TEXT
) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_withdraw_and_purge_student_face_data(
  UUID, TEXT
) TO authenticated;


-- ----------------------------------------------------------------------------
-- Retention purge
-- ----------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION public.purge_expired_face_templates()
RETURNS INTEGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_retention_months INTEGER;
  v_student_id UUID;
  v_deleted INTEGER;
  v_total INTEGER := 0;
BEGIN
  IF auth.uid() IS NOT NULL
     AND NOT COALESCE(public.current_user_role() = 'admin', FALSE) THEN
    RAISE EXCEPTION 'Only an administrator or the scheduler can purge templates.'
      USING ERRCODE = '42501';
  END IF;

  SELECT face_template_retention_months
  INTO v_retention_months
  FROM public.school_settings
  WHERE id = 1;
  v_retention_months := COALESCE(v_retention_months, 12);

  FOR v_student_id IN
    SELECT DISTINCT template.student_id
    FROM public.student_face_templates AS template
    JOIN public.students AS student ON student.id = template.student_id
    WHERE (
      student.active = FALSE
      AND COALESCE(student.departed_at, student.created_at)
        < NOW() - make_interval(months => v_retention_months)
    )
    OR EXISTS (
      SELECT 1
      FROM public.student_biometric_consents AS consent
      WHERE consent.student_id = template.student_id
        AND consent.withdrawn_at IS NOT NULL
    )
  LOOP
    SELECT count(*)
    INTO v_deleted
    FROM public.student_face_templates
    WHERE student_id = v_student_id;

    INSERT INTO public.student_biometric_audit (
      student_id, action, details
    )
    VALUES (
      v_student_id,
      'retention_purged',
      jsonb_build_object(
        'retention_months', v_retention_months,
        'template_count', v_deleted
      )
    );

    DELETE FROM public.student_face_templates
    WHERE student_id = v_student_id;

    UPDATE public.student_biometric_consents
    SET withdrawn_at = COALESCE(withdrawn_at, NOW())
    WHERE student_id = v_student_id
      AND withdrawn_at IS NULL;

    UPDATE public.students
    SET face_enrolled_at = NULL
    WHERE id = v_student_id;

    v_total := v_total + v_deleted;
  END LOOP;

  RETURN v_total;
END;
$$;

REVOKE ALL ON FUNCTION public.purge_expired_face_templates()
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.purge_expired_face_templates()
  TO authenticated;

COMMENT ON FUNCTION public.purge_expired_face_templates() IS
  'Deletes face templates after consent withdrawal or after an inactive student has been gone for the configured retention period. Run daily with pg_cron.';

-- ----------------------------------------------------------------------------
-- Administrator status listing (metadata only; never embeddings)
-- ----------------------------------------------------------------------------

CREATE OR REPLACE FUNCTION public.admin_biometric_student_page(
  p_search TEXT DEFAULT NULL,
  p_limit INTEGER DEFAULT 50,
  p_offset INTEGER DEFAULT 0
)
RETURNS TABLE (
  student_id UUID,
  student_code TEXT,
  first_name TEXT,
  last_name TEXT,
  grade_level SMALLINT,
  homeroom TEXT,
  active BOOLEAN,
  departed_at TIMESTAMPTZ,
  face_enrolled_at TIMESTAMPTZ,
  consent_status TEXT,
  consent_type TEXT,
  consent_given_by TEXT,
  consented_at TIMESTAMPTZ,
  withdrawn_at TIMESTAMPTZ,
  active_template_count BIGINT,
  last_audit_action TEXT,
  last_audit_at TIMESTAMPTZ
)
LANGUAGE sql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
  SELECT
    student.id,
    student.student_code,
    student.first_name,
    student.last_name,
    student.grade_level,
    student.homeroom,
    student.active,
    student.departed_at,
    student.face_enrolled_at,
    CASE
      WHEN consent.id IS NULL THEN 'none'
      WHEN consent.withdrawn_at IS NOT NULL THEN 'withdrawn'
      ELSE 'active'
    END,
    consent.consent_type,
    consent.consent_given_by,
    consent.consented_at,
    consent.withdrawn_at,
    (
      SELECT count(*)
      FROM public.student_face_templates AS template
      WHERE template.student_id = student.id
        AND template.revoked_at IS NULL
    ),
    audit.action,
    audit.created_at
  FROM public.students AS student
  LEFT JOIN LATERAL (
    SELECT c.*
    FROM public.student_biometric_consents AS c
    WHERE c.student_id = student.id
    ORDER BY c.consented_at DESC, c.id DESC
    LIMIT 1
  ) AS consent ON TRUE
  LEFT JOIN LATERAL (
    SELECT a.action, a.created_at
    FROM public.student_biometric_audit AS a
    WHERE a.student_id = student.id
    ORDER BY a.created_at DESC, a.id DESC
    LIMIT 1
  ) AS audit ON TRUE
  WHERE auth.uid() IS NOT NULL
    AND public.current_user_role() = 'admin'
    AND (
      p_search IS NULL
      OR CONCAT_WS(' ', student.student_code, student.first_name, student.last_name)
        ILIKE '%' || p_search || '%'
    )
  ORDER BY student.last_name ASC, student.first_name ASC, student.id ASC
  LIMIT GREATEST(p_limit, 0)
  OFFSET GREATEST(p_offset, 0)
$$;

REVOKE ALL ON FUNCTION public.admin_biometric_student_page(TEXT, INTEGER, INTEGER)
  FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.admin_biometric_student_page(TEXT, INTEGER, INTEGER)
  TO authenticated;

COMMENT ON FUNCTION public.admin_biometric_student_page(TEXT, INTEGER, INTEGER) IS
  'Admin metadata listing: consent status and template counts only, never embedding bytes.';

