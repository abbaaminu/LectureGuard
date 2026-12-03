import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  File repoFile(String path) {
    final candidates = [File('../$path'), File(path)];
    return candidates.firstWhere(
      (file) => file.existsSync(),
      orElse: () => throw StateError(
        'Could not find $path from ${Directory.current.path}.',
      ),
    );
  }

  test('README documents assigned-teacher key access and admin rotation', () {
    final readme = repoFile('README.md').readAsStringSync();

    expect(readme, isNot(contains('Anyone with a teacher login')));
    expect(
        readme, contains('active enrolment in one of its assigned lectures'));
    expect(readme, contains('unassigned teacher cannot request the key'));
    expect(readme, contains('rotate_school_face_template_key'));
    expect(readme, contains('rotation revokes active'));
    expect(readme, contains('students to re-enrol'));
  });

  test('README rotation claim matches an implemented migration', () {
    final migration = repoFile(
      'supabase/migrations/012_face_template_key_validation_and_rotation.sql',
    ).readAsStringSync();

    expect(migration, contains('rotate_school_face_template_key'));
    expect(migration, contains("'key_rotated'"));
    expect(
        migration,
        contains('REVOKE ALL ON FUNCTION '
            'public.rotate_school_face_template_key(TEXT)'));
  });
}
