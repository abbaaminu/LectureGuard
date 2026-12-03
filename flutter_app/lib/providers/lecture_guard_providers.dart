import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';
import '../models/attendance_models.dart';
import '../services/auth_service.dart';
import '../services/biometric_service.dart';
import '../services/face_matching_service.dart';
import '../services/face_model_availability.dart';
import '../services/face_template_cache.dart';
import '../services/face_verification_config.dart';
import '../services/local_database_service.dart';
import '../services/pin_security_service.dart';
import '../services/session_ids.dart';
import '../services/sync_engine_service.dart';

String? _signedInUserId() {
  try {
    return Supabase.instance.client.auth.currentUser?.id;
  } catch (_) {
    return null;
  }
}

final localDatabaseProvider = Provider<LocalDatabaseService>((ref) {
  return LocalDatabaseService();
});

final authServiceProvider = Provider<AuthService>((ref) {
  return AuthService(database: ref.watch(localDatabaseProvider));
});

final biometricServiceProvider = Provider<BiometricService>((ref) {
  return BiometricService();
});

final pinSecurityProvider = Provider<PinSecurityService>((ref) {
  return PinSecurityService();
});

final syncEngineProvider = Provider<SyncEngineService>((ref) {
  final db = ref.watch(localDatabaseProvider);
  final supabase = Supabase.instance.client;
  final engine = SyncEngineService(db, supabase);
  ref.onDispose(engine.dispose);
  return engine;
});

class SessionState {
  final Lecture? activeLecture;
  final AttendanceSession? activeSession;
  final List<Lecture> availableLectures;
  final List<Student> roster;
  final Map<String, AttendanceRecord> recordsByStudentId;
  final int pendingSyncCount;
  final bool isSyncing;
  final bool isRestoring;
  final NetworkTransport networkTransport;
  final SyncProgress? syncProgress;
  final bool excusedCountsAsAttended;
  final int faceTemplateRetentionMonths;
  final String? schoolSettingsError;
  final bool quickScanEnabled;
  final bool teacherDeviceCheckOnExit;
  final IdentityMode identityMode;
  final bool faceModelInstalled;
  final int faceTemplateCount;
  final int unreadableFaceTemplateCount;
  final String? faceTemplateError;

  const SessionState({
    this.activeLecture,
    this.activeSession,
    this.availableLectures = const [],
    this.roster = const [],
    this.recordsByStudentId = const {},
    this.pendingSyncCount = 0,
    this.isSyncing = false,
    this.isRestoring = false,
    this.networkTransport = NetworkTransport.offline,
    this.syncProgress,
    this.excusedCountsAsAttended = false,
    this.faceTemplateRetentionMonths = 12,
    this.schoolSettingsError,
    this.quickScanEnabled = false,
    this.teacherDeviceCheckOnExit = false,
    this.identityMode = IdentityMode.teacherAttested,
    this.faceModelInstalled = false,
    this.faceTemplateCount = 0,
    this.unreadableFaceTemplateCount = 0,
    this.faceTemplateError,
  });

  int get enrolledCount => roster.length;
  int get checkedInCount => recordsByStudentId.values
      .where((r) =>
          r.status == AttendanceStatus.present ||
          r.status == AttendanceStatus.late)
      .length;
  int get absentCount {
    final attended = recordsByStudentId.values.where((record) =>
        record.status == AttendanceStatus.present ||
        record.status == AttendanceStatus.late ||
        (excusedCountsAsAttended && record.status == AttendanceStatus.excused));
    return (enrolledCount - attended.length).clamp(0, enrolledCount);
  }

  SessionState copyWith({
    Lecture? activeLecture,
    AttendanceSession? activeSession,
    List<Lecture>? availableLectures,
    List<Student>? roster,
    Map<String, AttendanceRecord>? recordsByStudentId,
    int? pendingSyncCount,
    bool? isSyncing,
    bool? isRestoring,
    NetworkTransport? networkTransport,
    SyncProgress? syncProgress,
    bool? excusedCountsAsAttended,
    int? faceTemplateRetentionMonths,
    String? schoolSettingsError,
    bool? quickScanEnabled,
    bool? teacherDeviceCheckOnExit,
    IdentityMode? identityMode,
    bool? faceModelInstalled,
    int? faceTemplateCount,
    int? unreadableFaceTemplateCount,
    String? faceTemplateError,
    bool clearSyncProgress = false,
    bool clearSchoolSettingsError = false,
    bool clearFaceTemplateError = false,
    bool clearActiveLecture = false,
    bool clearActiveSession = false,
    bool clearRoster = false,
    bool clearRecords = false,
  }) =>
      SessionState(
        activeLecture:
            clearActiveLecture ? null : (activeLecture ?? this.activeLecture),
        activeSession:
            clearActiveSession ? null : (activeSession ?? this.activeSession),
        availableLectures: availableLectures ?? this.availableLectures,
        roster: clearRoster ? const [] : (roster ?? this.roster),
        recordsByStudentId: clearRecords
            ? const {}
            : (recordsByStudentId ?? this.recordsByStudentId),
        pendingSyncCount: pendingSyncCount ?? this.pendingSyncCount,
        isSyncing: isSyncing ?? this.isSyncing,
        isRestoring: isRestoring ?? this.isRestoring,
        networkTransport: networkTransport ?? this.networkTransport,
        syncProgress:
            clearSyncProgress ? null : (syncProgress ?? this.syncProgress),
        excusedCountsAsAttended:
            excusedCountsAsAttended ?? this.excusedCountsAsAttended,
        faceTemplateRetentionMonths:
            faceTemplateRetentionMonths ?? this.faceTemplateRetentionMonths,
        schoolSettingsError: clearSchoolSettingsError
            ? null
            : (schoolSettingsError ?? this.schoolSettingsError),
        quickScanEnabled: quickScanEnabled ?? this.quickScanEnabled,
        teacherDeviceCheckOnExit:
            teacherDeviceCheckOnExit ?? this.teacherDeviceCheckOnExit,
        identityMode: identityMode ?? this.identityMode,
        faceModelInstalled: faceModelInstalled ?? this.faceModelInstalled,
        faceTemplateCount: faceTemplateCount ?? this.faceTemplateCount,
        unreadableFaceTemplateCount:
            unreadableFaceTemplateCount ?? this.unreadableFaceTemplateCount,
        faceTemplateError: clearFaceTemplateError
            ? null
            : (faceTemplateError ?? this.faceTemplateError),
      );
}

/// Quick-scan outcome including the student resolved from the roster.
class FaceQuickScanResult {
  final FaceIdentification? identification;
  final Student? student;
  final FaceCheckInResult? checkIn;
  final String? rejectionReason;

