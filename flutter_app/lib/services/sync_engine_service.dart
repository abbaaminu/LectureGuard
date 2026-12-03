import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/attendance_models.dart';
import 'face_template_cache.dart';
import 'local_database_service.dart';

enum NetworkTransport { offline, wifi, mobile, ethernet }

class SyncProgress {
  final int uploadedCount;
  final int totalQueued;
  final int currentBatch;
  final int totalBatches;
  final NetworkTransport transport;

  const SyncProgress({
    required this.uploadedCount,
    required this.totalQueued,
    required this.currentBatch,
    required this.totalBatches,
    required this.transport,
  });
}

class SyncResult {
  final int uploadedCount;
  final int remainingPendingCount;
  final int batchesCompleted;
  final bool success;
  final NetworkTransport transport;
  final String? error;

  /// A non-fatal user-facing warning, for example that the school key was
  /// rotated and affected students must enrol their faces again.
  final String? notice;

  const SyncResult({
    required this.uploadedCount,
    required this.remainingPendingCount,
    required this.batchesCompleted,
    required this.success,
    required this.transport,
    this.error,
    this.notice,
  });
}

class SyncEngineService {
  static const int batchChunkSize = 50;
  static const int maxChunkRetries = 3;
  static const Duration syncInterval = Duration(seconds: 60);
  static const Duration _reachabilityTimeout = Duration(seconds: 5);

  final LocalDatabaseService _localDb;
  final SupabaseClient _supabase;
  final Connectivity _connectivity;
  final Stream<List<ConnectivityResult>>? _connectivityChanges;
  final Future<List<ConnectivityResult>> Function()? _connectivityCheck;
  final Future<bool> Function()? _reachabilityCheck;
  final Duration Function(int attempt) _retryDelay;
  final String? Function()? _currentUserIdOverride;
  final HttpClient _httpClient = HttpClient()
    ..connectionTimeout = _reachabilityTimeout;

  StreamSubscription<List<ConnectivityResult>>? _connectivitySub;
  Timer? _periodicSyncTimer;
  Timer? _debouncedSyncTimer;
  bool _isSyncing = false;
  bool _syncRequestedWhileBusy = false;
  bool _disposed = false;
  String? _faceTemplateNotice;
  void Function(SyncResult result)? _onAutoSyncComplete;

  SyncEngineService(
    this._localDb,
    this._supabase, {
    Connectivity? connectivity,
    Stream<List<ConnectivityResult>>? connectivityChanges,
    Future<List<ConnectivityResult>> Function()? connectivityCheck,
    Future<bool> Function()? reachabilityCheck,
    Duration Function(int attempt)? retryDelay,
    String? Function()? currentUserId,
  })  : _connectivity = connectivity ?? Connectivity(),
        _connectivityChanges = connectivityChanges,
        _connectivityCheck = connectivityCheck,
        _reachabilityCheck = reachabilityCheck,
        _currentUserIdOverride = currentUserId,
        _retryDelay = retryDelay ??
            ((attempt) => Duration(milliseconds: 500 * attempt * attempt));

  String? get _currentUserId {
    final override = _currentUserIdOverride;
    if (override != null) return override();
    try {
      return _supabase.auth.currentUser?.id;
    } catch (_) {
      return null;
    }
  }

  /// Triggers sync over Wi-Fi, mobile data, and Ethernet.
  void startAutoSyncListener({
    void Function(NetworkTransport transport)? onConnectivityChanged,
    void Function(SyncProgress progress)? onBatchProgress,
    void Function(SyncResult result)? onSyncComplete,
  }) {
    if (_disposed) return;
    _onAutoSyncComplete = onSyncComplete;
    _connectivitySub?.cancel();
    _connectivitySub =
        (_connectivityChanges ?? _connectivity.onConnectivityChanged)
            .listen((results) async {
      if (_disposed) return;
      final transport = _resolveTransport(results);
      onConnectivityChanged?.call(transport);
      final result = await syncPendingRecords(onBatchProgress: onBatchProgress);
      if (!_disposed) onSyncComplete?.call(result);
    });
    unawaited(_refreshPendingTimer());
    unawaited(
      syncPendingRecords(onBatchProgress: onBatchProgress).then((result) {
        if (!_disposed) onSyncComplete?.call(result);
      }),
    );
  }

