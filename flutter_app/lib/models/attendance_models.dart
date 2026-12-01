import 'dart:typed_data';

import 'package:diacritic/diacritic.dart';

enum AttendanceStatus { present, late, absent, excused }

enum SyncStatus { pending, synced, failed }

enum UserRole { admin, teacher, student }

class StudentEnrollmentResult {
  final Student student;
  final bool syncedToCloud;
  final String? syncError;

  const StudentEnrollmentResult({
    required this.student,
    required this.syncedToCloud,
    this.syncError,
  });
}

/// Maps a `profiles.role` value to a [UserRole] without throwing.
///
/// `UserRole.values.byName` raises an [ArgumentError] for anything it does not
/// know, and that exception used to escape the sign-in flow and strand the user
/// on the "could not load your school profile" screen whenever the database
/// carried a role the shipped build predates (for example a role added by a
/// newer migration). Unknown or missing values return `null`, which the access
/// gate already renders as "no profile".
UserRole? userRoleFromName(String? value) {
  final normalized = value?.trim().toLowerCase();
  if (normalized == null || normalized.isEmpty) return null;
  for (final role in UserRole.values) {
    if (role.name == normalized) return role;
  }
  return null;
}

class Student {
  final String id;
  final String studentCode;
  final String firstName;
  final String lastName;
  final int? gradeLevel;
  final String? homeroom;
  final DateTime? faceEnrolledAt;

  const Student({
    required this.id,
    required this.studentCode,
    required this.firstName,
    required this.lastName,
    this.gradeLevel,
    this.homeroom,
    this.faceEnrolledAt,
  });

  String get fullName => lastName.isEmpty ? firstName : '$lastName, $firstName';
  String get displayName => '$firstName $lastName'.trim();
  String get sortInitial {
    final trimmed = lastName.trimLeft();
    if (trimmed.isEmpty) return '#';
    final initial = removeDiacritics(trimmed[0]).toUpperCase();
    return RegExp(r'^[A-Z]$').hasMatch(initial) ? initial : '#';
  }

  factory Student.fromMap(Map<String, dynamic> map) => Student(
        id: map['id'] as String,
        studentCode: map['student_code'] as String,
        firstName: map['first_name'] as String,
        lastName: map['last_name'] as String,
        gradeLevel: map['grade_level'] as int?,
        homeroom: map['homeroom'] as String?,
        faceEnrolledAt: map['face_enrolled_at'] == null
            ? null
            : DateTime.parse(map['face_enrolled_at'] as String),
      );

  Map<String, dynamic> toMap() => {
        'id': id,
        'student_code': studentCode,
        'first_name': firstName,
        'last_name': lastName,
        'grade_level': gradeLevel,
        'homeroom': homeroom,
        'face_enrolled_at': faceEnrolledAt?.toIso8601String(),
      };
}

class Lecture {
  final String id;
  final String courseCode;
  final String title;
  final String teacherId;
  final String teacherName;
  final String roomNumber;
  final int periodNumber;
  final String academicTerm;
  final int lateGraceMinutes;

  const Lecture({
    required this.id,
    required this.courseCode,
    required this.title,
    required this.teacherId,
    required this.teacherName,
    required this.roomNumber,
    required this.periodNumber,
    this.academicTerm = 'TBD',
    this.lateGraceMinutes = 10,
  });

  Lecture copyWith({
    String? roomNumber,
    int? periodNumber,
    String? academicTerm,
    int? lateGraceMinutes,
  }) =>
      Lecture(
        id: id,
        courseCode: courseCode,
        title: title,
        teacherId: teacherId,
        teacherName: teacherName,
        roomNumber: roomNumber ?? this.roomNumber,
        periodNumber: periodNumber ?? this.periodNumber,
        academicTerm: academicTerm ?? this.academicTerm,
        lateGraceMinutes: lateGraceMinutes ?? this.lateGraceMinutes,
      );

  factory Lecture.fromMap(Map<String, dynamic> map) => Lecture(
        id: map['id'] as String,
        courseCode: map['course_code'] as String,
        title: map['title'] as String,
        teacherId: map['teacher_id'] as String,
        teacherName: (map['teacher_name'] as String?) ?? 'Faculty',
        roomNumber: map['room_number'] as String,
        periodNumber: map['period_number'] as int,
        academicTerm: (map['academic_term'] as String?) ?? 'TBD',
        lateGraceMinutes: (map['late_grace_minutes'] as int?) ?? 10,
      );