  const FaceQuickScanResult({
    this.identification,
    this.student,
    this.checkIn,
    this.rejectionReason,
  });

  bool get recognized => checkIn != null;

  bool get ambiguous =>
      rejectionReason != null &&
      rejectionReason!.toLowerCase().contains('too closely');
}

class LectureSessionNotifier extends StateNotifier<SessionState> {
  final LocalDatabaseService _db;
  final SyncEngineService _syncEngine;
  final String? Function() _currentUserId;
  final _uuid = const Uuid();
  final FaceVerificationConfig _faceConfig;
  final FaceMatchingService _faceMatching;
  final FaceAttemptTracker _faceAttempts;
  final Future<bool> Function() _faceModelInstalled;
  final DateTime Function() _clock;
  final FaceTemplateCache _faceTemplates = FaceTemplateCache();
  late final Future<void> initialization;
  bool _disposed = false;
  bool _schoolSettingsLoadedFromNetwork = false;
  int _faceLoadToken = 0;

  LectureSessionNotifier(
    this._db,
    BiometricService biometrics,
    this._syncEngine, {
    String? Function()? currentUserId,
    FaceVerificationConfig faceVerificationConfig =
        FaceVerificationConfig.defaults,
    Future<bool> Function()? faceModelInstalled,
    DateTime Function() clock = DateTime.now,
  })  : _currentUserId = currentUserId ?? _signedInUserId,
        _faceConfig = faceVerificationConfig,
        _faceMatching = FaceMatchingService(faceVerificationConfig),
        _faceModelInstalled =
            faceModelInstalled ?? FaceModelAvailability().isInstalled,
        _clock = clock,
        _faceAttempts = FaceAttemptTracker(
          config: faceVerificationConfig,
          clock: clock,
        ),
        super(const SessionState()) {
    initialization = _initialize();
  }

  void _setState(SessionState Function(SessionState current) update) {
    if (!_disposed) state = update(state);
  }

  @override
  void dispose() {
    _disposed = true;
    _faceLoadToken++;
    _faceTemplates.clear();
    super.dispose();
  }

  FaceVerificationConfig get faceVerificationConfig => _faceConfig;

  Future<void> _initialize() async {
    final initialTransport = await _syncEngine.currentTransport();
    final pendingCount = await _db.getPendingSyncCount();
    final settings = await _db.getSchoolSettings();
    final passModeSettings = await _db.getPassModeSettings();
    await _db.pruneExpiredFaceAttemptStates(_clock());
    _faceAttempts.restore(await _db.getFaceAttemptStates());
    var faceModelInstalled = false;
    try {
      faceModelInstalled = await _faceModelInstalled();
    } catch (_) {
      // A missing/unreadable model disables face modes; attendance must still
      // work in the default teacher-attested mode.
    }
    _setState((current) => current.copyWith(
          networkTransport: initialTransport,
          pendingSyncCount: pendingCount,
          excusedCountsAsAttended: settings.excusedCountsAsAttended,
          faceTemplateRetentionMonths: settings.faceTemplateRetentionMonths,
          identityMode: passModeSettings.identityMode,
          faceModelInstalled: faceModelInstalled,
          quickScanEnabled: passModeSettings.quickScanEnabled,
          teacherDeviceCheckOnExit: passModeSettings.teacherDeviceCheckOnExit,
        ));
    if (_disposed) return;

    _syncEngine.startAutoSyncListener(
      onConnectivityChanged: (transport) {
        _setState((current) => current.copyWith(
              networkTransport: transport,
            ));
        if (transport != NetworkTransport.offline && hasSignedInUser) {
          unawaited(refreshSchoolSettings().catchError((Object error) {
            reportSchoolSettingsError(error);
          }));
        }
      },
      onBatchProgress: (progress) {
        _setState((current) => current.copyWith(
              isSyncing: true,
              syncProgress: progress,
              pendingSyncCount: progress.totalQueued - progress.uploadedCount,
            ));
      },
      onSyncComplete: (result) async {
        final remaining = await _db.getPendingSyncCount();
        _setState((current) => current.copyWith(
              isSyncing: false,
              pendingSyncCount: remaining,
              networkTransport: result.transport,
              clearSyncProgress: true,
            ));
      },
    );
    if (initialTransport != NetworkTransport.offline && hasSignedInUser) {
      try {
        await refreshSchoolSettings();
      } catch (error) {
        reportSchoolSettingsError(error);
      }
    }
  }

  /// `school_settings` is only readable by signed-in accounts, so an anonymous
  /// start-up must fall back to the cached row. Requesting it before sign-in
  /// always failed with "permission denied for table school_settings" and left
  /// an error banner on the first dashboard the user opened. Returns false when
  /// Supabase itself is not initialised (unit tests, startup failure).
  bool get hasSignedInUser {
    try {
      return Supabase.instance.client.auth.currentSession != null;
    } catch (_) {
      return false;
    }
  }

  /// Refreshes the school-wide setting once a session exists. The start-up pass
  /// already succeeds when a session was restored, so this only repeats a
  /// failed or skipped attempt instead of fetching the same row twice.
  Future<void> ensureSchoolSettingsFresh() async {
    if (_schoolSettingsLoadedFromNetwork && state.schoolSettingsError == null) {
      return;
    }
    try {
      await refreshSchoolSettings();
    } catch (error) {
      reportSchoolSettingsError(error);
    }
  }

  /// Records a failed settings refresh so the dashboard banner can surface it.
  void reportSchoolSettingsError(Object error) {
    _setState((current) => current.copyWith(
          schoolSettingsError: error.toString(),
        ));
  }

  Future<void> refreshSchoolSettings() async {
    final row = await Supabase.instance.client
        .from('school_settings')
        .select(
          'excused_counts_as_attended, face_template_retention_months',
        )
        .eq('id', 1)
        .maybeSingle();
    if (row == null) {
      throw StateError('The school-wide attendance setting is missing.');
    }
    final settings = SchoolSettings.fromMap(row);
    await _db.cacheSchoolSettings(settings);
    _schoolSettingsLoadedFromNetwork = true;
    _setState((current) => current.copyWith(
          excusedCountsAsAttended: settings.excusedCountsAsAttended,
          faceTemplateRetentionMonths: settings.faceTemplateRetentionMonths,
          clearSchoolSettingsError: true,
        ));
  }

