import 'package:flutter_test/flutter_test.dart';
import 'package:lecture_guard/models/attendance_models.dart';
import 'package:lecture_guard/providers/lecture_guard_providers.dart';
import 'package:lecture_guard/services/biometric_service.dart';
import 'package:lecture_guard/services/face_template_cache.dart';
import 'package:lecture_guard/services/face_template_encryption_service.dart';
import 'package:lecture_guard/services/face_verification_config.dart';
import 'package:lecture_guard/services/local_database_service.dart';
import 'package:lecture_guard/services/sync_engine_service.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  setUpAll(sqfliteFfiInit);

  test('teacher-attested is the default and records manual evidence', () async {
    final fixture = _IdentityFixture();
    addTearDown(fixture.dispose);
    await fixture.setUp(modelInstalled: true, enrollFaceForFirst: true);

    expect(fixture.notifier.state.identityMode, IdentityMode.teacherAttested);
    for (final student in fixture.students) {
      expect(
        fixture.notifier.identityCheckInPathFor(student),
        IdentityCheckInPath.teacherAttestation,
      );
    }

    final status = await fixture.notifier.teacherAttestStudent(
      student: fixture.students.first,
      reason: 'Lecturer confirmed student identity in Pass Mode.',
    );
    final record =
        fixture.notifier.state.recordsByStudentId[fixture.students.first.id];

    expect(status, isIn([AttendanceStatus.present, AttendanceStatus.late]));
    expect(record?.identityMethod, 'manual');
    expect(record?.biometricVerified, isFalse);
    expect(record?.biometricMethod, 'manual_override');
    expect(record?.overrideBy, _IdentityFixture.teacherId);
    expect(record?.overrideReason,
        'Lecturer confirmed student identity in Pass Mode.');
  });

  test('face-preferred uses a template when present and falls back per student',
      () async {
    final fixture = _IdentityFixture();
    addTearDown(fixture.dispose);
    await fixture.setUp(
      modelInstalled: true,
      storedMode: IdentityMode.facePreferred,
      enrollFaceForFirst: true,
    );
    final withTemplate = fixture.students.first;
    final withoutTemplate = fixture.students.last;

    expect(
      fixture.notifier.identityCheckInPathFor(withTemplate),
      IdentityCheckInPath.faceVerification,
    );
    expect(
      fixture.notifier.identityCheckInPathFor(withoutTemplate),
      IdentityCheckInPath.teacherAttestation,
    );

    await fixture.notifier.teacherAttestStudent(
      student: withoutTemplate,
      reason: 'No face template; lecturer confirmed identity in Pass Mode.',
    );
    expect(
      fixture.notifier.state.recordsByStudentId[withoutTemplate.id]
          ?.identityMethod,
      'manual',
    );
  });

  test('face-required uses the face path and preserves the PIN override',
      () async {
    final fixture = _IdentityFixture();
    addTearDown(fixture.dispose);
    await fixture.setUp(
      modelInstalled: true,
      storedMode: IdentityMode.faceRequired,
      enrollFaceForFirst: true,
    );

    for (final student in fixture.students) {
      expect(
        fixture.notifier.identityCheckInPathFor(student),
        IdentityCheckInPath.faceVerification,
      );
    }

    await expectLater(
      fixture.notifier.teacherOverrideStatus(
        student: fixture.students.first,
        status: AttendanceStatus.present,
      ),
      throwsArgumentError,
    );

    await fixture.notifier.teacherOverrideStatus(
      student: fixture.students.first,
      status: AttendanceStatus.present,
      identityMethod: 'teacher_pin_override',
      reason: 'Face verification exception approved.',
    );
    final record =
        fixture.notifier.state.recordsByStudentId[fixture.students.first.id];
    expect(record?.identityMethod, 'teacher_pin_override');
    expect(record?.overrideBy, _IdentityFixture.teacherId);
    expect(record?.overrideReason, 'Face verification exception approved.');
  });

  test('missing face model disables face paths and falls back safely',
      () async {
    final preferred = _IdentityFixture();
    addTearDown(preferred.dispose);
    await preferred.setUp(
      modelInstalled: false,
      storedMode: IdentityMode.facePreferred,
    );
    for (final student in preferred.students) {
      expect(
        preferred.notifier.identityCheckInPathFor(student),
        IdentityCheckInPath.teacherAttestation,
      );
    }

    final required = _IdentityFixture();
    addTearDown(required.dispose);
    await required.setUp(
      modelInstalled: false,
      storedMode: IdentityMode.faceRequired,
    );
    for (final student in required.students) {
      expect(
        required.notifier.identityCheckInPathFor(student),
        IdentityCheckInPath.lecturerPinOverride,
      );
    }
  });

  test('identity mode changes persist and face modes need the model', () async {
    final fixture = _IdentityFixture();
    addTearDown(fixture.dispose);
    await fixture.setUp(modelInstalled: true);

    await fixture.notifier.setIdentityMode(IdentityMode.facePreferred);
    expect(fixture.notifier.state.identityMode, IdentityMode.facePreferred);
    expect(
      (await fixture.database.getPassModeSettings()).identityMode,
      IdentityMode.facePreferred,
    );

    final noModel = _IdentityFixture();
    addTearDown(noModel.dispose);
    await noModel.setUp(modelInstalled: false);
    await expectLater(
      noModel.notifier.setIdentityMode(IdentityMode.facePreferred),
      throwsStateError,
    );
    expect(
      (await noModel.database.getPassModeSettings()).identityMode,
      IdentityMode.teacherAttested,
    );
  });
}