  NetworkTransport _resolveTransport(List<ConnectivityResult> results) {
    if (results.contains(ConnectivityResult.wifi)) {
      return NetworkTransport.wifi;
    }
    if (results.contains(ConnectivityResult.ethernet)) {
      return NetworkTransport.ethernet;
    }
    if (results.contains(ConnectivityResult.mobile)) {
      return NetworkTransport.mobile;
    }
    if (results.contains(ConnectivityResult.vpn)) {
      return NetworkTransport.mobile;
    }
    return NetworkTransport.offline;
  }

  Future<NetworkTransport> currentTransport() async {
    final results =
        await (_connectivityCheck?.call() ?? _connectivity.checkConnectivity());
    return _resolveTransport(results);
  }

  Future<bool> isOnline() async {
    return (await currentTransport()) != NetworkTransport.offline;
  }

  void scheduleDebouncedSync({
    Duration delay = const Duration(seconds: 2),
  }) {
    if (_disposed) return;
    _debouncedSyncTimer?.cancel();
    _debouncedSyncTimer = Timer(delay, () {
      if (!_disposed) unawaited(syncPendingRecords());
    });
  }

  /// Uploads pending SQLite rows in 50-row chunks, with sessions before records.
  Future<SyncResult> syncPendingRecords({
    void Function(SyncProgress progress)? onBatchProgress,
  }) async {
    final transport = await currentTransport();
    if (_disposed) {
      return SyncResult(
        uploadedCount: 0,
        remainingPendingCount: await _localDb.getPendingSyncCount(),
        batchesCompleted: 0,
        success: false,
        transport: transport,
        error: 'Sync engine has been disposed.',
      );
    }
    if (_isSyncing) {
      _syncRequestedWhileBusy = true;
      return SyncResult(
        uploadedCount: 0,
        remainingPendingCount: await _localDb.getPendingSyncCount(),
        batchesCompleted: 0,
        success: false,
        transport: transport,
        error: 'A sync is already in progress.',
      );
    }

    _isSyncing = true;
    var totalUploaded = 0;
    var batchesCompleted = 0;
    final errors = <String>[];

    try {
      if (transport == NetworkTransport.offline) {
        return SyncResult(
          uploadedCount: 0,
          remainingPendingCount: await _localDb.getPendingSyncCount(),
          batchesCompleted: 0,
          success: false,
          transport: NetworkTransport.offline,
          error: 'Device offline; attendance remains queued locally.',
        );
      }
      if (!await _hasReachability()) {
        return SyncResult(
          uploadedCount: 0,
          remainingPendingCount: await _localDb.getPendingSyncCount(),
          batchesCompleted: 0,
          success: false,
          transport: transport,
          error: 'Supabase is unreachable; attendance remains queued locally.',
        );
      }

      final teacherId = _currentUserId;
      if (teacherId != null) {
        errors.addAll(await syncPendingTeacherEnrollments(teacherId));
        // Consents, revocations, and templates are uploaded before any
        // attendance record in this pass.
        errors.addAll(await syncPendingFaceIdentityData(teacherId));
        // Pull the latest templates (or a withdrawal/purge tombstone) for
        // rosters already cached on this device.
        errors.addAll(await syncFacePrivacyForTeacher(teacherId));
      }

      final pendingSessions = await _localDb.getPendingSyncSessions();
      for (var i = 0; i < pendingSessions.length; i += batchChunkSize) {
        if (await currentTransport() == NetworkTransport.offline ||
            !await _hasReachability()) {
          errors.add('Connection lost before the next session batch.');
          break;
        }
        final chunk = pendingSessions.skip(i).take(batchChunkSize).toList();
        try {
          await _upsertChunkWithRetry(
            'attendance_sessions',
            chunk.map((session) => session.toSupabasePayload()).toList(),
            'id',
          );
          await _localDb
              .markSessionsSynced(chunk.map((session) => session.id).toList());
          batchesCompleted++;
        } catch (error) {
          final message = error.toString();
          await _localDb.markSessionsFailed(
            chunk.map((session) => session.id).toList(),
            message,
          );
          errors.add('attendance_sessions batch failed: $message');
        }
      }

      final pending = await _localDb.getPendingSyncRecords();
      final totalQueued = await _localDb.getPendingSyncCount();
      final totalBatches = (pending.length / batchChunkSize).ceil();
      for (var i = 0; i < pending.length; i += batchChunkSize) {
        final activeTransport = await currentTransport();
        if (activeTransport == NetworkTransport.offline ||
            !await _hasReachability()) {
          errors.add('Connection lost before the next attendance batch.');
          break;
        }

        final chunk = pending.skip(i).take(batchChunkSize).toList();
        final chunkIndex = (i ~/ batchChunkSize) + 1;
        try {
          await _upsertChunkWithRetry(
            'attendance_records',
            chunk.map((record) => record.toSupabasePayload()).toList(),
            // Records carry the deterministic (session, student) id, so the
            // conflict target is the primary key. Upserting on the natural key
            // instead used to leave the local and cloud ids out of step.
            'id',
          );
          totalUploaded += await _localDb.markRecordsSynced(chunk);
        } catch (error) {
          final message = error.toString();
          await _localDb.markRecordsFailed(chunk, message);
          errors.add('attendance_records batch $chunkIndex failed: $message');
        }

        batchesCompleted++;
        if (!_disposed) {
          onBatchProgress?.call(
            SyncProgress(
              uploadedCount: totalUploaded,
              totalQueued: totalQueued,
              currentBatch: chunkIndex,
              totalBatches: totalBatches,
              transport: activeTransport,
            ),
          );
        }
      }

      await _localDb.prepareEndedSessionsForSubmission();
      final submissionUpdates =
          await _localDb.getPendingSessionSubmissionUpdates();
      if (submissionUpdates.isNotEmpty) {
        if (await currentTransport() == NetworkTransport.offline ||
            !await _hasReachability()) {
          errors.add('Connection lost before session submission updates.');
        } else {
          for (final update in submissionUpdates) {
            final sessionId = update['id'] as String;
            final submittedAt = update['submitted_to_cloud_at'] as String;
            try {
              final response = await _supabase
                  .from('attendance_sessions')
                  .update({'submitted_to_cloud_at': submittedAt})
                  .eq('id', sessionId)
                  .select('id')
                  .maybeSingle()
                  .timeout(const Duration(seconds: 15));
              if (response == null || response['id'] != sessionId) {
                throw StateError(
                  'The cloud did not confirm the session submission update.',
                );
              }
              final markedCount = await _localDb.markSessionSubmissionSynced(
                sessionId,
                submittedAt,
              );
              if (markedCount != 1) {
                throw StateError(
                  'The local session submission changed before its cloud acknowledgement.',
                );
              }
            } catch (error) {
              final message = 'Session submission update failed: $error';
              await _localDb.markSessionsFailed([sessionId], message);
              errors.add(message);
            }
          }
        }
      }

      if (teacherId != null) {
        errors.addAll(
          await syncPendingLectureTimetableUpdates(teacherId),
        );
      }

      final remaining = await _localDb.getPendingSyncCount();
      final pendingWork = await _getPendingSyncWorkCount();
      return SyncResult(
        uploadedCount: totalUploaded,
        remainingPendingCount: remaining,
        batchesCompleted: batchesCompleted,
        success: pendingWork == 0 && errors.isEmpty,
        transport: transport,
        error: errors.isEmpty ? null : errors.join('; '),
        notice: _takeFaceTemplateNotice(),
      );
    } catch (error) {
      final remaining = await _localDb.getPendingSyncCount();
      return SyncResult(
        uploadedCount: totalUploaded,
        remainingPendingCount: remaining,
        batchesCompleted: batchesCompleted,
        success: false,
        transport: transport,
        error: 'Sync paused after $batchesCompleted batches: $error',
      );
    } finally {
      _isSyncing = false;
      await _refreshPendingTimer();
      if (!_disposed && _syncRequestedWhileBusy) {
        _syncRequestedWhileBusy = false;
        unawaited(
          syncPendingRecords(onBatchProgress: onBatchProgress).then((result) {
            if (!_disposed) _onAutoSyncComplete?.call(result);
          }),
        );
      }
    }
  }