  Future<void> updateExcusedCountsAsAttended(bool value) async {
    final userId = _currentUserId();
    if (userId == null) {
      throw StateError('Sign in before changing school settings.');
    }
    try {
      final row = await Supabase.instance.client
          .from('school_settings')
          .update({
            'excused_counts_as_attended': value,
            'updated_by': userId,
            'updated_at': DateTime.now().toUtc().toIso8601String(),
          })
          .eq('id', 1)
          .select('excused_counts_as_attended')
          .single();
      final settings = SchoolSettings.fromMap(row);
      await _db.cacheSchoolSettings(settings);
      _setState((current) => current.copyWith(
            excusedCountsAsAttended: settings.excusedCountsAsAttended,
            clearSchoolSettingsError: true,
          ));
    } catch (error) {
      reportSchoolSettingsError(error);
      rethrow;
    }
  }

  Future<void> updateFaceRetentionMonths(int months) async {
    if (months < 1 || months > 120) {
      throw ArgumentError.value(months, 'months', 'must be between 1 and 120');
    }
    final userId = _currentUserId();
    if (userId == null) {
      throw StateError('Sign in before changing the retention setting.');
    }
    try {
      final row = await Supabase.instance.client
          .from('school_settings')
          .update({
            'face_template_retention_months': months,
            'updated_by': userId,
            'updated_at': DateTime.now().toUtc().toIso8601String(),
          })
          .eq('id', 1)
          .select(
            'excused_counts_as_attended, face_template_retention_months',
          )
          .single();
      final settings = SchoolSettings.fromMap(row);
      await _db.cacheSchoolSettings(settings);
      _setState((current) => current.copyWith(
            excusedCountsAsAttended: settings.excusedCountsAsAttended,
            faceTemplateRetentionMonths: settings.faceTemplateRetentionMonths,
            clearSchoolSettingsError: true,
          ));
    } catch (error) {
      reportSchoolSettingsError(error);
      rethrow;
    }
  }

  /// Loads the metadata-only biometric status page available to admins.
  Future<List<Map<String, dynamic>>> loadAdminBiometricStudents({
    String? search,
    int limit = 50,
    int offset = 0,
    SupabaseClient? client,
  }) async {
    final rows = await (client ?? Supabase.instance.client).rpc(
      'admin_biometric_student_page',
      params: {
        'p_search': search?.trim().isEmpty == true ? null : search?.trim(),
        'p_limit': limit,
        'p_offset': offset,
      },
    );
    return (rows as List)
        .map((row) => Map<String, dynamic>.from(row as Map))
        .toList();
  }

  /// Withdraws consent, deletes the server template rows, and writes an audit
  /// entry. Other devices remove their local copy on the next roster sync.
  Future<int> withdrawAndPurgeStudentFaceData({
    required String studentId,
    String? reason,
    SupabaseClient? client,
  }) async {
    final result = await (client ?? Supabase.instance.client).rpc(
      'admin_withdraw_and_purge_student_face_data',
      params: {
        'p_student_id': studentId,
        'p_reason': reason?.trim().isEmpty == true ? null : reason?.trim(),
      },
    );
    return (result as num?)?.toInt() ?? 0;
  }

  Future<List<Map<String, dynamic>>> loadBiometricAudit({
    int limit = 50,
    SupabaseClient? client,
  }) async {
    final rows = await (client ?? Supabase.instance.client)
        .from('student_biometric_audit')
        .select(
          'id, student_id, actor_id, action, template_id, model_version, '
          'details, created_at',
        )
        .order('created_at', ascending: false)
        .limit(limit);
    return rows.map((row) => Map<String, dynamic>.from(row)).toList();
  }

  Future<List<TeacherProfile>> loadTeacherProfiles({
    SupabaseClient? client,
  }) async {
    final rows = await (client ?? Supabase.instance.client)
        .from('profiles')
        .select('id, full_name, email')
        .eq('role', 'teacher')
        .order('full_name');
    return rows.map((row) => TeacherProfile.fromMap(row)).toList();
  }

  Future<List<Map<String, dynamic>>> loadAdminProfiles({
    SupabaseClient? client,
  }) async {
    final supabase = client ?? Supabase.instance.client;
    const pageSize = 500;
    final profiles = <Map<String, dynamic>>[];
    var offset = 0;
    while (true) {
      final rows = await supabase
          .from('profiles')
          .select('id, full_name, email, role')
          .order('full_name')
          .range(offset, offset + pageSize - 1);
      profiles.addAll(rows.map((row) => Map<String, dynamic>.from(row)));
      if (rows.length < pageSize) break;
      offset += pageSize;
    }
    await _db.cacheAdminProfiles(profiles);
    return profiles;
  }

  Future<void> setAdminProfileRole({
    required String profileId,
    required String email,
    required UserRole role,
    SupabaseClient? client,
  }) async {
    final result = await (client ?? Supabase.instance.client).rpc(
      'admin_set_user_role',
      params: {'p_email': email, 'p_role': role.name},
    );
    if (result == null || result.toString() != profileId) {
      throw StateError('The role update did not return the expected profile.');
    }

    final cachedProfiles = await _db.getCachedAdminProfiles();
    final profiles = cachedProfiles
        .map((profile) => Map<String, dynamic>.from(profile))
        .toList();
    final index = profiles.indexWhere((profile) => profile['id'] == profileId);
    if (index >= 0) {
      profiles[index]['role'] = role.name;
      await _db.cacheAdminProfiles(profiles);
    }
    await _db.cacheUserProfileRole(profileId, role.name);
  }

  Future<Map<String, dynamic>> createStaffLogin({
    required String email,
    required String password,
    required UserRole role,
    String? fullName,
    String? department,
    SupabaseClient? client,
  }) async {
    if (role != UserRole.teacher && role != UserRole.admin) {
      throw ArgumentError('Staff login role must be teacher or admin.');
    }
    final response =
        await (client ?? Supabase.instance.client).functions.invoke(
      'admin-create-user',
      body: {
        'email': email.trim(),
        'password': password,
        'role': role.name,
        'full_name': fullName?.trim(),
        'department': department?.trim(),
      },
    );
    if (response.status < 200 || response.status >= 300) {
      throw StateError('Staff account creation failed: ${response.data}');
    }
    if (response.data is! Map) {
      throw StateError('Staff account creation returned an invalid response.');
    }
    final profile = Map<String, dynamic>.from(response.data as Map);
    if (profile['id'] is! String || profile['email'] is! String) {
      throw StateError('Staff account creation omitted profile details.');
    }
    await _db.cacheAdminProfiles([
      ...(await _db.getCachedAdminProfiles())
          .map((row) => Map<String, dynamic>.from(row))
          .where((row) => row['id'] != profile['id']),
      profile,
    ]);
    return profile;
  }

  Future<List<Lecture>> loadAllLectures({SupabaseClient? client}) async {
    final rows = await (client ?? Supabase.instance.client)
        .from('lectures')
        .select()
        .order('course_code')
        .order('period_number');
    final lectures = rows.map((row) => Lecture.fromMap(row)).toList();
    await _db.cacheLectures(lectures);
    return lectures;
  }

