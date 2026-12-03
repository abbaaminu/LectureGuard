import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../models/attendance_models.dart';
import '../providers/lecture_guard_providers.dart';
import 'change_lecturer_pin_screen.dart';
import '../services/report_identity_labels.dart';
import '../services/face_verification_config.dart';
import '../services/sync_engine_service.dart';
import '../widgets/identity_mode_selector.dart';
import '../widgets/pin_exit_dialog.dart';
import '../widgets/teacher_override_dialog.dart';
import 'class_history_screen.dart';
import 'edit_lecture_timetable_dialog.dart';
import 'face_match_evaluation_screen.dart';
import 'lecture_picker_screen.dart';

class TeacherMonitorScreen extends ConsumerStatefulWidget {
  const TeacherMonitorScreen({super.key});

  @override
  ConsumerState<TeacherMonitorScreen> createState() =>
      _TeacherMonitorScreenState();
}

class _TeacherMonitorScreenState extends ConsumerState<TeacherMonitorScreen> {
  bool _loadingLectures = true;
  bool _startingSession = false;
  bool _checkingValidation = true;
  String? _loadError;
  String? _startValidationMessage;
  String? _launchValidationMessage;

  @override
  void initState() {
    super.initState();
    Future.microtask(_loadLectures);
  }

  Future<void> _loadLectures() async {
    try {
      await ref.read(lectureSessionProvider.notifier).loadTeacherLectures();
      if (!mounted) return;
      setState(() {
        _loadingLectures = false;
        _loadError = null;
      });
      await _refreshLocalValidation();
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loadingLectures = false;
        _loadError = 'Could not load assigned classes: $error';
      });
      await _refreshLocalValidation();
    }
  }

  Future<void> _chooseLecture() async {
    await Navigator.of(context).push(
      MaterialPageRoute(builder: (_) => const LecturePickerScreen()),
    );
    await _refreshLocalValidation();
  }

  Future<void> _refreshLocalValidation() async {
    final notifier = ref.read(lectureSessionProvider.notifier);
    if (mounted) setState(() => _checkingValidation = true);
    String? startMessage;
    String? launchMessage;
    try {
      startMessage = await notifier.validateStartSessionLocally();
      launchMessage = await notifier.validatePassModeLaunchLocally();
    } catch (error) {
      startMessage = 'Could not validate this course locally: $error';
      launchMessage = startMessage;
    }
    if (!mounted) return;
    setState(() {
      _startValidationMessage = startMessage;
      _launchValidationMessage = launchMessage;
      _checkingValidation = false;
    });
  }

  bool _validationRelevantStateChanged(
      SessionState? previous, SessionState next) {
    if (previous == null) return true;
    return previous.activeLecture != next.activeLecture ||
        previous.activeSession != next.activeSession ||
        previous.roster.length != next.roster.length;
  }

  Future<void> _editTimetable(Lecture lecture) async {
    final update = await showDialog<LectureTimetableUpdate>(
      context: context,
      builder: (_) => EditLectureTimetableDialog(lecture: lecture),
    );
    if (update == null) return;
    try {
      await ref
          .read(lectureSessionProvider.notifier)
          .updateTeacherLectureTimetable(
            lecture: lecture,
            roomNumber: update.roomNumber,
            periodNumber: update.periodNumber,
            academicTerm: update.academicTerm,
            lateGraceMinutes: update.lateGraceMinutes,
          );
      await _refreshLocalValidation();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Timetable updated.')),
        );
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not update timetable: $error')),
        );
      }
    }
  }

  Future<void> _startSession() async {
    final state = ref.read(lectureSessionProvider);
    final lecture = state.activeLecture;
    final notifier = ref.read(lectureSessionProvider.notifier);
    final validationMessage = await notifier.validateStartSessionLocally();
    if (validationMessage != null) {
      if (mounted) {
        setState(() => _startValidationMessage = validationMessage);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(validationMessage)),
        );
      }
      return;
    }
    if (lecture == null) return;
    setState(() => _startingSession = true);
    try {
      await notifier.startPassModeSession(
        lecture: lecture,
        students: state.roster,
      );
      if (mounted) {
        unawaited(_refreshLocalValidation());
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
              content: Text('Session ready. Launch Pass Mode when ready.')),
        );
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not start attendance: $error')),
        );
      }
    } finally {
      if (mounted) setState(() => _startingSession = false);
    }
  }

  Future<void> _launchPassMode() async {
    try {
      final notifier = ref.read(lectureSessionProvider.notifier);
      final validationMessage = await notifier.validatePassModeLaunchLocally();
      if (validationMessage != null) {
        if (mounted) {
          setState(() => _launchValidationMessage = validationMessage);
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(validationMessage)),
          );
        }
        return;
      }
      await notifier.lockPassMode();
    } catch (error) {
      if (mounted) {
        unawaited(_refreshLocalValidation());
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not launch Pass Mode: $error')),
        );
      }
    }
  }

  Future<void> _endSession() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('End attendance session?'),
        content: const Text(
          'Students without a check-in will be marked absent, and the session will be queued for sync.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('End session'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      final result =
          await ref.read(lectureSessionProvider.notifier).endSession();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            result.success
                ? 'Session ended and synced.'
                : 'Session ended and queued locally: ${result.error ?? 'sync unavailable'}',
          ),
        ),
      );
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not end session: $error')),
        );
      }
    }
  }

  Future<void> _overrideStatus({
    required Student student,
    required AttendanceRecord? record,
  }) async {
    final request = await showDialog<TeacherOverrideRequest>(
      context: context,
      builder: (context) => TeacherOverrideDialog(
        studentName: student.fullName,
        initialStatus: record?.status ?? AttendanceStatus.absent,
        overridingVerifiedCheckIn: record?.biometricVerified == true,
      ),
    );
    if (request == null) return;
    try {
      await ref.read(lectureSessionProvider.notifier).teacherOverrideStatus(
            student: student,
            status: request.status,
            reason: request.reason,
          );
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not save attendance override: $error')),
        );
      }
    }
  }

  Future<void> _setQuickScan(bool enabled) async {
    try {
      await ref
          .read(lectureSessionProvider.notifier)
          .setQuickScanEnabled(enabled);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not save quick scan setting: $error')),
        );
      }
    }
  }

  Future<void> _setIdentityMode(IdentityMode mode) async {
    final verified = await showLecturerPinVerificationDialog(
      context: context,
      pinService: ref.read(pinSecurityProvider),
      title: 'Change identity mode',
      message:
          'Enter the 4-digit lecturer PIN to switch this device to ${mode.label}.',
      confirmLabel: 'Change mode',
    );
    if (!verified || !mounted) return;
    try {
      await ref.read(lectureSessionProvider.notifier).setIdentityMode(mode);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Identity mode set to ${mode.label}.')),
        );
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not save identity mode: $error')),
        );
      }
    }
  }

  Future<void> _setTeacherDeviceCheck(bool enabled) async {
    try {
      await ref
          .read(lectureSessionProvider.notifier)
          .setTeacherDeviceCheckOnExit(enabled);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Could not save Pass Mode exit setting: $error'),
          ),
        );
      }
    }
  }

  String _transportLabel(NetworkTransport transport) {
    switch (transport) {
      case NetworkTransport.wifi:
        return 'Wi-Fi';
      case NetworkTransport.mobile:
        return 'Mobile Data';
      case NetworkTransport.ethernet:
        return 'Ethernet';
      case NetworkTransport.offline:
        return 'Offline';
    }
  }

  @override
  Widget build(BuildContext context) {
    final ref = this.ref;
    final state = ref.watch(lectureSessionProvider);
    ref.listen<SessionState>(lectureSessionProvider, (previous, next) {
      if (_validationRelevantStateChanged(previous, next)) {
        unawaited(Future<void>.microtask(_refreshLocalValidation));
      }
    });
    final progress = state.syncProgress;
    final session = state.activeSession;
    final hasActiveSession = session != null && session.endedAt == null;

    return Scaffold(
      backgroundColor: const Color(0xFFF8FAFC),
      appBar: AppBar(
        title: const Text('Teacher Monitor'),
        actions: [
          IconButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute(
                builder: (_) => ChangeLecturerPinScreen(
                  pinService: ref.read(pinSecurityProvider),
                ),
              ),
            ),
            icon: const Icon(Icons.key),
            tooltip: 'Change lecturer PIN',
          ),
          TextButton.icon(
            onPressed: state.isSyncing
                ? null
                : () async {
                    final res = await ref
                        .read(lectureSessionProvider.notifier)
                        .syncNow();
                    if (!context.mounted) return;
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text(
                          res.success
                              ? [
                                  'Synced ${res.uploadedCount} records across ${res.batchesCompleted} batch(es) via ${_transportLabel(res.transport)}',
                                  if (res.notice != null) res.notice!,
                                ].join(' ')
                              : (res.error ?? 'Queued safely in SQLite WAL'),
                        ),
                      ),
                    );
                  },
            icon: const Icon(Icons.cloud_upload_outlined),
            label: Text(
              progress != null
                  ? 'Batch ${progress.currentBatch}/${progress.totalBatches}'
                  : 'Sync (${state.pendingSyncCount}) · ${_transportLabel(state.networkTransport)}',
            ),
          ),
          if (kDebugMode)
            IconButton(
              key: const Key('teacher-monitor-face-eval'),
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute(
                  builder: (_) => const FaceMatchEvaluationScreen(),
                ),
              ),
              icon: const Icon(Icons.biotech_outlined),
              tooltip: 'Face match evaluation (debug)',
            ),
          IconButton(
            onPressed: () => ref.read(authServiceProvider).signOut(),
            icon: const Icon(Icons.logout),
            tooltip: 'Sign out',
          ),
        ],
      ),
      body: LayoutBuilder(
        builder: (context, constraints) => Column(
          children: [
            ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: constraints.maxHeight * 0.65,
              ),
              child: SingleChildScrollView(
                child: Container(
                  width: double.infinity,
                  margin: const EdgeInsets.all(16),
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: const Color(0xFFE2E8F0)),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (_loadingLectures)
                        const LinearProgressIndicator()
                      else if (state.availableLectures.isEmpty &&
                          state.activeLecture == null)
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            if (_loadError != null)
                              Text(
                                _loadError!,
                                style: TextStyle(
                                  color: Theme.of(context).colorScheme.error,
                                ),
                              ),
                            const Text(
                              'No courses have been assigned to your account by an admin yet. Contact an admin to get courses assigned.',
                            ),
                            const SizedBox(height: 8),
                            OutlinedButton.icon(
                              onPressed:
                                  _loadingLectures ? null : _loadLectures,
                              icon: const Icon(Icons.sync),
                              label: const Text('Refresh / sync courses'),
                            ),
                          ],
                        )
                      else
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Text(
                              state.activeLecture == null
                                  ? 'No lecture selected'
                                  : '${state.activeLecture!.courseCode} · ${state.activeLecture!.title}',
                              style: const TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(height: 8),
                            OutlinedButton.icon(
                              onPressed:
                                  hasActiveSession ? null : _chooseLecture,
                              icon: const Icon(Icons.class_outlined),
                              label: const Text('Choose lecture'),
                            ),
                            if (state.activeLecture != null)
                              OutlinedButton.icon(
                                onPressed: () => Navigator.of(context).push(
                                  MaterialPageRoute(
                                    builder: (_) => ClassHistoryScreen(
                                      lecture: state.activeLecture!,
                                    ),
                                  ),
                                ),
                                icon: const Icon(Icons.history),
                                label: const Text('Class history (offline)'),
                              ),
                            if (state.activeLecture != null)
                              OutlinedButton.icon(
                                onPressed: hasActiveSession
                                    ? null
                                    : () =>
                                        _editTimetable(state.activeLecture!),
                                icon: const Icon(Icons.edit_calendar_outlined),
                                label: const Text('Update timetable'),
                              ),
                            if (state.activeLecture != null)
                              Text(
                                '${state.enrolledCount} students · '
                                'Period ${state.activeLecture!.periodNumber} · '
                                'Room ${state.activeLecture!.roomNumber} · '
                                '${state.activeLecture!.academicTerm}',
                              ),
                            if (_loadError != null)
                              Text(
                                _loadError!,
                                style: TextStyle(
                                  color: Theme.of(context).colorScheme.error,
                                ),
                              ),
                            if (session != null)
                              Padding(
                                padding: const EdgeInsets.only(top: 8),
                                child: Text(
                                  session.endedAt == null
                                      ? 'Session active · ${session.sessionDate}'
                                      : 'Session ended · ${session.sessionDate}',
                                ),
                              ),
                            if (_startValidationMessage != null)
                              Padding(
                                padding: const EdgeInsets.only(top: 8),
                                child: Text(
                                  _startValidationMessage!,
                                  style: TextStyle(
                                    color: Theme.of(context).colorScheme.error,
                                  ),
                                ),
                              ),
                            if (_launchValidationMessage != null &&
                                hasActiveSession)
                              Padding(
                                padding: const EdgeInsets.only(top: 8),
                                child: Text(
                                  _launchValidationMessage!,
                                  style: TextStyle(
                                    color: Theme.of(context).colorScheme.error,
                                  ),
                                ),
                              ),
                            const SizedBox(height: 12),
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: [
                                FilledButton(
                                  onPressed: _startingSession ||
                                          _checkingValidation ||
                                          _startValidationMessage != null ||
                                          hasActiveSession
                                      ? null
                                      : _startSession,
                                  child: _startingSession
                                      ? const SizedBox(
                                          width: 18,
                                          height: 18,
                                          child: CircularProgressIndicator(
                                            strokeWidth: 2,
                                          ),
                                        )
                                      : const Text('Start Session'),
                                ),
                                FilledButton.tonalIcon(
                                  onPressed: hasActiveSession &&
                                          !_checkingValidation &&
                                          _launchValidationMessage == null
                                      ? _launchPassMode
                                      : null,
                                  icon: const Icon(Icons.phonelink_lock),
                                  label: const Text('Launch Pass Mode'),
                                ),
                                OutlinedButton(
                                  onPressed:
                                      hasActiveSession ? _endSession : null,
                                  child: const Text('End Session'),
                                ),
                              ],
                            ),
                          ],
                        ),
                      const SizedBox(height: 12),
                      Text(
                        'Enrolled: ${state.enrolledCount}  |  Checked In: ${state.checkedInCount}  |  Absent: ${state.absentCount}',
                        style: const TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 15,
                        ),
                      ),
                      if (state.faceTemplateError != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: Text(
                            state.faceTemplateError!,
                            style: TextStyle(
                              color: Theme.of(context).colorScheme.error,
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        )
                      else if (state.activeLecture != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: Text(
                            'Face templates: ${state.faceTemplateCount} ready'
                            '${state.unreadableFaceTemplateCount > 0 ? ' · ${state.unreadableFaceTemplateCount} unreadable' : ''}',
                            style: TextStyle(
                              color: state.unreadableFaceTemplateCount > 0
                                  ? const Color(0xFF92400E)
                                  : const Color(0xFF475569),
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      const Divider(height: 20),
                      const Text(
                        'Student identity mode',
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          fontSize: 14,
                        ),
                      ),
                      const SizedBox(height: 6),
                      IdentityModeSelector(
                        selectedMode: state.identityMode,
                        faceModelInstalled: state.faceModelInstalled,
                        onChanged: _setIdentityMode,
                      ),
                      const SizedBox(height: 6),
                      Material(
                        type: MaterialType.transparency,
                        child: SwitchListTile(
                          key: const Key('teacher-quick-scan-switch'),
                          contentPadding: EdgeInsets.zero,
                          dense: true,
                          title: const Text('Face quick scan in Pass Mode'),
                          subtitle: const Text(
                            'Let the invigilator scan a face and auto-match the roster.',
                          ),
                          value: state.quickScanEnabled,
                          onChanged: state.faceModelInstalled &&
                                  state.identityMode !=
                                      IdentityMode.teacherAttested
                              ? _setQuickScan
                              : null,
                        ),
                      ),
                      Material(
                        type: MaterialType.transparency,
                        child: SwitchListTile(
                          key: const Key('teacher-exit-device-check-switch'),
                          contentPadding: EdgeInsets.zero,
                          dense: true,
                          title: const Text(
                              'Teacher device check on Pass Mode exit'),
                          subtitle: const Text(
                            'Optional lecturer gate before the admin exit PIN. '
                            'It is never recorded as student identity.',
                          ),
                          value: state.teacherDeviceCheckOnExit,
                          onChanged: _setTeacherDeviceCheck,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            Expanded(
              child: ListView.builder(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                itemExtent: 88,
                itemCount: state.roster.length,
                itemBuilder: (context, idx) {
                  final student = state.roster[idx];
                  final record = state.recordsByStudentId[student.id];
                  final status = record?.status ?? AttendanceStatus.absent;
                  final identityLabel =
                      identityMethodLabel(record?.identityMethod);
                  final scoreBand = record?.identityMethod == 'face_match'
                      ? compactMatchScoreBand(record?.matchScore)
                      : null;

                  return Container(
                    decoration: const BoxDecoration(
                      color: Colors.white,
                      border: Border(
                        bottom: BorderSide(color: Color(0xFFE2E8F0)),
                      ),
                    ),
                    child: ListTile(
                      title: Text(student.fullName),
                      subtitle: Text(
                        '${student.studentCode} · $identityLabel'
                        '${scoreBand == null ? '' : ' ($scoreBand)'} · '
                        '${student.faceEnrolledAt == null ? 'Not enrolled' : 'Face enrolled'}',
                      ),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(status.name.toUpperCase()),
                          IconButton(
                            onPressed: hasActiveSession
                                ? () => _overrideStatus(
                                      student: student,
                                      record: record,
                                    )
                                : null,
                            icon: const Icon(Icons.edit_outlined),
                            tooltip: 'Override ${student.fullName} attendance',
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