  Map<String, dynamic> toMap() => {
        'id': id,
        'course_code': courseCode,
        'title': title,
        'teacher_id': teacherId,
        'teacher_name': teacherName,
        'room_number': roomNumber,
        'period_number': periodNumber,
        'academic_term': academicTerm,
        'late_grace_minutes': lateGraceMinutes,
      };
}

class TeacherProfile {
  final String id;
  final String fullName;
  final String email;

  const TeacherProfile({
    required this.id,
    required this.fullName,
    required this.email,
  });

  factory TeacherProfile.fromMap(Map<String, dynamic> map) => TeacherProfile(
        id: map['id'] as String,
        fullName: map['full_name'] as String,
        email: map['email'] as String,
      );
}

class AttendanceSession {
  final String id;
  final String lectureId;
  final String teacherId;
  final String deviceId;
  final String sessionDate;
  final DateTime startedAt;
  final DateTime? endedAt;
  final bool isLockedPassMode;
  final int enrolledCount;

  const AttendanceSession({
    required this.id,
    required this.lectureId,
    required this.teacherId,
    required this.deviceId,
    required this.sessionDate,
    required this.startedAt,
    this.endedAt,
    this.isLockedPassMode = true,
    required this.enrolledCount,
  });

  AttendanceSession copyWith({
    DateTime? endedAt,
    bool? isLockedPassMode,
  }) =>
      AttendanceSession(
        id: id,
        lectureId: lectureId,
        teacherId: teacherId,
        deviceId: deviceId,
        sessionDate: sessionDate,
        startedAt: startedAt,
        endedAt: endedAt ?? this.endedAt,
        isLockedPassMode: isLockedPassMode ?? this.isLockedPassMode,
        enrolledCount: enrolledCount,
      );

  factory AttendanceSession.fromMap(Map<String, dynamic> map) {
    final startedAt = DateTime.parse(map['started_at'] as String);
    final sessionDate = map['session_date'] as String?;
    return AttendanceSession(
      id: map['id'] as String,
      lectureId: map['lecture_id'] as String,
      teacherId: map['teacher_id'] as String,
      deviceId: map['device_id'] as String,
      sessionDate: sessionDate == null || sessionDate.isEmpty
          ? '${startedAt.year.toString().padLeft(4, '0')}-'
              '${startedAt.month.toString().padLeft(2, '0')}-'
              '${startedAt.day.toString().padLeft(2, '0')}'
          : sessionDate,
      startedAt: startedAt,
      endedAt: map['ended_at'] == null
          ? null
          : DateTime.parse(map['ended_at'] as String),
      isLockedPassMode: (map['is_locked_pass_mode'] as int) == 1,
      enrolledCount: map['enrolled_count'] as int,
    );
  }

  Map<String, dynamic> toMap() => {
        'id': id,
        'lecture_id': lectureId,
        'teacher_id': teacherId,
        'device_id': deviceId,
        'session_date': sessionDate,
        'started_at': startedAt.toIso8601String(),
        'ended_at': endedAt?.toIso8601String(),
        'is_locked_pass_mode': isLockedPassMode ? 1 : 0,
        'enrolled_count': enrolledCount,
      };

  Map<String, dynamic> toSupabasePayload() => {
        'id': id,
        'lecture_id': lectureId,
        'teacher_id': teacherId,
        'device_id': deviceId,
        'session_date': sessionDate,
        'started_at': startedAt.toUtc().toIso8601String(),
        'ended_at': endedAt?.toUtc().toIso8601String(),
        'state': endedAt != null
            ? 'completed'
            : isLockedPassMode
                ? 'locked_pass_mode'
                : 'active',
        'enrolled_snapshot_count': enrolledCount,
      };
}

class AttendanceRecord {
  final String id;
  final String sessionId;
  final String lectureId;
  final String studentId;
  final AttendanceStatus status;
  final DateTime? checkedInAt;
  final bool biometricVerified;
  final String? biometricMethod;
  final String? identityMethod;
  final double? matchScore;
  final String? overrideReason;
  final String? overrideBy;
  final SyncStatus syncStatus;
  final DateTime deviceRecordedAt;
  final int rowVersion;
  final int attemptCount;