  Future<Lecture> createLectureAssignment({
    required String courseCode,
    required String title,
    required String teacherId,
    required String roomNumber,
    required int periodNumber,
    required String academicTerm,
    SupabaseClient? client,
  }) async {
    final row = await (client ?? Supabase.instance.client)
        .from('lectures')
        .insert({
          'course_code': courseCode.trim(),
          'title': title.trim(),
          'teacher_id': teacherId,
          'room_number': roomNumber.trim(),
          'period_number': periodNumber,
          'academic_term': academicTerm.trim(),
        })
        .select()
        .single();
    final lecture = Lecture.fromMap(row);
    await _cacheLectureAndUpdateState(lecture);
    return lecture;
  }

  Future<Lecture> reassignLectureTeacher({
    required String lectureId,
    required String teacherId,
    SupabaseClient? client,
  }) async {
    final row = await (client ?? Supabase.instance.client)
        .from('lectures')
        .update({'teacher_id': teacherId})
        .eq('id', lectureId)
        .select()
        .single();
    final lecture = Lecture.fromMap(row);
    await _cacheLectureAndUpdateState(lecture);
    return lecture;
  }

  Future<Lecture> updateTeacherLectureTimetable({
    required Lecture lecture,
    required String roomNumber,
    required int periodNumber,
    required String academicTerm,
    required int lateGraceMinutes,
  }) async {
    final userId = _currentUserId();
    if (userId == null) {
      throw StateError('Sign in before updating a lecture timetable.');
    }
    final assignmentError = await validateLectureAssignmentLocally(lecture);
    if (assignmentError != null) throw StateError(assignmentError);
    if (state.activeSession?.lectureId == lecture.id &&
        state.activeSession?.endedAt == null) {
      throw StateError('End the active session before changing the timetable.');
    }
    if (_isLecturePlaceholder(roomNumber) ||
        _isLecturePlaceholder(academicTerm)) {
      throw ArgumentError(
          'Enter a room and academic term to configure the timetable.');
    }
    if (periodNumber < 1 ||
        periodNumber > 32767 ||
        lateGraceMinutes < 0 ||
        lateGraceMinutes > 32767) {
      throw ArgumentError('Enter a valid period and late grace time.');
    }

    final updatedLecture = lecture.copyWith(
      roomNumber: roomNumber.trim(),
      periodNumber: periodNumber,
      academicTerm: academicTerm.trim(),
      lateGraceMinutes: lateGraceMinutes,
    );
    await _db.cachePendingLectureTimetableEdit(updatedLecture);
    _updateLectureInState(updatedLecture);
    if (!await _syncEngine.isOnline()) return updatedLecture;

    try {
      final row = await Supabase.instance.client
          .from('lectures')
          .update({
            'room_number': updatedLecture.roomNumber,
            'period_number': updatedLecture.periodNumber,
            'academic_term': updatedLecture.academicTerm,
            'late_grace_minutes': updatedLecture.lateGraceMinutes,
          })
          .eq('id', lecture.id)
          .eq('teacher_id', userId)
          .select()
          .single();
      final syncedLecture = Lecture.fromMap(row);
      if (syncedLecture.teacherId != userId) {
        throw StateError('The course is no longer assigned to your account.');
      }
      await _db.cacheLectures([syncedLecture]);
      await _db.clearPendingLectureTimetableEdit(syncedLecture.id);
      _updateLectureInState(syncedLecture);
      return syncedLecture;
    } catch (error) {
      throw StateError(
        'Timetable saved on this device, but cloud sync failed: $error',
      );
    }
  }

  Future<void> _cacheLectureAndUpdateState(Lecture lecture) async {
    await _db.cacheLectures([lecture]);
    _updateLectureInState(lecture);
  }

  void _updateLectureInState(Lecture lecture) {
    _setState((current) {
      final isAvailable = current.availableLectures
          .any((availableLecture) => availableLecture.id == lecture.id);
      return current.copyWith(
        activeLecture: current.activeLecture?.id == lecture.id
            ? lecture
            : current.activeLecture,
        availableLectures: isAvailable
            ? current.availableLectures
                .map((availableLecture) => availableLecture.id == lecture.id
                    ? lecture
                    : availableLecture)
                .toList()
            : current.availableLectures,
      );
    });
  }

  Future<void> loadTeacherLectures() async {
    final userId = _currentUserId();
    if (userId == null) {
      throw StateError('Sign in before loading assigned classes.');
    }

    final cachedLectures = (await _db.getCachedLectures(teacherId: userId))
        .where((lecture) => lecture.teacherId == userId)
        .toList();
    // Publish the cache before touching the network so a slow or failed refresh
    // never leaves an offline-capable teacher without their assigned classes.
    if (cachedLectures.isNotEmpty) {
      _setState(
        (current) => current.copyWith(availableLectures: cachedLectures),
      );
    }

    if (!await _syncEngine.isOnline()) {
      _setState(
        (current) => current.copyWith(availableLectures: cachedLectures),
      );
      return;
    }

    // Pending timetable edits have to be uploaded before the cloud copy is
    // fetched, otherwise a failed upload would be overwritten in the cache.
    final syncErrors =
        await _syncEngine.syncPendingLectureTimetableUpdates(userId);
    if (syncErrors.isNotEmpty) throw StateError(syncErrors.join('; '));

    try {
      final rows = await Supabase.instance.client
          .from('lectures')
          .select()
          .eq('teacher_id', userId)
          .order('period_number');
      final lectures = rows
          .map((row) => Lecture.fromMap(row))
          .where((lecture) => lecture.teacherId == userId)
          .toList();
      await _db.cacheLectures(lectures);
      _setState((current) => current.copyWith(availableLectures: lectures));
    } catch (error) {
      if (cachedLectures.isEmpty) rethrow;
      throw StateError(
        'Could not refresh assigned classes; showing the cached copy: $error',
      );
    }
  }

  Future<String?> validateLectureLocally(Lecture? lecture) async {
    final assignmentError = await validateLectureAssignmentLocally(lecture);
    if (assignmentError != null) return assignmentError;
    final cached = await _db.getCachedLecture(lecture!.id);
    if (_isLecturePlaceholder(cached!.roomNumber) ||
        cached.periodNumber < 1 ||
        cached.periodNumber > 32767 ||
        _isLecturePlaceholder(cached.academicTerm)) {
      return 'Configure this course timetable on your device before starting attendance.';
    }
    return null;
  }

