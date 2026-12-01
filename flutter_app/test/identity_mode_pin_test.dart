import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lecture_guard/models/attendance_models.dart';
import 'package:lecture_guard/providers/lecture_guard_providers.dart';
import 'package:lecture_guard/screens/teacher_monitor_screen.dart';
import 'package:lecture_guard/services/biometric_service.dart';
import 'package:lecture_guard/services/face_verification_config.dart';
import 'package:lecture_guard/services/local_database_service.dart';
import 'package:lecture_guard/services/pin_security_service.dart';
import 'package:lecture_guard/services/sync_engine_service.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  const lecture = Lecture(
    id: 'lecture-identity-pin',
    courseCode: 'BIO-101',
    title: 'Biology',
    teacherId: 'teacher-1',
    teacherName: 'Teacher',
    roomNumber: 'A1',
    periodNumber: 1,
    academicTerm: '2026-T1',
  );
  const student = Student(
    id: 'student-1',
    studentCode: 'STU-1',
    firstName: 'Amina',
    lastName: 'Bello',
  );

  late LocalDatabaseService database;
  late _OfflineSyncEngine sync;
  late _IdentityNotifier notifier;
  late PinSecurityService pinService;

  setUpAll(sqfliteFfiInit);

  setUp(() async {
    database = LocalDatabaseService(
      factory: databaseFactoryFfi,
      databasePath: inMemoryDatabasePath,
    );
    await database.database;
    await database.cacheLectureRoster(lecture, const [student]);
    sync = _OfflineSyncEngine(database);
    notifier = _IdentityNotifier(database, sync);
    await notifier.initialization;
    notifier.state = notifier.state.copyWith(
      activeLecture: lecture,
      roster: const [student],
    );
    pinService = PinSecurityService(
      storage: _MemoryPinStore(),
      hashFunction: _fastHash,
    );
    await pinService.setLecturerPin('5729');
  });

  tearDown(() async {
    sync.dispose();
    await database.close();
  });

  testWidgets('identity mode change requires the lecturer PIN and persists',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(900, 1800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          lectureSessionProvider.overrideWith((ref) => notifier),
          pinSecurityProvider.overrideWithValue(pinService),
        ],
        child: const MaterialApp(home: TeacherMonitorScreen()),
      ),
    );
    await tester.pump();
    await tester.pump();

    final chip = find.byKey(const Key('identity-mode-face_preferred'));
    await tester.ensureVisible(chip);
    await tester.pump();
    await tester.tap(chip);
    await tester.pumpAndSettle();

    expect(find.text('Change identity mode'), findsOneWidget);
    expect(notifier.state.identityMode, IdentityMode.teacherAttested);

    await tester.enterText(
      find.byKey(const Key('lecturer-pin-input')),
      '1111',
    );
    await tester.tap(find.byKey(const Key('lecturer-pin-submit')));
    await tester.pumpAndSettle();
    expect(notifier.state.identityMode, IdentityMode.teacherAttested);
    expect(find.textContaining('Incorrect PIN'), findsOneWidget);

    await tester.enterText(
      find.byKey(const Key('lecturer-pin-input')),
      '5729',
    );
    await tester.tap(find.byKey(const Key('lecturer-pin-submit')));
    await tester.pump();
    for (var attempt = 0; attempt < 30; attempt++) {
      if (notifier.state.identityMode == IdentityMode.facePreferred) break;
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      });
      await tester.pump();
    }

    expect(notifier.state.identityMode, IdentityMode.facePreferred);
    final persisted = await tester.runAsync(
      () => database.getPassModeSettings(),
    );
    expect(persisted?.identityMode, IdentityMode.facePreferred);

    // Drain the confirmation snackbar timer before teardown.
    await tester.pump(const Duration(seconds: 5));
  });
}

class _IdentityNotifier extends LectureSessionNotifier {
  _IdentityNotifier(LocalDatabaseService database, SyncEngineService sync)
      : super(
          database,
          BiometricService(),
          sync,
          currentUserId: () => 'teacher-1',
          faceModelInstalled: () async => true,
        );

  @override
  Future<void> loadTeacherLectures() async {}

  @override
  Future<String?> validateStartSessionLocally() async => null;

  @override
  Future<String?> validatePassModeLaunchLocally() async => null;
}

class _MemoryPinStore implements PinSecretStore {
  final Map<String, String> _values = {};

  @override
  Future<void> delete(String key) async {
    _values.remove(key);
  }

  @override
  Future<String?> read(String key) async => _values[key];

  @override
  Future<void> write(String key, String value) async {
    _values[key] = value;
  }
}

Future<List<int>> _fastHash(String pin, List<int> salt) async {
  final bytes = <int>[...salt];
  for (final codeUnit in pin.codeUnits) {
    bytes.add(codeUnit);
  }
  while (bytes.length < 32) {
    bytes.add(0);
  }
  return bytes.take(32).toList();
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
}