  Future<bool> _hasReachability() async {
    final check = _reachabilityCheck;
    if (check != null) return check();

    try {
      final request = await _httpClient
          .getUrl(Uri.parse(_supabase.rest.url))
          .timeout(_reachabilityTimeout);
      final response = await request.close().timeout(_reachabilityTimeout);
      await response.drain<void>();
      return response.statusCode >= 200 && response.statusCode < 500;
    } on SocketException {
      return false;
    } on TimeoutException {
      return false;
    } on HttpException {
      return false;
    }
  }

  Future<void> _upsertChunkWithRetry(
    String table,
    List<Map<String, dynamic>> payload,
    String onConflict,
  ) async {
    Object? lastError;
    for (var attempt = 1; attempt <= maxChunkRetries; attempt++) {
      try {
        await _supabase
            .from(table)
            .upsert(payload, onConflict: onConflict)
            .timeout(const Duration(seconds: 15));
        return;
      } catch (error) {
        lastError = error;
        if (attempt < maxChunkRetries) {
          await Future.delayed(_retryDelay(attempt));
        }
      }
    }
    throw lastError ?? StateError('Failed to upsert batch chunk.');
  }

  Future<List<String>> syncPendingLectureTimetableUpdates(
    String teacherId,
  ) async {
    final errors = <String>[];
    final pending = await _localDb.getPendingLectureTimetableEdits(teacherId);
    for (final lecture in pending) {
      if (lecture.teacherId != teacherId) continue;
      if (await currentTransport() == NetworkTransport.offline ||
          !await _hasReachability()) {
        errors.add('Connection lost before lecture timetable updates.');
        break;
      }
      try {
        final response = await _supabase
            .from('lectures')
            .update({
              'room_number': lecture.roomNumber,
              'period_number': lecture.periodNumber,
              'academic_term': lecture.academicTerm,
              'late_grace_minutes': lecture.lateGraceMinutes,
            })
            .eq('id', lecture.id)
            .eq('teacher_id', teacherId)
            .select('id')
            .maybeSingle()
            .timeout(const Duration(seconds: 15));
        if (response == null || response['id'] != lecture.id) {
          throw StateError(
            'The cloud did not confirm the timetable update for ${lecture.id}.',
          );
        }
        await _localDb.clearPendingLectureTimetableEdit(lecture.id);
      } catch (error) {
        errors.add('Lecture ${lecture.id} timetable update failed: $error');
      }
    }
    await _refreshPendingTimer();
    return errors;
  }