  Future<String?> validateLectureAssignmentLocally(Lecture? lecture) async {
    if (lecture == null) return 'Choose an assigned course first.';
    final userId = _currentUserId();
    if (userId == null) return 'Sign in before starting attendance.';
    if (lecture.teacherId != userId) {
      return 'This course is not assigned to your account. Contact an admin.';
    }

    final cached = await _db.getCachedLecture(lecture.id);
    if (cached == null) {
      return 'This course is not available in the local cache. Refresh your courses.';
    }
    if (cached.teacherId != userId) {
      return 'The cached course is assigned to another lecturer. Refresh your courses.';
    }
    if (cached.teacherId != lecture.teacherId ||
        cached.courseCode != lecture.courseCode ||
        cached.title != lecture.title ||
        cached.roomNumber != lecture.roomNumber ||
        cached.periodNumber != lecture.periodNumber ||
        cached.academicTerm != lecture.academicTerm ||
        cached.lateGraceMinutes != lecture.lateGraceMinutes) {
      return 'This course differs from its local cached record. Refresh and select it again.';
    }
    if (cached.id.trim().isEmpty ||
        cached.courseCode.trim().isEmpty ||
        cached.title.trim().isEmpty ||
        cached.teacherId.trim().isEmpty ||
        cached.periodNumber < 1 ||
        cached.periodNumber > 32767 ||
        cached.lateGraceMinutes < 0 ||
        cached.lateGraceMinutes > 32767) {
      return 'This course has incomplete details. Contact an admin.';
    }
    return null;
  }

  bool _isLecturePlaceholder(String value) {
    final normalized = value.trim().toLowerCase();
    return normalized.isEmpty ||
        const {
          'tbd',
          'to be determined',
          'unassigned',
          'unknown',
          'n/a',
          'na',
          '-',
        }.contains(normalized);
  }

  Future<String?> validateStartSessionLocally() async {
    final lecture = state.activeLecture;
    if (lecture == null) return 'Choose an assigned course first.';
    final lectureError = await validateLectureLocally(lecture);
    if (lectureError != null) return lectureError;
    if (state.roster.isEmpty) {
      return 'This course has no cached student roster. Refresh the course roster before starting.';
    }

    final userId = _currentUserId();
    if (userId == null) return 'Sign in before starting attendance.';
    final today = localSessionDate(DateTime.now());
    final sessions = await _db.getSessionsForTeacherOnDate(userId, today);
    if (sessions.any((session) =>
        session.endedAt == null && session.lectureId != lecture.id)) {
      return 'Another course already has an active session today. End it before starting this course.';
    }
    final existingCourseSession = sessions.where(
      (session) => session.lectureId == lecture.id,
    );
    if (existingCourseSession.any((session) => session.endedAt != null)) {
      return 'Attendance for this course has already ended today.';
    }
    return null;
  }

  Future<String?> validatePassModeLaunchLocally() async {
    final session = state.activeSession;
    if (session == null || session.endedAt != null) {
      return 'Start an attendance session before launching Pass Mode.';
    }
    final lecture = state.activeLecture;
    if (lecture == null) return 'Choose an assigned course first.';
    final lectureError = await validateLectureLocally(lecture);
    if (lectureError != null) return lectureError;
    final userId = _currentUserId();
    if (userId == null) return 'Sign in before launching Pass Mode.';
    if (session.teacherId != userId ||
        session.lectureId != lecture.id ||
        session.sessionDate != localSessionDate(DateTime.now())) {
      return 'This session does not match your assigned course or today’s date. Select the assigned course and start a new session.';
    }
    final sessions = await _db.getSessionsForTeacherOnDate(
      userId,
      session.sessionDate,
    );
    if (sessions.any(
      (other) => other.endedAt == null && other.id != session.id,
    )) {
      return 'Another course already has an active session today. End it before launching Pass Mode.';
    }
    return null;
  }

  Future<List<Student>> loadLectureRoster(Lecture lecture) async {
    final validationError = await validateLectureAssignmentLocally(lecture);
    if (validationError != null) throw StateError(validationError);
    if (await _syncEngine.isOnline()) {
      final teacherId = _currentUserId();
      if (teacherId == null) {
        throw StateError('Sign in before refreshing the lecture roster.');
      }
      final syncErrors =
          await _syncEngine.syncPendingTeacherEnrollments(teacherId);
      if (syncErrors.isNotEmpty) throw StateError(syncErrors.join('; '));
      final rows = await Supabase.instance.client
          .from('enrollments')
          .select('students!inner(id, student_code, first_name, last_name, '
              'grade_level, homeroom, face_enrolled_at, active)')
          .eq('lecture_id', lecture.id)
          .eq('active', true)
          .eq('students.active', true);
      final students = rows
          .map((row) => row['students'])
          .whereType<Map<String, dynamic>>()
          .map(Student.fromMap)
          .toList();
      await _db.cacheLectureRoster(lecture, students);
      // Pull templates for this roster while online so the next Pass Mode run
      // can verify offline, and drop any template whose consent was withdrawn.
      try {
        await _syncEngine.downloadFaceTemplatesForRoster(
          lectureId: lecture.id,
          studentIds: students.map((student) => student.id).toList(),
        );
      } catch (error) {
        _setState((current) => current.copyWith(
              faceTemplateError:
                  'Cloud face templates could not be refreshed: $error',
            ));
      }
      return _db.getAlphabeticalRoster(lecture.id);
    }
    return _db.getAlphabeticalRoster(lecture.id);
  }

  Future<StudentEnrollmentResult> enrollStudentInLecture({
    required Lecture lecture,
    required String studentName,
    required String studentCode,
  }) async {
    final teacherId = _currentUserId();
    if (teacherId == null) {
      throw StateError('Sign in before enrolling a student.');
    }
    if (lecture.teacherId != teacherId) {
      throw StateError(
          'You can only enroll students in your assigned lectures.');
    }
    final assignmentError = await validateLectureAssignmentLocally(lecture);
    if (assignmentError != null) throw StateError(assignmentError);
    final normalizedName = studentName.trim().replaceAll(RegExp(r'\s+'), ' ');
    final normalizedCode = studentCode.trim();
    if (normalizedName.isEmpty || normalizedCode.isEmpty) {
      throw ArgumentError('Student name and registration number are required.');
    }

    // Roster enrolment only needs the student's name and registration number.
    // Face capture is a separate, optional step and the lecturer device
    // biometric is only an optional Pass Mode exit gate, never student identity.
    final nameParts = normalizedName.split(' ');
    final student = Student(
      id: _uuid.v4(),
      studentCode: normalizedCode,
      firstName: nameParts.first,
      lastName: nameParts.skip(1).join(' '),
    );
    await _db.savePendingTeacherEnrollment(
      lectureId: lecture.id,
      teacherId: teacherId,
      student: student,
    );

    String? syncError;
    var syncedToCloud = false;
    if (await _syncEngine.isOnline()) {
      final errors = await _syncEngine.syncPendingTeacherEnrollments(teacherId);
      syncedToCloud = errors.isEmpty;
      if (errors.isNotEmpty) syncError = errors.join('; ');
    }
    if (state.activeLecture?.id == lecture.id) {
      final roster = await _db.getAlphabeticalRoster(lecture.id);
      _setState((current) => current.copyWith(roster: roster));
    }
    return StudentEnrollmentResult(
      student: student,
      syncedToCloud: syncedToCloud,
      syncError: syncError,
    );
  }

