import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:lecture_guard/models/attendance_models.dart';

void main() {
  test(
      'student map round-trip preserves profile fields and normalizes initials',
      () {
    final student = Student(
      id: 'student-1',
      studentCode: 'STU-1',
      firstName: 'Élodie',
      lastName: 'Álvarez',
      gradeLevel: 11,
      homeroom: '11A',
      faceEnrolledAt: DateTime.utc(2026, 11, 20, 9),
    );

    final restored = Student.fromMap(student.toMap());

    expect(restored.id, student.id);
    expect(restored.firstName, student.firstName);
    expect(restored.faceEnrolledAt, student.faceEnrolledAt);
    expect(student.toMap(), containsPair('face_enrolled_at', isNotNull));
    expect(
      student.toMap().keys,
      isNot(contains('biometric_enrollment_method')),
    );
    expect(restored.sortInitial, 'A');
    expect(
      const Student(
        id: 'student-2',
        studentCode: 'STU-2',
        firstName: 'Unknown',
        lastName: '123 Smith',
        gradeLevel: 9,
        homeroom: '9A',
      ).sortInitial,
      '#',
    );
  });

  test('attendance record SQLite map preserves sync and override metadata', () {
    final record = AttendanceRecord(
      id: 'record-1',
      sessionId: 'session-1',
      lectureId: 'lecture-1',
      studentId: 'student-1',
      status: AttendanceStatus.late,
      checkedInAt: DateTime(2026, 11, 20, 9, 15),
      biometricVerified: true,
      biometricMethod: 'face',
      identityMethod: 'face_match',
      matchScore: 0.94,
      overrideReason: 'Teacher corrected status',
      overrideBy: 'teacher-1',
      syncStatus: SyncStatus.failed,
      deviceRecordedAt: DateTime(2026, 11, 20, 9, 15),
      rowVersion: 7,
      attemptCount: 2,
    );

    final restored = AttendanceRecord.fromMap(record.toSqliteMap());

    expect(restored.status, AttendanceStatus.late);
    expect(restored.syncStatus, SyncStatus.failed);
    expect(restored.overrideBy, 'teacher-1');
    expect(restored.overrideReason, 'Teacher corrected status');
    expect(restored.rowVersion, 7);
    expect(restored.attemptCount, 2);
    expect(restored.identityMethod, 'face_match');
    expect(restored.matchScore, 0.94);
    expect(restored.isLocked, isTrue);
    expect(
        restored.toSupabasePayload(), containsPair('override_by', 'teacher-1'));
    expect(
      restored.toSupabasePayload(),
      containsPair('identity_method', 'face_match'),
    );
    expect(restored.toSupabasePayload(), containsPair('match_score', 0.94));
  });

  test('face template and consent maps preserve only their stored fields', () {
    final template = FaceTemplate(
      id: 'template-1',
      studentId: 'student-1',
      encryptedEmbedding: Uint8List.fromList([0xA1, 0xB2]),
      encryptionNonce: Uint8List.fromList(List.filled(12, 3)),
      encryptionMac: Uint8List.fromList(List.filled(16, 4)),
      modelVersion: 'face-model-v1',
      qualityScore: 0.91,
      createdBy: 'teacher-1',
      createdAt: DateTime.utc(2026, 11, 20),
    );
    final restoredTemplate = FaceTemplate.fromMap(template.toSqliteMap());
    expect(restoredTemplate.encryptedEmbedding, [0xA1, 0xB2]);
    expect(restoredTemplate.modelVersion, 'face-model-v1');
    expect(restoredTemplate.qualityScore, 0.91);

    final consent = StudentBiometricConsent(
      id: 'consent-1',
      studentId: 'student-1',
      consentGivenBy: 'Guardian One',
      consentType: 'guardian',
      consentedAt: DateTime.utc(2026, 11, 20),
    );
    final restoredConsent =
        StudentBiometricConsent.fromMap(consent.toSqliteMap());
    expect(restoredConsent.consentGivenBy, 'Guardian One');
    expect(restoredConsent.consentType, 'guardian');
    expect(restoredConsent.withdrawnAt, isNull);
  });

  test('attendance record payload sends timestamps in UTC', () {
    final checkedInAt = DateTime(2026, 11, 20, 9, 15);
    final record = AttendanceRecord(
      id: 'record-1',
      sessionId: 'session-1',
      lectureId: 'lecture-1',
      studentId: 'student-1',
      status: AttendanceStatus.present,
      checkedInAt: checkedInAt,
      deviceRecordedAt: checkedInAt,
    );

    final payload = record.toSupabasePayload();
    final sentCheckIn = payload['checked_in_at'] as String;
    final sentDeviceTime = payload['device_recorded_at'] as String;

    expect(sentCheckIn, endsWith('Z'));
    expect(sentDeviceTime, endsWith('Z'));
    expect(DateTime.parse(sentCheckIn).isUtc, isTrue);
    expect(
      DateTime.parse(sentCheckIn).isAtSameMomentAs(checkedInAt),
      isTrue,
    );
    expect(
      DateTime.parse(sentDeviceTime).isAtSameMomentAs(checkedInAt),
      isTrue,
    );
  });

  test('school setting reads SQLite and Supabase boolean representations', () {
    expect(
      SchoolSettings.fromMap({'excused_counts_as_attended': 0})
          .excusedCountsAsAttended,
      isFalse,
    );
    expect(
      SchoolSettings.fromMap({'excused_counts_as_attended': true})
          .excusedCountsAsAttended,
      isTrue,
    );
  });
}