  Future<List<String>> syncPendingTeacherEnrollments(String teacherId) async {
    final errors = <String>[];
    final pending = await _localDb.getPendingTeacherEnrollments(teacherId);
    for (final enrollment in pending) {
      final lectureId = enrollment['lecture_id'] as String;
      final studentId = enrollment['student_id'] as String;
      if (await currentTransport() == NetworkTransport.offline ||
          !await _hasReachability()) {
        errors.add('Connection lost before teacher student enrollment sync.');
        break;
      }

      try {
        final result = await _supabase.rpc(
          'teacher_enroll_student',
          params: {
            'p_lecture_id': lectureId,
            'p_student_id': studentId,
            'p_student_code': enrollment['student_code'],
            'p_first_name': enrollment['first_name'],
            'p_last_name': enrollment['last_name'],
          },
        ).timeout(const Duration(seconds: 15));
        if (result == null || result.toString().isEmpty) {
          throw StateError('The cloud did not confirm the student enrollment.');
        }
        final canonicalId = result.toString();
        final row = await _supabase
            .from('students')
            .select(
              'id, student_code, first_name, last_name, grade_level, homeroom',
            )
            .eq('id', canonicalId)
            .single()
            .timeout(const Duration(seconds: 15));
        await _localDb.acknowledgeTeacherEnrollment(
          lectureId: lectureId,
          pendingStudentId: studentId,
          canonicalStudent: Student.fromMap(row),
        );
      } catch (error) {
        final message =
            'Student ${enrollment['student_code']} enrollment failed: $error';
        await _localDb.markTeacherEnrollmentSyncError(
          lectureId: lectureId,
          studentId: studentId,
          error: message,
        );
        errors.add(message);
      }
    }
    await _refreshPendingTimer();
    return errors;
  }