  const AttendanceRecord({
    required this.id,
    required this.sessionId,
    required this.lectureId,
    required this.studentId,
    required this.status,
    this.checkedInAt,
    this.biometricVerified = false,
    this.biometricMethod,
    this.identityMethod,
    this.matchScore,
    this.overrideReason,
    this.overrideBy,
    this.syncStatus = SyncStatus.pending,
    required this.deviceRecordedAt,
    this.rowVersion = 1,
    this.attemptCount = 0,
  });

  bool get isLocked =>
      biometricVerified &&
      (status == AttendanceStatus.present || status == AttendanceStatus.late);

  AttendanceRecord copyWith({
    AttendanceStatus? status,
    DateTime? checkedInAt,
    bool? biometricVerified,
    String? biometricMethod,
    String? identityMethod,
    double? matchScore,
    String? overrideReason,
    String? overrideBy,
    SyncStatus? syncStatus,
    DateTime? deviceRecordedAt,
    int? rowVersion,
    int? attemptCount,
  }) =>
      AttendanceRecord(
        id: id,
        sessionId: sessionId,
        lectureId: lectureId,
        studentId: studentId,
        status: status ?? this.status,
        checkedInAt: checkedInAt ?? this.checkedInAt,
        biometricVerified: biometricVerified ?? this.biometricVerified,
        biometricMethod: biometricMethod ?? this.biometricMethod,
        identityMethod: identityMethod ?? this.identityMethod,
        matchScore: matchScore ?? this.matchScore,
        overrideReason: overrideReason ?? this.overrideReason,
        overrideBy: overrideBy ?? this.overrideBy,
        syncStatus: syncStatus ?? this.syncStatus,
        deviceRecordedAt: deviceRecordedAt ?? this.deviceRecordedAt,
        rowVersion: rowVersion ?? this.rowVersion,
        attemptCount: attemptCount ?? this.attemptCount,
      );

  factory AttendanceRecord.fromMap(Map<String, dynamic> map) {
    final biometricVerified =
        map['biometric_verified'] == true || map['biometric_verified'] == 1;
    return AttendanceRecord(
      id: map['id'] as String,
      sessionId: map['session_id'] as String,
      lectureId: map['lecture_id'] as String,
      studentId: map['student_id'] as String,
      status: AttendanceStatus.values.byName(map['status'] as String),
      checkedInAt: map['checked_in_at'] != null
          ? DateTime.parse(map['checked_in_at'] as String)
          : null,
      biometricVerified: biometricVerified,
      biometricMethod: map['biometric_method'] as String?,
      identityMethod: map['identity_method'] as String? ??
          (biometricVerified ? 'device_biometric' : null),
      matchScore: (map['match_score'] as num?)?.toDouble(),
      overrideReason: map['override_reason'] as String?,
      overrideBy: map['override_by'] as String?,
      syncStatus: SyncStatus.values.byName(map['sync_status'] as String),
      deviceRecordedAt: DateTime.parse(map['device_recorded_at'] as String),
      rowVersion: (map['row_version'] as int?) ?? 1,
      attemptCount: (map['attempt_count'] as int?) ?? 0,
    );
  }

  Map<String, dynamic> toSqliteMap() => {
        'id': id,
        'session_id': sessionId,
        'lecture_id': lectureId,
        'student_id': studentId,
        'status': status.name,
        'checked_in_at': checkedInAt?.toIso8601String(),
        'biometric_verified': biometricVerified ? 1 : 0,
        'biometric_method': biometricMethod,
        'identity_method': identityMethod,
        'match_score': matchScore,
        'override_reason': overrideReason,
        'override_by': overrideBy,
        'sync_status': syncStatus.name,
        'device_recorded_at': deviceRecordedAt.toIso8601String(),
        'row_version': rowVersion,
        'attempt_count': attemptCount,
      };

  Map<String, dynamic> toSupabasePayload() => {
        // Send the deterministic id (session id + student id) so a retried or
        // duplicated check-in maps onto the same cloud row instead of relying on
        // whichever id the database happened to assign first. The sync engine
        // upserts on this column.
        'id': id,
        'session_id': sessionId,
        'lecture_id': lectureId,
        'student_id': studentId,
        'status': status.name,
        // Supabase stores TIMESTAMPTZ columns. A local ISO string without an
        // offset is read in the server's timezone (UTC), which silently shifted
        // check-in evidence by the device's UTC offset. Send explicit UTC.
        'checked_in_at': checkedInAt?.toUtc().toIso8601String(),
        'biometric_verified': biometricVerified,
        'biometric_method': biometricMethod,
        'identity_method': identityMethod,
        'match_score': matchScore,
        'override_reason': overrideReason,
        'override_by': overrideBy,
        'device_recorded_at': deviceRecordedAt.toUtc().toIso8601String(),
      };
}