  /// Loads decrypted templates for the current roster into session memory.
  ///
  /// Stale loads are zeroed rather than cached so switching classes cannot leave
  /// another lecture's templates in memory.
  Future<void> _loadFaceTemplatesForRoster(List<Student> roster) async {
    final loadToken = ++_faceLoadToken;
    if (roster.isEmpty) {
      _faceTemplates.clear();
      _setState((current) => current.copyWith(
            faceTemplateCount: 0,
            unreadableFaceTemplateCount: 0,
            clearFaceTemplateError: true,
          ));
      return;
    }
    try {
      final result = await _db.getFaceTemplateEmbeddingsForStudents(
        roster.map((student) => student.id).toList(growable: false),
      );
      if (_disposed || loadToken != _faceLoadToken) {
        for (final template in result.templates) {
          zeroFaceEmbedding(template.embedding);
        }
        return;
      }
      _faceTemplates.replaceAll(result.templates);
      _setState((current) => current.copyWith(
            faceTemplateCount: _faceTemplates.length,
            unreadableFaceTemplateCount: result.unreadableCount,
            clearFaceTemplateError: true,
          ));
    } catch (error) {
      if (_disposed || loadToken != _faceLoadToken) return;
      _faceTemplates.clear();
      _setState((current) => current.copyWith(
            faceTemplateCount: 0,
            faceTemplateError: 'Face templates could not be loaded: $error',
          ));
    }
  }

  /// Reloads templates after an in-session enrollment so the new template is
  /// available without leaving Pass Mode.
  Future<void> refreshFaceTemplates() async {
    if (_disposed) return;
    await _loadFaceTemplatesForRoster(state.roster);
  }

  /// Drops decrypted templates. Persisted attempt/cooldown state is retained.
  void _releaseFaceTemplates() {
    _faceLoadToken++;
    _faceTemplates.clear();
    _setState((current) => current.copyWith(
          faceTemplateCount: 0,
          unreadableFaceTemplateCount: 0,
          clearFaceTemplateError: true,
        ));
  }

  Future<void> selectLecture(Lecture lecture, List<Student> students) async {
    if (state.activeSession?.endedAt == null && state.activeSession != null) {
      throw StateError('End the active session before changing classes.');
    }
    final validationError = await validateLectureAssignmentLocally(lecture);
    if (validationError != null) throw StateError(validationError);
    _releaseFaceTemplates();
    _setState((current) => current.copyWith(
          activeLecture: lecture,
          roster: students,
          recordsByStudentId: const {},
          clearActiveSession: true,
        ));
  }

  Future<void> restoreActiveSession(String teacherId) async {
    _releaseFaceTemplates();
    _setState((current) => current.copyWith(
          isRestoring: true,
          clearActiveLecture: true,
          clearActiveSession: true,
          clearRoster: true,
          clearRecords: true,
        ));
    try {
      final session = await _db.getActiveSession(teacherId);
      if (session == null) return;
      final lecture = await _db.getCachedLecture(session.lectureId);
      if (lecture == null) {
        throw StateError(
          'The cached lecture for active session ${session.id} is missing.',
        );
      }
      final roster = await _db.getAlphabeticalRoster(lecture.id);
      final records = await _db.getSessionRecords(session.id);
      _setState((current) => current.copyWith(
            activeLecture: lecture,
            activeSession: session,
            roster: roster,
            recordsByStudentId: {
              for (final record in records) record.studentId: record,
            },
          ));
      await _loadFaceTemplatesForRoster(roster);
    } finally {
      _setState((current) => current.copyWith(isRestoring: false));
    }
  }

  void clearActiveSessionState() {
    _releaseFaceTemplates();
    _setState((current) => current.copyWith(
          clearActiveLecture: true,
          clearActiveSession: true,
          clearRoster: true,
          clearRecords: true,
        ));
  }

  Future<void> startPassModeSession({
    required Lecture lecture,
    required List<Student> students,
  }) async {
    if (state.activeLecture?.id != lecture.id) {
      throw StateError(
          'Choose this assigned course before starting a session.');
    }
    final validationError = await validateStartSessionLocally();
    if (validationError != null) throw StateError(validationError);
    _faceLoadToken++;
    _faceTemplates.clear();
    await _db.cacheLectureRoster(lecture, students);
    final alphabetical = await _db.getAlphabeticalRoster(lecture.id);
    final now = DateTime.now();
    final date = localSessionDate(now);
    final proposedSession = AttendanceSession(
      id: deterministicSessionId(lecture.id, date),
      lectureId: lecture.id,
      teacherId: lecture.teacherId,
      deviceId: _uuid.v4(),
      sessionDate: date,
      startedAt: now,
      isLockedPassMode: false,
      enrolledCount: alphabetical.length,
    );
    final session = await _db.createSessionIfAbsent(
      proposedSession,
      rejectTeacherDateConflict: true,
    );
    if (session.endedAt != null) {
      throw StateError('Attendance for this class has already ended today.');
    }
    final records = await _db.getSessionRecords(session.id);

    final pendingCount = await _db.getPendingSyncCount();
    final transport = await _syncEngine.currentTransport();

    _setState((current) => SessionState(
          activeLecture: lecture,
          activeSession: session,
          availableLectures: current.availableLectures,
          roster: alphabetical,
          recordsByStudentId: {
            for (final record in records) record.studentId: record,
          },
          pendingSyncCount: pendingCount,
          networkTransport: transport,
          excusedCountsAsAttended: current.excusedCountsAsAttended,
          schoolSettingsError: current.schoolSettingsError,
          quickScanEnabled: current.quickScanEnabled,
          teacherDeviceCheckOnExit: current.teacherDeviceCheckOnExit,
          identityMode: current.identityMode,
          faceModelInstalled: current.faceModelInstalled,
        ));
    await _loadFaceTemplatesForRoster(alphabetical);
  }

  Future<void> lockPassMode() async {
    final validationError = await validatePassModeLaunchLocally();
    if (validationError != null) throw StateError(validationError);
    await _setPassModeLocked(true);
  }

