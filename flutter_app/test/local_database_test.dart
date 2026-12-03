import 'dart:convert';
import 'dart:typed_data';

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lecture_guard/models/attendance_models.dart';
import 'package:lecture_guard/services/local_database_service.dart';
import 'package:lecture_guard/services/face_template_cache.dart';
import 'package:lecture_guard/services/face_template_encryption_service.dart';
import 'package:lecture_guard/services/face_verification_config.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(sqfliteFfiInit);

  test('the local database opens in WAL journal mode', () async {
    // WAL is not available for :memory: databases, so use a real file.
    final directory = await Directory.systemTemp.createTemp('lectureguard_wal');
    final service = LocalDatabaseService(
      factory: databaseFactoryFfi,
      databasePath: p.join(directory.path, 'lectureguard.db'),
    );
    addTearDown(() async {
      await service.close();
      await directory.delete(recursive: true);
    });

    final db = await service.database;
    final rows = await db.rawQuery('PRAGMA journal_mode;');
    expect(rows, hasLength(1));
    expect(
      (rows.single.values.single as String).toLowerCase(),
      'wal',
      reason: 'offline-first writes rely on WAL for concurrent reads',
    );

    final settings = await service.getSchoolSettings();
    expect(settings.excusedCountsAsAttended, isFalse);
  });

  test('cached lectures retain their academic term', () async {
    final service = LocalDatabaseService(
      factory: databaseFactoryFfi,
      databasePath: inMemoryDatabasePath,
    );
    addTearDown(service.close);

    const lecture = Lecture(
      id: 'lecture-1',
      courseCode: 'BIO-101',
      title: 'Biology',
      teacherId: 'teacher-1',
      teacherName: 'Teacher',
      roomNumber: 'A1',
      periodNumber: 2,
      academicTerm: '2026-T2',
    );
    await service.cacheLectures([lecture]);

    final cached = await service.getCachedLecture(lecture.id);
    expect(cached?.academicTerm, '2026-T2');
  });

  test(
      'v10 databases upgrade without treating device checks as face enrollment',
      () async {
    final directory =
        await Directory.systemTemp.createTemp('lectureguard_v10_upgrade');
    final databasePath = p.join(directory.path, 'lectureguard.db');
    final oldDatabase = await databaseFactoryFfi.openDatabase(
      databasePath,
      options: OpenDatabaseOptions(
        version: 10,
        onCreate: (db, version) async {
          await db.execute('''
            CREATE TABLE students (
              id TEXT PRIMARY KEY,
              student_code TEXT NOT NULL UNIQUE,
              first_name TEXT NOT NULL,
              last_name TEXT NOT NULL,
              grade_level INTEGER,
              homeroom TEXT,
              biometric_enrollment_captured_at TEXT,
              biometric_enrollment_method TEXT
            )
          ''');
          await db.execute('''
            CREATE TABLE school_settings (
              id INTEGER PRIMARY KEY CHECK (id = 1),
              excused_counts_as_attended INTEGER NOT NULL DEFAULT 0
            )
          ''');
          await db.insert('school_settings', {
            'id': 1,
            'excused_counts_as_attended': 0,
          });
          await db.insert('students', {
            'id': 'student-old',
            'student_code': 'OLD-1',
            'first_name': 'Old',
            'last_name': 'Student',
            'biometric_enrollment_captured_at': '2026-11-20T09:00:00',
            'biometric_enrollment_method': 'fingerprint',
          });
          await db.execute('''
            CREATE TABLE attendance_records (
              id TEXT PRIMARY KEY,
              session_id TEXT NOT NULL,
              lecture_id TEXT NOT NULL,
              student_id TEXT NOT NULL,
              status TEXT NOT NULL,
              checked_in_at TEXT,
              biometric_verified INTEGER NOT NULL DEFAULT 0,
              biometric_method TEXT,
              override_reason TEXT,
              override_by TEXT,
              sync_status TEXT NOT NULL DEFAULT 'pending',
              device_recorded_at TEXT NOT NULL,
              row_version INTEGER NOT NULL DEFAULT 1,
              attempt_count INTEGER NOT NULL DEFAULT 0,
              last_error TEXT,
              next_retry_at TEXT,
              UNIQUE(session_id, student_id)
            )
          ''');
          await db.insert('attendance_records', {
            'id': 'record-old',
            'session_id': 'session-old',
            'lecture_id': 'lecture-old',
            'student_id': 'student-old',
            'status': 'present',
            'biometric_verified': 1,
            'biometric_method': 'fingerprint',
            'device_recorded_at': '2026-11-20T09:00:00',
          });
        },
      ),
    );
    await oldDatabase.close();

    final keyStorage = _MemoryFaceTemplateKeyStorage();
    final service = LocalDatabaseService(
      factory: databaseFactoryFfi,
      databasePath: databasePath,
      faceTemplateEncryption: FaceTemplateEncryptionService(
        keyStorage: keyStorage,
      ),
    );
    addTearDown(() async {
      await service.close();
      await directory.delete(recursive: true);
    });

    final db = await service.database;
    expect(await db.getVersion(), 15);
    final studentColumns = await db.rawQuery('PRAGMA table_info(students);');
    final studentColumnNames =
        studentColumns.map((column) => column['name']).toList();
    expect(studentColumnNames, contains('face_enrolled_at'));
    expect(studentColumnNames, isNot(contains('biometric_enrollment_method')));
    final student = (await db.query('students')).single;
    expect(student['id'], 'student-old');
    expect(student['face_enrolled_at'], isNull);

    final recordColumns =
        await db.rawQuery('PRAGMA table_info(attendance_records);');
    final recordColumnNames =
        recordColumns.map((column) => column['name']).toList();
    expect(recordColumnNames, containsAll(['identity_method', 'match_score']));
    final record = (await db.query('attendance_records')).single;
    expect(record['id'], 'record-old');
    expect(record['identity_method'], isNull);

    final templateColumns =
        await db.rawQuery('PRAGMA table_info(face_templates);');
    final templateColumnNames =
        templateColumns.map((column) => column['name']).toList();
    expect(
      templateColumnNames,
      containsAll([
        'encrypted_embedding',
        'encryption_nonce',
        'encryption_mac',
      ]),
    );
    expect(templateColumnNames, isNot(contains('embedding')));
    final consentTables = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type = 'table' "
      "AND name = 'student_biometric_consents';",
    );
    expect(consentTables, hasLength(1));
    final passModeTables = await db.rawQuery(
      "SELECT name FROM sqlite_master WHERE type = 'table' "
      "AND name = 'pass_mode_settings';",
    );
    expect(passModeTables, hasLength(1));
    final passModeSettings = await service.getPassModeSettings();
    expect(passModeSettings.identityMode, IdentityMode.teacherAttested);
    expect(passModeSettings.quickScanEnabled, isFalse);
    expect(passModeSettings.teacherDeviceCheckOnExit, isFalse);
  });

  test('identity mode is persisted locally and defaults to teacher attested',
      () async {
    final service = LocalDatabaseService(
      factory: databaseFactoryFfi,
      databasePath: inMemoryDatabasePath,
    );
    addTearDown(service.close);

    expect(
      (await service.getPassModeSettings()).identityMode,
      IdentityMode.teacherAttested,
    );

    await service.savePassModeSettings(
      const PassModeSettings(identityMode: IdentityMode.faceRequired),
    );

    expect(
      (await service.getPassModeSettings()).identityMode,
      IdentityMode.faceRequired,
    );
  });

  test('face embeddings are AES-GCM encrypted before SQLite persistence',
      () async {
    final keyStorage = _MemoryFaceTemplateKeyStorage();
    final service = LocalDatabaseService(
      factory: databaseFactoryFfi,
      databasePath: inMemoryDatabasePath,
      faceTemplateEncryption: FaceTemplateEncryptionService(
        keyStorage: keyStorage,
      ),
    );
    addTearDown(service.close);
    final db = await service.database;
    await db.insert('students', {
      'id': 'student-face',
      'student_code': 'FACE-1',
      'first_name': 'Face',
      'last_name': 'Student',
    });
    final embedding = List<int>.generate(128, (index) => index % 256);

    await service.saveFaceTemplate(
      id: 'template-face',
      studentId: 'student-face',
      embedding: embedding,
      modelVersion: 'face-model-v1',
      createdBy: 'teacher-1',
      qualityScore: 0.9,
    );

    final row = (await db.query('face_templates')).single;
    final ciphertext = row['encrypted_embedding'] as List<int>;
    expect(ciphertext, isNot(orderedEquals(embedding)));
    expect((row['encryption_nonce'] as List<int>), hasLength(12));
    expect((row['encryption_mac'] as List<int>), hasLength(16));
    expect(keyStorage.value, isNotNull);
    expect(await service.getFaceTemplateEmbedding('template-face'), embedding);
  });

  test(
      'offline face data follows a student when cloud enrollment canonicalizes id',
      () async {
    final service = LocalDatabaseService(
      factory: databaseFactoryFfi,
      databasePath: inMemoryDatabasePath,
      faceTemplateEncryption: FaceTemplateEncryptionService(
        keyStorage: _MemoryFaceTemplateKeyStorage(),
      ),
    );
    addTearDown(service.close);
    final pendingStudent = Student(
      id: 'pending-student-id',
      studentCode: 'FACE-2',
      firstName: 'Offline',
      lastName: 'Student',
    );
    await service.savePendingTeacherEnrollment(
      lectureId: 'lecture-face',
      teacherId: 'teacher-face',
      student: pendingStudent,
    );
    await service.saveBiometricConsent(
      StudentBiometricConsent(
        id: 'consent-face',
        studentId: pendingStudent.id,
        consentGivenBy: 'Offline Student',
        consentType: 'self',
        consentedAt: DateTime.utc(2026, 11, 30),
      ),
    );
    await service.saveFaceTemplate(
      id: 'template-offline-face',
      studentId: pendingStudent.id,
      embedding: List<int>.filled(128, 7),
      modelVersion: 'face-model-v1',
      createdBy: 'teacher-face',
    );

    await service.acknowledgeTeacherEnrollment(
      lectureId: 'lecture-face',
      pendingStudentId: pendingStudent.id,
      canonicalStudent: const Student(
        id: 'canonical-student-id',
        studentCode: 'FACE-2',
        firstName: 'Offline',
        lastName: 'Student',
      ),
    );

    final templates = await (await service.database).query('face_templates');
    final consents =
        await (await service.database).query('student_biometric_consents');
    final queued = await service.getPendingFaceIdentitySync();
    expect(templates.single['student_id'], 'canonical-student-id');
    expect(consents.single['student_id'], 'canonical-student-id');
    expect(
      queued.every(
          (operation) => operation['student_id'] == 'canonical-student-id'),
      isTrue,
    );
    expect(
      (await service.getAlphabeticalRoster('lecture-face')).single.id,
      'canonical-student-id',
    );
  });

  test(
      're-enrollment syncs the old-template revocation before the new template',
      () async {
    final service = LocalDatabaseService(
      factory: databaseFactoryFfi,
      databasePath: inMemoryDatabasePath,
      faceTemplateEncryption: FaceTemplateEncryptionService(
        keyStorage: _MemoryFaceTemplateKeyStorage(),
      ),
    );
    addTearDown(service.close);
    final db = await service.database;
    await db.insert('students', {
      'id': 'student-reenroll',
      'student_code': 'FACE-3',
      'first_name': 'Re',
      'last_name': 'Enroll',
    });
    await service.saveFaceTemplate(
      id: 'template-old',
      studentId: 'student-reenroll',
      embedding: List<int>.filled(128, 1),
      modelVersion: 'face-model-v1',
      createdBy: 'teacher-face',
    );
    final initialOperations = await service.getPendingFaceIdentitySync();
    for (final operation in initialOperations) {
      await service.acknowledgeFaceIdentitySync(operation['id'] as String);
    }

    await service.saveFaceTemplate(
      id: 'template-new',
      studentId: 'student-reenroll',
      embedding: List<int>.filled(128, 2),
      modelVersion: 'face-model-v1',
      createdBy: 'teacher-face',
    );

    final operations = await service.getPendingFaceIdentitySync();
    expect(
      operations.map((operation) => operation['operation']),
      ['revoke', 'template'],
    );
  });

  test('re-enrollment drops an unsynced old template upload', () async {
    final service = LocalDatabaseService(
      factory: databaseFactoryFfi,
      databasePath: inMemoryDatabasePath,
      faceTemplateEncryption: FaceTemplateEncryptionService(
        keyStorage: _MemoryFaceTemplateKeyStorage(),
      ),
    );
    addTearDown(service.close);
    final db = await service.database;
    await db.insert('students', {
      'id': 'student-reenroll-pending',
      'student_code': 'FACE-4',
      'first_name': 'Re',
      'last_name': 'Pending',
    });
    await service.saveFaceTemplate(
      id: 'template-old-pending',
      studentId: 'student-reenroll-pending',
      embedding: List<int>.filled(128, 1),
      modelVersion: faceEmbeddingModelVersion,
      createdBy: 'teacher-face',
    );
    expect(
      (await service.getPendingFaceIdentitySync())
          .map((operation) => operation['template_id']),
      contains('template-old-pending'),
    );

    await service.saveFaceTemplate(
      id: 'template-new-pending',
      studentId: 'student-reenroll-pending',
      embedding: List<int>.filled(128, 2),
      modelVersion: faceEmbeddingModelVersion,
      createdBy: 'teacher-face',
    );

    final operations = await service.getPendingFaceIdentitySync();
    expect(
      operations
          .where((operation) => operation['operation'] == 'template')
          .map((operation) => operation['template_id']),
      ['template-new-pending'],
    );
    expect(
      operations.map((operation) => operation['operation']),
      containsAll(['revoke', 'template']),
    );
  });

  test('bulk face template loading decrypts current templates only', () async {
    final service = LocalDatabaseService(
      factory: databaseFactoryFfi,
      databasePath: inMemoryDatabasePath,
      faceTemplateEncryption: FaceTemplateEncryptionService(
        keyStorage: _MemoryFaceTemplateKeyStorage(),
      ),
    );
    addTearDown(service.close);
    final db = await service.database;
    const studentIds = ['student-a', 'student-b', 'student-c', 'student-old'];
    for (final studentId in studentIds) {
      await db.insert('students', {
        'id': studentId,
        'student_code': studentId.toUpperCase(),
        'first_name': 'Face',
        'last_name': studentId,
      });
    }
    final embeddingA = List<double>.generate(
      128,
      (index) => index == 0 ? 1 : 0,
    );
    final embeddingB = List<double>.generate(
      128,
      (index) => index == 1 ? 1 : 0,
    );
    await service.saveFaceTemplate(
      id: 'template-a',
      studentId: 'student-a',
      embedding: encodeFaceEmbedding(embeddingA),
      modelVersion: faceEmbeddingModelVersion,
      createdBy: 'teacher-1',
    );
    await service.saveFaceTemplate(
      id: 'template-b',
      studentId: 'student-b',
      embedding: encodeFaceEmbedding(embeddingB),
      modelVersion: faceEmbeddingModelVersion,
      createdBy: 'teacher-1',
    );
    await service.saveFaceTemplate(
      id: 'template-old-model',
      studentId: 'student-old',
      embedding: encodeFaceEmbedding(embeddingA),
      modelVersion: 'previous-model',
      createdBy: 'teacher-1',
    );
    await db.insert('face_templates', {
      'id': 'template-corrupt',
      'student_id': 'student-c',
      'encrypted_embedding': Uint8List.fromList([1, 2, 3]),
      'encryption_nonce': Uint8List(12),
      'encryption_mac': Uint8List(16),
      'model_version': faceEmbeddingModelVersion,
      'created_by': 'teacher-1',
      'created_at': DateTime.now().toUtc().toIso8601String(),
    });

    final result =
        await service.getFaceTemplateEmbeddingsForStudents(studentIds);

    expect(result.templates, hasLength(2));
    expect(result.unreadableCount, 1);
    expect(
      result.templates.map((template) => template.studentId),
      containsAll(['student-a', 'student-b']),
    );
    final templateA = result.templates
        .singleWhere((template) => template.studentId == 'student-a');
    expect(templateA.modelVersion, faceEmbeddingModelVersion);
    expect(templateA.embedding, embeddingA);
  });

  test('adopting the school key re-encrypts local templates', () async {
    final keyStorage = _MemoryFaceTemplateKeyStorage();
    final service = LocalDatabaseService(
      factory: databaseFactoryFfi,
      databasePath: inMemoryDatabasePath,
      faceTemplateEncryption: FaceTemplateEncryptionService(
        keyStorage: keyStorage,
      ),
    );
    addTearDown(service.close);
    final db = await service.database;
    await db.insert('students', {
      'id': 'student-key',
      'student_code': 'KEY-1',
      'first_name': 'Key',
      'last_name': 'Student',
    });
    final embedding = List<int>.generate(128, (index) => index);
    await service.saveFaceTemplate(
      id: 'template-key',
      studentId: 'student-key',
      embedding: embedding,
      modelVersion: faceEmbeddingModelVersion,
      createdBy: 'teacher-1',
    );
    final deviceKey = await service.getFaceTemplateKey();
    final canonicalKey = base64UrlEncode(
      List<int>.generate(32, (index) => 255 - index),
    );

    await service.adoptFaceTemplateKey(canonicalKey);

    expect(await service.getFaceTemplateKey(), canonicalKey);
    expect(await service.getFaceTemplateKey(), isNot(deviceKey));
    expect(await service.getFaceTemplateEmbedding('template-key'), embedding);
    final row = (await db.query('face_templates')).single;
    expect(row['encryption_mac'] as List<int>, hasLength(16));
  });

  test('a rotated school key requires re-enrolment instead of re-encryption',
      () async {
    final keyStorage = _MemoryFaceTemplateKeyStorage();
    final service = LocalDatabaseService(
      factory: databaseFactoryFfi,
      databasePath: inMemoryDatabasePath,
      faceTemplateEncryption: FaceTemplateEncryptionService(
        keyStorage: keyStorage,
      ),
    );
    addTearDown(service.close);
    final db = await service.database;
    await db.insert('students', {
      'id': 'student-rotate',
      'student_code': 'ROTATE-1',
      'first_name': 'Rotate',
      'last_name': 'Student',
      'face_enrolled_at': DateTime.utc(2026, 12, 1).toIso8601String(),
    });
    await service.saveFaceTemplate(
      id: 'template-rotate',
      studentId: 'student-rotate',
      embedding: List<int>.generate(128, (index) => index),
      modelVersion: faceEmbeddingModelVersion,
      createdBy: 'teacher-1',
    );
    final oldKey = await service.getFaceTemplateKey();
    final rotatedKey = base64UrlEncode(
      List<int>.generate(32, (index) => 200 - index),
    );
    expect(
      (await service.getPendingFaceIdentitySync())
          .map((operation) => operation['operation']),
      contains('template'),
    );

    final result =
        await service.handleSchoolFaceTemplateKeyRotation(rotatedKey);

    expect(result.removedTemplateCount, 1);
    expect(result.affectedStudentCount, 1);
    expect(result.needsReEnrolment, isTrue);
    expect(await service.getFaceTemplateKey(), rotatedKey);
    expect(await service.getFaceTemplateKey(), isNot(oldKey));
    expect(await db.query('face_templates'), isEmpty);
    expect(
      (await service.getPendingFaceIdentitySync())
          .map((operation) => operation['operation']),
      isNot(contains('template')),
    );
    final student = (await db.query('students')).single;
    expect(student['face_enrolled_at'], isNull);
  });

  test(
      'downloaded templates are not queued for upload and local purge removes them',
      () async {
    final keyStorage = _MemoryFaceTemplateKeyStorage();
    final service = LocalDatabaseService(
      factory: databaseFactoryFfi,
      databasePath: inMemoryDatabasePath,
      faceTemplateEncryption: FaceTemplateEncryptionService(
        keyStorage: keyStorage,
      ),
    );
    addTearDown(service.close);
    final db = await service.database;
    await db.insert('students', {
      'id': 'student-download',
      'student_code': 'DOWNLOAD-1',
      'first_name': 'Cloud',
      'last_name': 'Student',
      'face_enrolled_at': DateTime.utc(2026, 12, 1).toIso8601String(),
    });
    final embedding = List<int>.filled(128, 42);
    final encrypted = await FaceTemplateEncryptionService(
      keyStorage: keyStorage,
    ).encrypt(embedding);

    await service.saveDownloadedFaceTemplate(
      FaceTemplate(
        id: 'template-downloaded',
        studentId: 'student-download',
        encryptedEmbedding: encrypted.ciphertext,
        encryptionNonce: encrypted.nonce,
        encryptionMac: encrypted.mac,
        modelVersion: faceEmbeddingModelVersion,
        createdBy: 'teacher-1',
        createdAt: DateTime.utc(2026, 12, 1),
      ),
    );

    expect(await service.getPendingFaceIdentitySync(), isEmpty);
    expect(
      await service.getFaceTemplateEmbedding('template-downloaded'),
      embedding,
    );

    expect(await service.purgeFaceDataLocally('student-download'), 1);
    expect(await db.query('face_templates'), isEmpty);
    expect(await service.getPendingFaceIdentitySync(), isEmpty);
    final student = (await db.query('students')).single;
    expect(student['face_enrolled_at'], isNull);
  });

  test('consent withdrawal removes a queued template upload', () async {
    final service = LocalDatabaseService(
      factory: databaseFactoryFfi,
      databasePath: inMemoryDatabasePath,
      faceTemplateEncryption: FaceTemplateEncryptionService(
        keyStorage: _MemoryFaceTemplateKeyStorage(),
      ),
    );
    addTearDown(service.close);
    final db = await service.database;
    await db.insert('students', {
      'id': 'student-withdraw',
      'student_code': 'WITHDRAW-1',
      'first_name': 'With',
      'last_name': 'Draw',
    });
    await service.saveBiometricConsent(
      StudentBiometricConsent(
        id: 'consent-withdraw',
        studentId: 'student-withdraw',
        consentGivenBy: 'Guardian',
        consentType: 'guardian',
        consentedAt: DateTime.utc(2026, 12, 1),
      ),
    );
    await service.saveFaceTemplate(
      id: 'template-withdraw',
      studentId: 'student-withdraw',
      embedding: List<int>.filled(128, 9),
      modelVersion: faceEmbeddingModelVersion,
      createdBy: 'teacher-1',
    );

    await service.deleteStudentFaceData('student-withdraw');

    final operations = await service.getPendingFaceIdentitySync();
    expect(
        operations.map((row) => row['operation']), isNot(contains('template')));
    expect(operations.map((row) => row['operation']), contains('revoke'));
    final consent =
        (await service.getBiometricConsents('student-withdraw')).single;
    expect(consent.withdrawnAt, isNotNull);
    expect(await db.query('face_templates'), isEmpty);
  });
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