class FaceTemplate {
  final String id;
  final String studentId;
  final Uint8List encryptedEmbedding;
  final Uint8List encryptionNonce;
  final Uint8List encryptionMac;
  final String modelVersion;
  final double? qualityScore;
  final String? createdBy;
  final DateTime createdAt;
  final DateTime? revokedAt;

  const FaceTemplate({
    required this.id,
    required this.studentId,
    required this.encryptedEmbedding,
    required this.encryptionNonce,
    required this.encryptionMac,
    required this.modelVersion,
    this.qualityScore,
    this.createdBy,
    required this.createdAt,
    this.revokedAt,
  });

  factory FaceTemplate.fromMap(Map<String, Object?> map) => FaceTemplate(
        id: map['id'] as String,
        studentId: map['student_id'] as String,
        encryptedEmbedding:
            Uint8List.fromList(map['encrypted_embedding'] as List<int>),
        encryptionNonce:
            Uint8List.fromList(map['encryption_nonce'] as List<int>),
        encryptionMac: Uint8List.fromList(map['encryption_mac'] as List<int>),
        modelVersion: map['model_version'] as String,
        qualityScore: (map['quality_score'] as num?)?.toDouble(),
        createdBy: map['created_by'] as String?,
        createdAt: DateTime.parse(map['created_at'] as String),
        revokedAt: map['revoked_at'] == null
            ? null
            : DateTime.parse(map['revoked_at'] as String),
      );

  Map<String, Object?> toSqliteMap() => {
        'id': id,
        'student_id': studentId,
        'encrypted_embedding': encryptedEmbedding,
        'encryption_nonce': encryptionNonce,
        'encryption_mac': encryptionMac,
        'model_version': modelVersion,
        'quality_score': qualityScore,
        'created_by': createdBy,
        'created_at': createdAt.toIso8601String(),
        'revoked_at': revokedAt?.toIso8601String(),
      };
}

class StudentBiometricConsent {
  final String id;
  final String studentId;
  final String consentGivenBy;
  final String consentType;
  final DateTime consentedAt;
  final DateTime? withdrawnAt;

  const StudentBiometricConsent({
    required this.id,
    required this.studentId,
    required this.consentGivenBy,
    required this.consentType,
    required this.consentedAt,
    this.withdrawnAt,
  });

  factory StudentBiometricConsent.fromMap(Map<String, Object?> map) =>
      StudentBiometricConsent(
        id: map['id'] as String,
        studentId: map['student_id'] as String,
        consentGivenBy: map['consent_given_by'] as String,
        consentType: map['consent_type'] as String,
        consentedAt: DateTime.parse(map['consented_at'] as String),
        withdrawnAt: map['withdrawn_at'] == null
            ? null
            : DateTime.parse(map['withdrawn_at'] as String),
      );

  Map<String, Object?> toSqliteMap() => {
        'id': id,
        'student_id': studentId,
        'consent_given_by': consentGivenBy,
        'consent_type': consentType,
        'consented_at': consentedAt.toIso8601String(),
        'withdrawn_at': withdrawnAt?.toIso8601String(),
      };
}

class SchoolSettings {
  final bool excusedCountsAsAttended;

  /// Months after a student leaves before face templates are purged.
  final int faceTemplateRetentionMonths;

  const SchoolSettings({
    this.excusedCountsAsAttended = false,
    this.faceTemplateRetentionMonths = 12,
  });

  factory SchoolSettings.fromMap(Map<String, dynamic> map) => SchoolSettings(
        excusedCountsAsAttended: map['excused_counts_as_attended'] == true ||
            map['excused_counts_as_attended'] == 1,
        faceTemplateRetentionMonths:
            (map['face_template_retention_months'] as num?)?.toInt() ?? 12,
      );

  Map<String, Object> toSqliteMap() => {
        'id': 1,
        'excused_counts_as_attended': excusedCountsAsAttended ? 1 : 0,
        'face_template_retention_months': faceTemplateRetentionMonths,
      };

  Map<String, Object> toSupabasePayload() => {
        'excused_counts_as_attended': excusedCountsAsAttended,
        'face_template_retention_months': faceTemplateRetentionMonths,
      };
}
