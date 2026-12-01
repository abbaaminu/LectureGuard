import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:lecture_guard/models/attendance_models.dart';
import 'package:lecture_guard/providers/lecture_guard_providers.dart';
import 'package:lecture_guard/screens/student_face_verification_screen.dart';
import 'package:lecture_guard/screens/student_pass_mode_screen.dart';
import 'package:lecture_guard/services/biometric_service.dart';
import 'package:lecture_guard/services/face_enrollment_service.dart';
import 'package:lecture_guard/services/face_liveness_service.dart';
import 'package:lecture_guard/services/face_template_cache.dart';
import 'package:lecture_guard/services/face_template_encryption_service.dart';
import 'package:lecture_guard/services/face_verification_service.dart';
import 'package:lecture_guard/services/local_database_service.dart';
import 'package:lecture_guard/services/pass_mode_lock_service.dart';
import 'package:lecture_guard/services/sync_engine_service.dart';

void main() {
  late LocalDatabaseService database;
  late _OfflineSyncEngine sync;
  late LectureSessionNotifier notifier;

  setUpAll(sqfliteFfiInit);

  setUp(() async {
    database = LocalDatabaseService(
      factory: databaseFactoryFfi,
      databasePath: inMemoryDatabasePath,
      faceTemplateEncryption: FaceTemplateEncryptionService(
        keyStorage: _MemoryFaceTemplateKeyStorage(),
      ),
    );
    await database.database;
    sync = _OfflineSyncEngine(database);
    notifier = LectureSessionNotifier(
      database,
      BiometricService(),
      sync,
      currentUserId: () => 'teacher-1',
    );
    await notifier.initialization;

    const lecture = Lecture(
      id: 'lecture-300',
      courseCode: 'BIO-300',
      title: 'Biology',
      teacherId: 'teacher-1',
      teacherName: 'Teacher',
      roomNumber: 'A1',
      periodNumber: 1,
      academicTerm: '2026-T1',
    );
    final students = List.generate(
      300,
      (index) => Student(
        id: 'student-${index.toString().padLeft(3, '0')}',
        studentCode: 'STU-${index.toString().padLeft(3, '0')}',
        firstName: 'Learner ${index.toString().padLeft(3, '0')}',
        lastName: index == 0
            ? 'Álvarez000'
            : 'Student${index.toString().padLeft(3, '0')}',
        gradeLevel: 10,
        homeroom: '10A',
      ),
    );
    await database.cacheLectureRoster(lecture, students);
    await notifier.selectLecture(lecture, students);
    await notifier.startPassModeSession(
      lecture: lecture,
      students: students,
    );
    // Pass Mode is active for every rendered roster; the lock service is
    // injected per test so no platform channel is touched.
    await notifier.lockPassMode();
    await database.saveFaceTemplate(
      id: 'template-widget-check-in',
      studentId: students.first.id,
      embedding: encodeFaceEmbedding(
        List<double>.generate(128, (index) => index == 0 ? 1.0 : 0.0),
      ),
      modelVersion: faceEmbeddingModelVersion,
      createdBy: lecture.teacherId,
    );
    await notifier.refreshFaceTemplates();
  });

  tearDown(() async {
    sync.dispose();
    await database.close();
  });

  testWidgets('renders and searches a 300-student virtualized roster',
      (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          lectureSessionProvider.overrideWith((ref) => notifier),
        ],
        child: const MaterialApp(home: StudentPassModeScreen()),
      ),
    );
    await tester.pumpAndSettle();

    expect(
        find.text('Checked In: 0/300 · Offline (SQLite WAL)'), findsOneWidget);
    expect(find.text('Álvarez000, Learner 000'), findsOneWidget);

    expect(find.byKey(const Key('pass-mode-roster-list')), findsOneWidget);
    expect(find.text('Student299, Learner 299'), findsNothing);

    await tester.enterText(find.byType(TextField), 'á');
    await tester.pumpAndSettle();
    expect(find.text('Álvarez000, Learner 000'), findsOneWidget);
    expect(find.text('Student299, Learner 299'), findsNothing);
  });

  testWidgets('teacher-attested tap confirms with the lecturer, not the camera',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(800, 1400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final student = notifier.state.roster.first;

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          lectureSessionProvider.overrideWith((ref) => notifier),
        ],
        child: const MaterialApp(home: StudentPassModeScreen()),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.text('Identity: Teacher attested', skipOffstage: false),
      findsOneWidget,
    );
    expect(find.byKey(const Key('pass-mode-quick-scan')), findsNothing);

    await tester.tap(find.text('Álvarez000, Learner 000'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.byKey(const Key('pass-mode-attest-dialog')), findsOneWidget);
    expect(
      find.textContaining('No face data or camera is used.'),
      findsOneWidget,
    );
    expect(find.byType(StudentFaceVerificationScreen), findsNothing);

    await tester.tap(find.byKey(const Key('pass-mode-attest-confirm')));
    await tester.pump();
    for (var attempt = 0; attempt < 20; attempt++) {
      if (notifier.state.recordsByStudentId[student.id] != null) break;
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      });
      await tester.pump();
    }

    final record = notifier.state.recordsByStudentId[student.id];
    expect(record?.identityMethod, 'manual');
    expect(record?.biometricVerified, isFalse);
    expect(record?.overrideBy, 'teacher-1');
    expect(record?.overrideReason, isNotEmpty);

    // Let the debounced post-attestation sync timer fire before teardown.
    await tester.pump(const Duration(seconds: 5));
  });

  testWidgets('keeps a persistent banner when the device will not lock',
      (tester) async {
    final lock = _StubLockService(PassModeLockState.failed);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          lectureSessionProvider.overrideWith((ref) => notifier),
        ],
        child: MaterialApp(home: StudentPassModeScreen(lockService: lock)),
      ),
    );
    await tester.pumpAndSettle();

    expect(lock.startCalls, 1);
    expect(find.byKey(const Key('pass-mode-lock-warning')), findsOneWidget);
    expect(find.byType(SnackBar), findsNothing);

    // A snackbar would have vanished long before this point; the banner stays.
    await tester.pump(const Duration(seconds: 30));
    expect(find.byKey(const Key('pass-mode-lock-warning')), findsOneWidget);
    expect(
      find.textContaining('could not lock this device'),
      findsOneWidget,
    );
  });

  testWidgets('shows no banner when the device is a locked kiosk',
      (tester) async {
    final lock = _StubLockService(PassModeLockState.locked);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          lectureSessionProvider.overrideWith((ref) => notifier),
        ],
        child: MaterialApp(home: StudentPassModeScreen(lockService: lock)),
      ),
    );
    await tester.pumpAndSettle();

    expect(lock.startCalls, 1);
    expect(find.byKey(const Key('pass-mode-lock-warning')), findsNothing);
  });

  testWidgets('face verification waits for liveness before checking in',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(800, 1400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final student = notifier.state.roster.first;
    final embedding = List<double>.generate(
      128,
      (index) => index == 0 ? 1.0 : 0.0,
    );
    final capture = _FakeFaceCapture(embedding);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          lectureSessionProvider.overrideWith((ref) => notifier),
        ],
        child: MaterialApp(
          home: StudentFaceVerificationScreen(
            student: student,
            captureFactory: () => capture,
            challengeFactory: () => LivenessChallengeType.turnHead,
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(capture.opened, isTrue);
    expect(find.text('fake face camera'), findsOneWidget);

    capture.emit(const LivenessObservation(faceCount: 1, yawDegrees: 1));
    await tester.pump();
    expect(capture.sampleCount, 0);
    expect(
      find.text(
        LivenessChallengeType.turnHead.instruction,
        skipOffstage: false,
      ),
      findsOneWidget,
    );

    capture.emit(const LivenessObservation(faceCount: 1, yawDegrees: 30));
    await tester.pump();
    expect(capture.sampleCount, 0);
    capture.emit(const LivenessObservation(faceCount: 1, yawDegrees: 2));
    await tester.pump();
    for (var attempt = 0; attempt < 40; attempt++) {
      if (find
          .textContaining('checked in', skipOffstage: false)
          .evaluate()
          .isNotEmpty) {
        break;
      }
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump();
    }

    expect(capture.sampleCount, 1);
    expect(
        find.textContaining('checked in', skipOffstage: false), findsOneWidget);
    expect(capture.closed, isTrue);
    final record = notifier.state.recordsByStudentId[student.id];
    expect(record?.identityMethod, 'face_match');
    expect(record?.biometricVerified, isTrue);
    // Let the debounced post-check-in sync timer fire before teardown.
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('a failed match re-enables the retry button', (tester) async {
    await tester.binding.setSurfaceSize(const Size(800, 1400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final student = notifier.state.roster.first;
    final embedding = List<double>.generate(
      128,
      (index) => index == 1 ? 1.0 : 0.0,
    );
    final capture = _FakeFaceCapture(embedding);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          lectureSessionProvider.overrideWith((ref) => notifier),
        ],
        child: MaterialApp(
          home: StudentFaceVerificationScreen(
            student: student,
            captureFactory: () => capture,
            challengeFactory: () => LivenessChallengeType.turnHead,
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();

    capture.emit(const LivenessObservation(faceCount: 1, yawDegrees: 1));
    await tester.pump();
    capture.emit(const LivenessObservation(faceCount: 1, yawDegrees: 30));
    await tester.pump();
    capture.emit(const LivenessObservation(faceCount: 1, yawDegrees: 2));
    await tester.pump();
    for (var attempt = 0; attempt < 40; attempt++) {
      if (find
          .byKey(
            const Key('face-verification-retry'),
            skipOffstage: false,
          )
          .evaluate()
          .isNotEmpty) {
        break;
      }
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump();
    }

    final retry = tester.widget<FilledButton>(
      find.byKey(const Key('face-verification-retry'), skipOffstage: false),
    );
    expect(retry.onPressed, isNotNull);
    expect(notifier.state.recordsByStudentId[student.id], isNull);
  });

  testWidgets('releases a failed camera stream before retrying',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(800, 1400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final student = notifier.state.roster.first;
    final first = _FakeFaceCapture(const [1.0, 0.0]);
    final second = _FakeFaceCapture(const [1.0, 0.0]);
    var created = 0;

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          lectureSessionProvider.overrideWith((ref) => notifier),
        ],
        child: MaterialApp(
          home: StudentFaceVerificationScreen(
            student: student,
            captureFactory: () => created++ == 0 ? first : second,
            challengeFactory: () => LivenessChallengeType.turnHead,
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(first.opened, isTrue);

    first.emitError(StateError('camera stream failed'));
    for (var attempt = 0; attempt < 20; attempt++) {
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      });
      await tester.pump();
      if (find
          .text('camera stream failed', skipOffstage: false)
          .evaluate()
          .isNotEmpty) {
        break;
      }
    }

    expect(first.closed, isTrue);
    expect(
      find.text('camera stream failed', skipOffstage: false),
      findsOneWidget,
    );

    final retry = find.byKey(
      const Key('face-verification-retry-camera'),
      skipOffstage: false,
    );
    await tester.ensureVisible(retry);
    await tester.pump();
    await tester.tap(retry);
    await tester.pump();
    await tester.pump();

    expect(created, 2);
    expect(second.opened, isTrue);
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

class _FakeFaceCapture implements FaceVerificationCapture {
  _FakeFaceCapture(this.embedding);

  final List<double> embedding;
  final StreamController<LivenessObservation> _observations =
      StreamController<LivenessObservation>.broadcast(sync: true);
  bool opened = false;
  bool closed = false;
  int sampleCount = 0;

  @override
  Widget buildPreview(BuildContext context) => const Text('fake face camera');

  @override
  Stream<LivenessObservation> get observations => _observations.stream;

  @override
  Future<void> open() async {
    opened = true;
  }

  @override
  Future<FaceSampleResult> captureSample() async {
    sampleCount++;
    return FaceSampleResult.accepted(FaceEnrollmentSample(embedding, 0.95));
  }

  @override
  Future<void> close() async {
    closed = true;
    if (!_observations.isClosed) await _observations.close();
  }

  void emit(LivenessObservation observation) {
    if (!_observations.isClosed) _observations.add(observation);
  }

  void emitError(Object error) {
    if (!_observations.isClosed) _observations.addError(error);
  }
}

class _StubLockService extends PassModeLockService {
  _StubLockService(this.state);

  final PassModeLockState state;
  int startCalls = 0;

  @override
  Future<PassModeLockState> start() async {
    startCalls++;
    return state;
  }

  @override
  Future<void> stop() async {}
}

class _OfflineSyncEngine extends SyncEngineService {
  _OfflineSyncEngine(LocalDatabaseService database)
      : super(
          database,
          SupabaseClient(
            'https://example.supabase.co',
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
}