  // Face identity upload/download methods are implemented below.
  /// Uploads consent records first, then template revocations, then templates.
  ///
  /// Each phase is independently isolated and paged in [batchChunkSize] rows,
  /// so one poisoned record cannot stop the later phases or attendance upload.
  /// Attendance records are uploaded by [syncPendingRecords] after this method
  /// returns, which preserves consent -> template -> attendance ordering.
  Future<List<String>> syncPendingFaceIdentityData(String teacherId) async {
    final errors = <String>[];
    final pending = await _localDb.getPendingFaceIdentitySync(limit: 1);
    if (pending.isEmpty) return errors;
    try {
      await _ensureSchoolFaceTemplateKey();
    } catch (error) {
      return ['Face-template key sync failed: $error'];
    }

    for (final phase in const ['consent', 'revoke', 'template']) {
      var processed = 0;
      while (processed < 2000) {
        if (await currentTransport() == NetworkTransport.offline ||
            !await _hasReachability()) {
          errors.add('Connection lost before the next $phase batch.');
          break;
        }
        final operations = await _localDb.getPendingFaceIdentitySync(
          limit: batchChunkSize,
          operations: {phase},
        );
        if (operations.isEmpty) break;
        var acknowledged = 0;
        for (final operation in operations) {
          final operationId = operation['id'] as String;
          try {
            await _uploadFaceIdentityOperation(
              teacherId: teacherId,
              operation: operation,
            );
            await _localDb.acknowledgeFaceIdentitySync(operationId);
            acknowledged += 1;
          } catch (error) {
            final message = 'Face identity $phase sync failed: $error';
            await _localDb.markFaceIdentitySyncError(
              operationId: operationId,
              error: message,
            );
            errors.add(message);
          }
        }
        processed += operations.length;
        if (acknowledged == 0) break;
      }
    }
    return errors;
  }

  Future<void> _uploadFaceIdentityOperation({
    required String teacherId,
    required Map<String, Object?> operation,
  }) async {
    final type = operation['operation'] as String;
    switch (type) {
      case 'consent':
        await _uploadConsent(operation['consent_id'] as String);
      case 'revoke':
        await _supabase.rpc(
          'teacher_revoke_student_face_templates',
          params: {'p_student_id': operation['student_id']},
        ).timeout(const Duration(seconds: 15));
      case 'template':
        await _uploadFaceTemplate(
          teacherId,
          operation['template_id'] as String,
        );
      default:
        throw StateError('Unsupported face identity sync operation: $type');
    }
  }

  Future<void> _uploadConsent(String consentId) async {
    final consent = await _localDb.getBiometricConsent(consentId);
    if (consent == null) {
      throw StateError('The queued consent record is no longer available.');
    }
    final existing = await _supabase
        .from('student_biometric_consents')
        .select('id')
        .eq('id', consent.id)
        .maybeSingle()
        .timeout(const Duration(seconds: 15));
    if (consent.withdrawnAt != null) {
      if (existing == null) {
        await _supabase.from('student_biometric_consents').insert({
          'id': consent.id,
          'student_id': consent.studentId,
          'consent_given_by': consent.consentGivenBy,
          'consent_type': consent.consentType,
          'consented_at': consent.consentedAt.toUtc().toIso8601String(),
          'withdrawn_at': consent.withdrawnAt!.toUtc().toIso8601String(),
        }).timeout(const Duration(seconds: 15));
      }
      // Also record the server-side audit entry. The row is already withdrawn,
      // so this is a no-op update when the insert above supplied withdrawn_at.
      await _supabase.rpc(
        'teacher_withdraw_student_biometric_consent',
        params: {'p_student_id': consent.studentId},
      ).timeout(const Duration(seconds: 15));
      return;
    }
    if (existing == null) {
      await _supabase.from('student_biometric_consents').insert({
        'id': consent.id,
        'student_id': consent.studentId,
        'consent_given_by': consent.consentGivenBy,
        'consent_type': consent.consentType,
        'consented_at': consent.consentedAt.toUtc().toIso8601String(),
      }).timeout(const Duration(seconds: 15));
    }
  }