  Future<void> unlockPassMode() => _setPassModeLocked(false);

  Future<void> _setPassModeLocked(bool isLocked) async {
    final session = state.activeSession;
    if (session == null || session.endedAt != null) {
      throw StateError('There is no active attendance session.');
    }
    await _db.setSessionPassModeLocked(session.id, isLocked: isLocked);
    final pendingCount = await _db.getPendingSyncCount();
    _setState((current) => current.copyWith(
          activeSession: session.copyWith(isLockedPassMode: isLocked),
          pendingSyncCount: pendingCount,
        ));
    if (isLocked) {
      await _loadFaceTemplatesForRoster(state.roster);
    } else {
      _releaseFaceTemplates();
    }
  }

  Future<SyncResult> endSession() async {
    final session = state.activeSession;
    if (session == null) {
      throw StateError('There is no active attendance session to end.');
    }
    if (session.endedAt != null) {
      throw StateError('This attendance session has already ended.');
    }

    final endedSession = await _db.endSession(session.id);
    final records = await _db.getSessionRecords(session.id);
    final pendingCount = await _db.getPendingSyncCount();
    _setState((current) => current.copyWith(
          activeSession: endedSession,
          recordsByStudentId: {
            for (final record in records) record.studentId: record,
          },
          pendingSyncCount: pendingCount,
        ));
    _releaseFaceTemplates();
    return syncNow();
  }

  /// Verifies a captured embedding against the tapped student's template and
  /// writes attendance. Failed comparisons count toward the 3-strikes rule;
  /// missing enrollment and malformed samples do not.
  Future<FaceCheckInResult> checkInStudentWithFaceMatch({
    required Student student,
    required List<double> liveEmbedding,
  }) async {
    final session = state.activeSession;
    final lecture = state.activeLecture;
    if (session == null || lecture == null) {
      return const FaceCheckInResult(
        verified: false,
        failureCode: 'no_session',
        message: 'No active lecture session.',
      );
    }
    if (session.endedAt != null) {
      return const FaceCheckInResult(
        verified: false,
        failureCode: 'session_ended',
        message: 'This attendance session has already ended.',
      );
    }

    final attempts = _faceAttempts.statusFor(student.id);
    if (attempts.lockedOut) {
      return FaceCheckInResult(
        verified: false,
        failureCode: 'cooldown',
        message:
            'Too many failed face checks. Ask your lecturer to verify you.',
        attemptsRemaining: 0,
        cooldownRemaining: attempts.cooldownRemaining,
      );
    }

    final existing = state.recordsByStudentId[student.id];
    if (existing != null && existing.status != AttendanceStatus.absent) {
      return FaceCheckInResult(
        verified: false,
        alreadyCheckedIn: true,
        failureCode: 'already_checked_in',
        message:
            '${student.displayName} already has a record for this session.',
        score: existing.matchScore,
      );
    }

    final template = _faceTemplates.templateFor(student.id);
    if (template == null) {
      return FaceCheckInResult(
        verified: false,
        failureCode: 'not_enrolled',
        message:
            '${student.displayName} has no enrolled face template on this device.',
        attemptsRemaining: attempts.attemptsRemaining,
      );
    }

    final FaceMatchDecision decision;
    try {
      decision = _faceMatching.verify1to1(
        liveEmbedding: liveEmbedding,
        templateEmbedding: template.embedding,
      );
    } on ArgumentError {
      return FaceCheckInResult(
        verified: false,
        failureCode: 'invalid_sample',
        message: 'The camera sample could not be compared. Try again.',
        attemptsRemaining: attempts.attemptsRemaining,
      );
    }
    if (!decision.accepted) {
      final failure = _faceAttempts.registerFailure(student.id);
      await _db.saveFaceAttemptState(
        studentId: student.id,
        failedAttempts: failure.failedAttempts,
        lockedUntil: failure.lockedUntil,
      );
      final remaining = failure.attemptsRemaining;
      final message = failure.lockedOut
          ? 'Face did not match. Ask your lecturer to verify you.'
          : 'Face did not match. $remaining attempt${remaining == 1 ? '' : 's'} left.';
      return FaceCheckInResult(
        verified: false,
        failureCode: 'no_match',
        message: message,
        score: decision.score,
        attemptsRemaining: remaining,
        cooldownRemaining: failure.lockedOut ? failure.cooldownRemaining : null,
      );
    }

    _faceAttempts.registerSuccess(student.id);
    await _db.deleteFaceAttemptState(student.id);
    final now = DateTime.now();
    final elapsedMinutes = now.difference(session.startedAt).inMinutes;
    final status = elapsedMinutes > lecture.lateGraceMinutes
        ? AttendanceStatus.late
        : AttendanceStatus.present;

    final record = AttendanceRecord(
      id: existing?.id ??
          deterministicAttendanceRecordId(session.id, student.id),
      sessionId: session.id,
      lectureId: lecture.id,
      studentId: student.id,
      status: status,
      checkedInAt: now,
      biometricVerified: true,
      biometricMethod: 'face_match',
      identityMethod: 'face_match',
      matchScore: decision.score,
      syncStatus: SyncStatus.pending,
      deviceRecordedAt: now,
    );

    await _db.upsertAttendanceRecord(record);
    final pendingCount = await _db.getPendingSyncCount();

    _setState((current) => current.copyWith(
          recordsByStudentId: {
            ...current.recordsByStudentId,
            student.id: record,
          },
          pendingSyncCount: pendingCount,
        ));
    _syncEngine.scheduleDebouncedSync();

    return FaceCheckInResult(
      verified: true,
      message: '${student.displayName} checked in.',
      score: decision.score,
      attemptsRemaining: _faceAttempts.statusFor(student.id).attemptsRemaining,
    );
  }

  /// Optional 1:N quick scan. Returns an explicit rejection when the scan is
  /// ambiguous so the Invigilator UI can fall back to tapping a name.
  Future<FaceQuickScanResult> identifyStudentByFace({
    required List<double> liveEmbedding,
    bool checkInIfMatched = true,
  }) async {
    if (state.activeSession == null || state.activeLecture == null) {
      return const FaceQuickScanResult(
        rejectionReason: 'No active lecture session.',
      );
    }
    final identification = _faceMatching.identify(
      liveEmbedding: liveEmbedding,
      templates: _faceTemplates.all,
    );
    if (!identification.accepted || identification.bestMatch == null) {
      return FaceQuickScanResult(
        identification: identification,
        rejectionReason: identification.rejectionReason ??
            'The face was not recognized confidently.',
      );
    }
    Student? student;
    for (final candidate in state.roster) {
      if (candidate.id == identification.bestMatch!.studentId) {
        student = candidate;
        break;
      }
    }
    if (student == null) {
      return FaceQuickScanResult(
        identification: identification,
        rejectionReason: 'The matched student is not in this roster.',
      );
    }
    final checkIn = checkInIfMatched
        ? await checkInStudentWithFaceMatch(
            student: student,
            liveEmbedding: liveEmbedding,
          )
        : null;
    return FaceQuickScanResult(
      identification: identification,
      student: student,
      checkIn: checkIn,
    );
  }

