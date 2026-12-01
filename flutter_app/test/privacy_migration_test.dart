import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  File migration() {
    final candidates = [
      File('../supabase/migrations/011_face_privacy_and_cloud_sync.sql'),
      File('supabase/migrations/011_face_privacy_and_cloud_sync.sql'),
    ];
    return candidates.firstWhere(
      (file) => file.existsSync(),
      orElse: () => throw StateError(
        'Could not find migration 011 from ${Directory.current.path}.',
      ),
    );
  }

  test('face template policies require active consent', () {
    final sql = migration().readAsStringSync();
    final selectPolicy = sql.substring(
      sql.indexOf('CREATE POLICY "face_templates_teacher_select"'),
      sql.indexOf('CREATE POLICY "face_templates_teacher_insert"'),
    );
    final insertPolicy = sql.substring(
      sql.indexOf('CREATE POLICY "face_templates_teacher_insert"'),
      sql.indexOf(
          '-- ----------------------------------------------------------------------------\n-- Audit trigger'),
    );

    expect(selectPolicy, contains('teacher_can_manage_student_biometrics'));
    expect(selectPolicy, contains('consent.withdrawn_at IS NULL'));
    expect(insertPolicy, contains('created_by = auth.uid()'));
    expect(insertPolicy, contains('consent.withdrawn_at IS NULL'));
  });

  test('school key and audit data are not client-readable tables', () {
    final sql = migration().readAsStringSync();

    expect(
      sql,
      contains(
        'REVOKE ALL ON TABLE public.school_biometric_settings\n'
        '  FROM PUBLIC, anon, authenticated;',
      ),
    );
    expect(
      sql,
      contains(
        'REVOKE ALL ON TABLE public.student_biometric_audit\n'
        '  FROM PUBLIC, anon, authenticated;',
      ),
    );
    expect(
      sql,
      contains(
        'GRANT SELECT ON TABLE public.student_biometric_audit TO authenticated;',
      ),
    );
    expect(sql, contains('public.current_user_role() = \'admin\''));
    final keyFunction = sql.substring(
      sql.indexOf(
        'CREATE OR REPLACE FUNCTION public.ensure_school_face_template_key',
      ),
      sql.indexOf(
          'REVOKE ALL ON FUNCTION public.ensure_school_face_template_key'),
    );
    expect(keyFunction, contains('lecture.teacher_id = auth.uid()'));
  });

  test('admin listing and audit never expose embeddings', () {
    final sql = migration().readAsStringSync();
    final adminPage = sql.substring(
      sql.indexOf(
          'CREATE OR REPLACE FUNCTION public.admin_biometric_student_page'),
    );
    final auditTable = sql.substring(
      sql.indexOf('CREATE TABLE IF NOT EXISTS public.student_biometric_audit'),
      sql.indexOf(
          'ALTER TABLE public.student_biometric_audit ENABLE ROW LEVEL SECURITY'),
    );

    final signature = adminPage.substring(0, adminPage.indexOf('LANGUAGE sql'));
    expect(signature, contains('active_template_count BIGINT'));
    expect(signature, isNot(contains('embedding')));
    expect(adminPage, isNot(contains('template.embedding')));
    expect(auditTable, isNot(contains('embedding')));
    expect(auditTable, contains('details JSONB'));
  });

  test('withdrawal, purge and retention are definer-only writes', () {
    final sql = migration().readAsStringSync();

    for (final functionName in [
      'public.teacher_withdraw_student_biometric_consent',
      'public.admin_withdraw_and_purge_student_face_data',
      'public.purge_expired_face_templates',
    ]) {
      final start = sql.indexOf('CREATE OR REPLACE FUNCTION $functionName');
      expect(start, greaterThanOrEqualTo(0),
          reason: '$functionName is missing');
      final body = sql.substring(start);
      expect(body, contains('SECURITY DEFINER'));
      expect(body, contains("SET search_path = ''"));
      expect(body, contains('DELETE FROM public.student_face_templates'));
    }
    expect(
      sql,
      contains('SELECT face_template_retention_months'),
    );
    expect(
      sql,
      contains('make_interval(months => v_retention_months)'),
    );
  });
}