  Future<void> _uploadFaceTemplate(String teacherId, String templateId) async {
    final template = await _localDb.getFaceTemplate(templateId);
    if (template == null) {
      throw StateError('The queued face template is no longer available.');
    }
    if (!await _localDb.teacherCanManageStudent(
      teacherId,
      template.studentId,
    )) {
      throw StateError(
        'The student is not in one of this teacher\'s assigned lectures.',
      );
    }
    final consents = await _localDb.getBiometricConsents(template.studentId);
    if (!consents.any((consent) => consent.withdrawnAt == null)) {
      throw StateError('An active biometric consent is required.');
    }
    final existing = await _supabase
        .from('student_face_templates')
        .select('id')
        .eq('id', template.id)
        .maybeSingle()
        .timeout(const Duration(seconds: 15));
    if (existing != null) return;

    final envelope = <int>[
      76,
      71,
      69,
      49,
      ...template.encryptionNonce,
      ...template.encryptionMac,
      ...template.encryptedEmbedding,
    ];
    try {
      await _supabase.from('student_face_templates').insert({
        'id': template.id,
        'student_id': template.studentId,
        // JSON encodes the backslash; PostgREST receives \x<hex>.
        'embedding': '\\x${_hex(envelope)}',
        'model_version': template.modelVersion,
        'quality_score': template.qualityScore,
        'created_by': template.createdBy ?? teacherId,
        'created_at': template.createdAt.toUtc().toIso8601String(),
      }).timeout(const Duration(seconds: 15));
    } finally {
      envelope.fillRange(0, envelope.length, 0);
    }
  }

  /// Downloads templates for a cached roster and removes local rows whose
  /// consent was withdrawn or purged on another device/admin session.
  Future<List<String>> downloadFaceTemplatesForRoster({
    required String lectureId,
    required List<String> studentIds,
  }) async {
    if (studentIds.isEmpty) return const [];
    if (await currentTransport() == NetworkTransport.offline ||
        !await _hasReachability()) {
      return const ['Face templates are not downloaded while offline.'];
    }

    final errors = <String>[];
    try {
      await _ensureSchoolFaceTemplateKey();
    } catch (error) {
      return ['Face-template key sync failed: $error'];
    }

    try {
      final consentRows = await _supabase
          .from('student_biometric_consents')
          .select('student_id, withdrawn_at')
          .inFilter('student_id', studentIds)
          .timeout(const Duration(seconds: 15));
      final activeConsentStudentIds = <String>{
        for (final row in consentRows)
          if (row['withdrawn_at'] == null) row['student_id'] as String,
      };

      for (final studentId in studentIds) {
        if (activeConsentStudentIds.contains(studentId)) continue;
        await _localDb.purgeFaceDataLocally(studentId);
      }
      if (activeConsentStudentIds.isEmpty) return errors;

      final templateRows = await _supabase
          .from('student_face_templates')
          .select(
            'id, student_id, embedding, model_version, quality_score, '
            'created_by, created_at, revoked_at',
          )
          .inFilter('student_id', activeConsentStudentIds.toList())
          .timeout(const Duration(seconds: 15));

      for (final row in templateRows) {
        if (row['revoked_at'] != null) continue;
        final studentId = row['student_id'] as String;
        if (await _localDb.hasPendingFaceTemplateSync(studentId)) continue;
        try {
          final template = _faceTemplateFromServerRow(row);
          if (template.modelVersion != faceEmbeddingModelVersion) continue;
          await _localDb.saveDownloadedFaceTemplate(template);
        } catch (error) {
          errors.add('Face template download failed for $studentId: $error');
        }
      }
    } catch (error) {
      errors
          .add('Face template download failed for lecture $lectureId: $error');
    }
    return errors;
  }

  /// Called from the sync loop so a roster cached on this device also adopts
  /// admin withdrawals/purges performed on another device.
  Future<List<String>> syncFacePrivacyForTeacher(String teacherId) async {
    final studentIds =
        await _localDb.getAssignedStudentIdsForTeacher(teacherId);
    if (studentIds.isEmpty) return const [];
    return downloadFaceTemplatesForRoster(
      lectureId: 'assigned-rosters',
      studentIds: studentIds,
    );
  }