  /// True when a decrypted template for this student is available to the
  /// current Pass Mode session.
  bool hasFaceTemplateFor(Student student) =>
      _faceTemplates.templateFor(student.id) != null;

  /// Chooses how one student's tap should be handled under the current
  /// device identity mode.
  ///
  /// Face-preferred falls back to lecturer attestation when the model or that
  /// student's template is unavailable. Face-required only uses the PIN
  /// override path when the model itself is missing, because no camera-based
  /// identity check can run at all.
  IdentityCheckInPath identityCheckInPathFor(Student student) {
    if (state.identityMode == IdentityMode.teacherAttested) {
      return IdentityCheckInPath.teacherAttestation;
    }
    if (!state.faceModelInstalled) {
      return state.identityMode == IdentityMode.faceRequired
          ? IdentityCheckInPath.lecturerPinOverride
          : IdentityCheckInPath.teacherAttestation;
    }
    if (state.identityMode == IdentityMode.facePreferred &&
        !hasFaceTemplateFor(student)) {
      return IdentityCheckInPath.teacherAttestation;
    }
    return IdentityCheckInPath.faceVerification;
  }

  /// Records a lecturer-attested check-in with no face data or camera use.
  Future<AttendanceStatus> teacherAttestStudent({
    required Student student,
    required String reason,
  }) async {
    final session = state.activeSession;
    final lecture = state.activeLecture;
    if (session == null || lecture == null || session.endedAt != null) {
      throw StateError('There is no active attendance session.');
    }
    final elapsedMinutes =
        DateTime.now().difference(session.startedAt).inMinutes;
    final status = elapsedMinutes > lecture.lateGraceMinutes
        ? AttendanceStatus.late
        : AttendanceStatus.present;
    await teacherOverrideStatus(
      student: student,
      status: status,
      identityMethod: 'manual',
      reason: reason,
    );
    return status;
  }

  Future<void> teacherOverrideStatus({
    required Student student,
    required AttendanceStatus status,
    String identityMethod = 'manual',
    String? reason,
  }) async {
    final session = state.activeSession;
    final lecture = state.activeLecture;
    if (session == null || lecture == null || session.endedAt != null) {
      throw StateError('There is no active attendance session.');
    }
    if (!const {
      'teacher_pin_override',
      'manual',
    }.contains(identityMethod)) {
      throw ArgumentError.value(
        identityMethod,
        'identityMethod',
        'must be teacher_pin_override or manual',
      );
    }

    final existing = state.recordsByStudentId[student.id];
    final normalizedReason = reason?.trim();
    // Every lecturer action is an identity assertion. Keep the metadata
    // auditable even for Present/Late, including when it replaces a record.
    if (normalizedReason == null || normalizedReason.isEmpty) {
      throw ArgumentError(
          'A reason is required for lecturer attendance changes.');
    }
    final overrideBy = _currentUserId();
    if (overrideBy == null) {
      throw StateError('Sign in before recording a teacher override.');
    }
    final now = DateTime.now();

    final record = AttendanceRecord(
      id: existing?.id ??
          deterministicAttendanceRecordId(session.id, student.id),
      sessionId: session.id,
      lectureId: lecture.id,
      studentId: student.id,
      status: status,
      checkedInAt:
          status == AttendanceStatus.present || status == AttendanceStatus.late
              ? (existing?.checkedInAt ?? now)
              : null,
      biometricVerified: existing?.biometricVerified ?? false,
      biometricMethod: 'manual_override',
      identityMethod: identityMethod,
      overrideReason: normalizedReason,
      overrideBy: overrideBy,
      syncStatus: SyncStatus.pending,
      deviceRecordedAt: now,
    );

    await _db.upsertAttendanceRecord(record);
    final pendingCount = await _db.getPendingSyncCount();

    _setState((current) => current.copyWith(
          recordsByStudentId: {
            ...current.recordsByStudentId,
            student.id: record,
          },
          pendingSyncCount: pendingCount,
        ));
    _syncEngine.scheduleDebouncedSync();
  }

  Future<void> setQuickScanEnabled(bool enabled) async {
    final settings = await _db.getPassModeSettings();
    final updated = settings.copyWith(quickScanEnabled: enabled);
    await _db.savePassModeSettings(updated);
    _setState((current) => current.copyWith(quickScanEnabled: enabled));
  }

  /// Persists the device's identity mode. The UI asks for the lecturer PIN
  /// before calling this; face modes are refused when the model is missing.
  Future<void> setIdentityMode(IdentityMode mode) async {
    if (mode.usesFace && !state.faceModelInstalled) {
      throw StateError(
        'Face identity modes are unavailable because the face model file is '
        'not installed on this device.',
      );
    }
    final settings = await _db.getPassModeSettings();
    final updated = settings.copyWith(identityMode: mode);
    await _db.savePassModeSettings(updated);
    _setState((current) => current.copyWith(identityMode: mode));
  }

  Future<void> setTeacherDeviceCheckOnExit(bool enabled) async {
    final settings = await _db.getPassModeSettings();
    final updated = settings.copyWith(teacherDeviceCheckOnExit: enabled);
    await _db.savePassModeSettings(updated);
    _setState(
      (current) => current.copyWith(teacherDeviceCheckOnExit: enabled),
    );
  }

  Future<SyncResult> syncNow() async {
    _setState((current) => current.copyWith(isSyncing: true));
    final result = await _syncEngine.syncPendingRecords(
      onBatchProgress: (progress) {
        _setState((current) => current.copyWith(
              isSyncing: true,
              syncProgress: progress,
              pendingSyncCount: progress.totalQueued - progress.uploadedCount,
            ));
      },
    );
    final pendingCount = await _db.getPendingSyncCount();
    _setState((current) => current.copyWith(
          isSyncing: false,
          pendingSyncCount: pendingCount,
          networkTransport: result.transport,
          clearSyncProgress: true,
        ));
    return result;
  }
}

final lectureSessionProvider =
    StateNotifierProvider<LectureSessionNotifier, SessionState>((ref) {
  return LectureSessionNotifier(
    ref.watch(localDatabaseProvider),
    ref.watch(biometricServiceProvider),
    ref.watch(syncEngineProvider),
  );
});