class _IdentityFixture {
  static const teacherId = 'teacher-1';
  static const lecture = Lecture(
    id: 'lecture-identity',
    courseCode: 'BIO-101',
    title: 'Biology',
    teacherId: teacherId,
    teacherName: 'Teacher One',
    roomNumber: 'A1',
    periodNumber: 1,
    academicTerm: '2026-T1',
    lateGraceMinutes: 10,
  );

  final List<Student> students = const [
    Student(
      id: 'student-face',
      studentCode: 'STU-1',
      firstName: 'Amina',
      lastName: 'Bello',
    ),
    Student(
      id: 'student-no-face',
      studentCode: 'STU-2',
      firstName: 'Chidi',
      lastName: 'Okafor',
    ),
  ];

  late LocalDatabaseService database;
  late _OfflineSyncEngine sync;
  late LectureSessionNotifier notifier;

  Future<void> setUp({
    required bool modelInstalled,
    IdentityMode storedMode = IdentityMode.teacherAttested,
    bool enrollFaceForFirst = false,
  }) async {
    database = LocalDatabaseService(
      factory: databaseFactoryFfi,
      databasePath: inMemoryDatabasePath,
      faceTemplateEncryption: FaceTemplateEncryptionService(
        keyStorage: _MemoryFaceTemplateKeyStorage(),
      ),
    );
    await database.database;
    await database.cacheLectureRoster(lecture, students);
    await database.savePassModeSettings(
      PassModeSettings(identityMode: storedMode),
    );
    sync = _OfflineSyncEngine(database);
    notifier = LectureSessionNotifier(
      database,
      BiometricService(),
      sync,
      currentUserId: () => teacherId,
      faceModelInstalled: () async => modelInstalled,
    );
    await notifier.initialization;
    await notifier.selectLecture(lecture, students);
    await notifier.startPassModeSession(lecture: lecture, students: students);
    if (enrollFaceForFirst) {
      // Save after the roster cache so the template is not affected by roster
      // replacement, then reload the in-session cache.
      await database.saveFaceTemplate(
        id: 'template-1',
        studentId: students.first.id,
        embedding: encodeFaceEmbedding(
          List<double>.generate(128, (index) => index == 0 ? 1.0 : 0.0),
        ),
        modelVersion: faceEmbeddingModelVersion,
        createdBy: teacherId,
      );
      await notifier.refreshFaceTemplates();
    }
  }

  Future<void> dispose() async {
    notifier.dispose();
    sync.dispose();
    await database.close();
  }
}

class _MemoryFaceTemplateKeyStorage implements FaceTemplateKeyStorage {
  String? value;

  @override
  Future<String?> readKey() async => value;

  @override
  Future<void> writeKey(String value) async {
    this.value = value;
  }
}

class _OfflineSyncEngine extends SyncEngineService {
  _OfflineSyncEngine(LocalDatabaseService database)
      : super(
          database,
          SupabaseClient(
            'https://lectureguard.test',
            'test-key',
            authOptions: const AuthClientOptions(autoRefreshToken: false),
          ),
        );

  @override
  Future<NetworkTransport> currentTransport() async => NetworkTransport.offline;

  @override
  void startAutoSyncListener({
    void Function(NetworkTransport transport)? onConnectivityChanged,
    void Function(SyncProgress progress)? onBatchProgress,
    void Function(SyncResult result)? onSyncComplete,
  }) {}

  @override
  void scheduleDebouncedSync({
    Duration delay = const Duration(seconds: 2),
  }) {}
}