  Future<void> _ensureSchoolFaceTemplateKey() async {
    final localKey = await _localDb.getFaceTemplateKey();
    final canonical = await _supabase.rpc(
      'ensure_school_face_template_key',
      params: {'p_key': localKey},
    ).timeout(const Duration(seconds: 15));
    if (canonical is! String || canonical.isEmpty) {
      throw StateError('The school did not return a face-template key.');
    }
    if (canonical == localKey) return;

    final rotatedAt = await _supabase
        .rpc(
          'school_face_template_key_rotated_at',
        )
        .timeout(const Duration(seconds: 15));
    if (rotatedAt != null) {
      final result =
          await _localDb.handleSchoolFaceTemplateKeyRotation(canonical);
      if (result.needsReEnrolment) {
        _faceTemplateNotice = 'The school face-template key was rotated. '
            '${result.affectedStudentCount} student(s) must re-enrol their face.';
      }
      return;
    }

    // No administrator rotation: this is the first device adopting the school
    // key, so existing local templates can be re-encrypted safely.
    await _localDb.adoptFaceTemplateKey(canonical);
  }

  String? _takeFaceTemplateNotice() {
    final notice = _faceTemplateNotice;
    _faceTemplateNotice = null;
    return notice;
  }

  FaceTemplate _faceTemplateFromServerRow(Map<String, dynamic> row) {
    final envelope = _decodeBytea(row['embedding']);
    if (envelope.length < 4 + 12 + 16 + 1) {
      throw const FormatException('The downloaded face template is truncated.');
    }
    if (envelope[0] != 76 ||
        envelope[1] != 71 ||
        envelope[2] != 69 ||
        envelope[3] != 49) {
      throw const FormatException('The downloaded face template is invalid.');
    }
    return FaceTemplate(
      id: row['id'] as String,
      studentId: row['student_id'] as String,
      encryptionNonce: Uint8List.fromList(envelope.sublist(4, 16)),
      encryptionMac: Uint8List.fromList(envelope.sublist(16, 32)),
      encryptedEmbedding: Uint8List.fromList(envelope.sublist(32)),
      modelVersion: row['model_version'] as String,
      qualityScore: (row['quality_score'] as num?)?.toDouble(),
      createdBy: row['created_by'] as String?,
      createdAt: DateTime.parse(row['created_at'] as String).toUtc(),
    );
  }

  Uint8List _decodeBytea(Object? value) {
    if (value is List<int>) return Uint8List.fromList(value);
    if (value is! String || value.isEmpty) {
      throw const FormatException('The downloaded face template has no bytes.');
    }
    final text = value.startsWith('\\\\x')
        ? value.substring(3)
        : value.startsWith('\\x')
            ? value.substring(2)
            : value;
    if (RegExp(r'^[0-9a-fA-F]+$').hasMatch(text) && text.length.isEven) {
      final output = Uint8List(text.length ~/ 2);
      for (var index = 0; index < output.length; index++) {
        output[index] = int.parse(
          text.substring(index * 2, index * 2 + 2),
          radix: 16,
        );
      }
      return output;
    }
    try {
      return Uint8List.fromList(base64Decode(text));
    } on FormatException {
      throw const FormatException(
        'The downloaded face template is not valid bytea data.',
      );
    }
  }

  String _hex(List<int> bytes) =>
      bytes.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();

  Future<int> _getPendingSyncWorkCount() async {
    var pending = await _localDb.getPendingSyncWorkCount();
    final teacherId = _currentUserId;
    if (teacherId != null) {
      pending += await _localDb.getPendingLectureTimetableEditCount(teacherId);
    }
    return pending;
  }

  Future<void> _refreshPendingTimer() async {
    if (_disposed) return;
    final pendingCount = await _getPendingSyncWorkCount();
    if (_disposed) return;
    if (pendingCount > 0) {
      _periodicSyncTimer ??= Timer.periodic(syncInterval, (_) {
        if (!_disposed) unawaited(syncPendingRecords());
      });
    } else {
      _periodicSyncTimer?.cancel();
      _periodicSyncTimer = null;
    }
  }

  void dispose() {
    _disposed = true;
    _periodicSyncTimer?.cancel();
    _debouncedSyncTimer?.cancel();
    _httpClient.close(force: true);
    _connectivitySub?.cancel();
  }
}
