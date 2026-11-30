import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/attendance_models.dart';
import '../providers/lecture_guard_providers.dart';
import '../services/face_liveness_service.dart';
import '../services/face_matching_service.dart';
import '../services/face_verification_service.dart';
import '../widgets/pin_exit_dialog.dart';
import 'face_enrollment_screen.dart';

enum _VerificationStage {
  opening,
  liveness,
  processing,
  retry,
  success,
  error,
}

/// One-to-one face check-in for a tapped student, or an optional 1:N quick scan
/// when [student] is null.
///
/// The camera stream drives a blink/head-turn challenge first. Only a passed
/// challenge triggers the embedding capture and comparison. Closing the screen,
/// backgrounding the app, or opening a dialog shuts the camera stream down.
class StudentFaceVerificationScreen extends ConsumerStatefulWidget {
  final Student? student;
  final FaceVerificationCaptureFactory captureFactory;
  final LivenessChallengeType Function()? challengeFactory;

  const StudentFaceVerificationScreen({
    super.key,
    this.student,
    this.captureFactory = createCameraFaceVerificationCapture,
    this.challengeFactory,
  });

  @override
  ConsumerState<StudentFaceVerificationScreen> createState() =>
      _StudentFaceVerificationScreenState();
}

class _StudentFaceVerificationScreenState
    extends ConsumerState<StudentFaceVerificationScreen>
    with WidgetsBindingObserver {
  FaceVerificationCapture? _capture;
  StreamSubscription<LivenessObservation>? _observationSubscription;
  LivenessStateMachine? _liveness;
  Timer? _livenessTimer;
  _VerificationStage _stage = _VerificationStage.opening;
  String _instruction = 'Preparing the camera...';
  String? _error;
  bool _livenessActive = false;
  bool _cameraOpen = false;
  bool _opening = false;
  bool _busy = false;
  bool _pausedByLifecycle = false;

  bool get _isQuickScan => widget.student == null;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_openCamera());
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _livenessTimer?.cancel();
    unawaited(_closeCamera(updateState: false));
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      if (_pausedByLifecycle && !_busy) {
        _pausedByLifecycle = false;
        unawaited(_openCamera());
      }
    } else if (_cameraOpen) {
      _pausedByLifecycle = true;
      unawaited(_pauseCamera(
        message: 'Camera stopped while the app was in the background.',
      ));
    }
  }

  Future<void> _openCamera() async {
    if (!mounted || _busy || _opening) return;
    _opening = true;
    try {
      setState(() {
        _stage = _VerificationStage.opening;
        _instruction = 'Opening the front camera...';
        _error = null;
      });
      final capture = widget.captureFactory();
      _capture = capture;
      _observationSubscription = capture.observations.listen(
        _onObservation,
        onError: (Object error) {
          if (!mounted || !identical(_capture, capture)) return;
          unawaited(_handleCameraError(capture, error));
        },
      );
      await capture.open();
      if (!mounted || !identical(_capture, capture)) {
        await capture.close();
        return;
      }
      setState(() {
        _cameraOpen = true;
        _stage = _VerificationStage.liveness;
        _error = null;
      });
      _startLivenessChallenge();
    } catch (error) {
      try {
        await _closeCamera();
      } catch (_) {
        // The camera failed to initialise; still show the original error.
      }
      if (!mounted) return;
      setState(() {
        _stage = _VerificationStage.error;
        _error = error.toString().replaceFirst('Bad state: ', '');
      });
    } finally {
      _opening = false;
    }
  }

  Future<void> _handleCameraError(
    FaceVerificationCapture capture,
    Object error,
  ) async {
    if (!identical(_capture, capture)) return;
    try {
      await _closeCamera();
    } catch (_) {
      // Keep the stream error visible even if releasing the camera fails.
    }
    if (!mounted) return;
    setState(() {
      _stage = _VerificationStage.error;
      _error = error.toString().replaceFirst('Bad state: ', '');
    });
  }

  Future<void> _pauseCamera({String? message}) async {
    await _closeCamera();
    if (!mounted) return;
    setState(() {
      _cameraOpen = false;
      _stage = _VerificationStage.retry;
      _instruction = message ?? 'Camera paused. Resume when ready.';
    });
  }

  Future<void> _closeCamera({bool updateState = true}) async {
    _livenessActive = false;
    _livenessTimer?.cancel();
    _livenessTimer = null;
    final subscription = _observationSubscription;
    _observationSubscription = null;
    await subscription?.cancel();
    final capture = _capture;
    _capture = null;
    _cameraOpen = false;
    if (capture != null) await capture.close();
    if (updateState && mounted) setState(() {});
  }

  void _startLivenessChallenge() {
    final config =
        ref.read(lectureSessionProvider.notifier).faceVerificationConfig;
    final challenge = widget.challengeFactory?.call() ??
        randomLivenessChallenge(Random.secure());
    _liveness = LivenessStateMachine(
      config: config,
      challenge: challenge,
    );
    _livenessActive = true;
    _livenessTimer?.cancel();
    _livenessTimer = Timer(config.livenessTimeout, () {
      if (!mounted || !_livenessActive) return;
      _livenessActive = false;
      setState(() {
        _stage = _VerificationStage.retry;
        _instruction =
            'Liveness check timed out. Keep one face in the frame and retry.';
      });
    });
    setState(() {
      _stage = _VerificationStage.liveness;
      _instruction = challenge.instruction;
      _error = null;
    });
  }

  void _onObservation(LivenessObservation observation) {
    final machine = _liveness;
    if (!mounted || !_livenessActive || machine == null) return;
    final update = machine.update(observation);
    if (!_livenessActive) return;
    if (update.passed) {
      _livenessActive = false;
      _livenessTimer?.cancel();
      setState(() {
        _stage = _VerificationStage.processing;
        _instruction = update.instruction;
      });
      unawaited(_captureAndVerify());
      return;
    }
    if (update.failed) {
      _livenessActive = false;
      _livenessTimer?.cancel();
      setState(() {
        _stage = _VerificationStage.retry;
        _instruction = update.failureReason ?? update.instruction;
      });
      return;
    }
    if (update.instruction != _instruction ||
        _stage != _VerificationStage.liveness) {
      setState(() {
        _stage = _VerificationStage.liveness;
        _instruction = update.instruction;
      });
    }
  }

  Future<void> _captureAndVerify() async {
    if (_busy) return;
    _busy = true;
    try {
      final capture = _capture;
      if (capture == null) {
        _showRetry('Camera is not ready. Resume the camera and retry.');
        return;
      }
      final sample = await capture.captureSample();
      if (!mounted) return;
      final captured = sample.sample;
      if (captured == null) {
        _showRetry(
          sample.rejectionReason ??
              'The camera sample could not be used. Try again.',
        );
        return;
      }
      final notifier = ref.read(lectureSessionProvider.notifier);
      if (_isQuickScan) {
        final identification = await notifier.identifyStudentByFace(
            liveEmbedding: captured.embedding);
        if (!mounted) return;
        await _handleIdentification(identification);
        return;
      }
      final result = await notifier.checkInStudentWithFaceMatch(
        student: widget.student!,
        liveEmbedding: captured.embedding,
      );
      if (!mounted) return;
      await _handleCheckInResult(result);
    } catch (error) {
      if (mounted) {
        _showRetry(error.toString().replaceFirst('Bad state: ', ''));
      }
    } finally {
      _busy = false;
    }
  }

  Future<void> _handleIdentification(FaceQuickScanResult identification) async {
    if (identification.student == null || identification.checkIn == null) {
      await _pauseCamera();
      if (!mounted) return;
      final retry = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('Face not recognised'),
          content: Text(
            identification.rejectionReason ??
                'Tap your name in the roster to verify your identity.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('Tap a name'),
            ),
            FilledButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: const Text('Try again'),
            ),
          ],
        ),
      );
      if (!mounted) return;
      if (retry == true) {
        await _openCamera();
      } else {
        Navigator.of(context).maybePop();
      }
      return;
    }
    await _handleCheckInResult(
      identification.checkIn!,
      student: identification.student!,
    );
  }

  Future<void> _handleCheckInResult(
    FaceCheckInResult result, {
    Student? student,
  }) async {
    final checkedInStudent = student ?? widget.student!;
    if (result.verified || result.alreadyCheckedIn) {
      await _finishSuccess(result.message);
      return;
    }
    if (result.failureCode == 'not_enrolled') {
      await _handleNotEnrolled(checkedInStudent, result.message);
      return;
    }
    if (result.failureCode == 'cooldown') {
      _showRetry(result.message);
      await _pauseCamera();
      if (!mounted) return;
      await _askLecturer(
        checkedInStudent,
        reasonPrefix: 'Face verification locked out.',
      );
      return;
    }
    if (result.failureCode == 'no_match') {
      _showRetry(
        '${result.message} ${result.attemptsRemaining} attempt(s) left.',
      );
      if (result.attemptsRemaining <= 0) {
        await _pauseCamera();
        if (!mounted) return;
        await _askLecturer(
          checkedInStudent,
          reasonPrefix: 'Face verification failed after the attempt limit.',
        );
      }
      return;
    }
    _showRetry(result.message);
  }

  Future<void> _handleNotEnrolled(Student student, String? message) async {
    await _pauseCamera();
    if (!mounted) return;
    final choice = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('No face template'),
        content: Text(
          message ??
              'This student has not enrolled a face template on this device.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop('cancel'),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.of(context).pop('pin'),
            child: const Text('Lecturer PIN'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop('enroll'),
            child: const Text('Enroll now'),
          ),
        ],
      ),
    );
    if (!mounted) return;
    if (choice == 'enroll') {
      await _enrollStudent(student);
    } else if (choice == 'pin') {
      await _askLecturer(
        student,
        reasonPrefix: 'Student has no face template.',
      );
    } else if (mounted) {
      Navigator.of(context).maybePop();
    }
  }

  void _showRetry(String message) {
    if (!mounted) return;
    _livenessActive = false;
    _livenessTimer?.cancel();
    setState(() {
      _stage = _VerificationStage.retry;
      _instruction = message;
    });
  }

  Future<void> _finishSuccess(String message) async {
    await _closeCamera();
    if (!mounted) return;
    setState(() {
      _stage = _VerificationStage.success;
      _instruction = message;
    });
  }

  Future<void> _enrollStudent(Student student) async {
    final session = ref.read(lectureSessionProvider).activeSession;
    final teacherId = session?.teacherId;
    if (teacherId == null || teacherId.isEmpty) {
      _showRetry('Sign in as the lecturer before enrolling a face template.');
      return;
    }
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (context) => FaceEnrollmentScreen(
          student: student,
          database: ref.read(localDatabaseProvider),
          teacherId: teacherId,
        ),
      ),
    );
    if (!mounted) return;
    try {
      await ref.read(lectureSessionProvider.notifier).refreshFaceTemplates();
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not reload face templates: $error')),
        );
      }
    }
    if (mounted) await _openCamera();
  }

  Future<void> _askLecturer(
    Student student, {
    required String reasonPrefix,
  }) async {
    final reason = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (context) =>
          _OverrideReasonDialog(studentName: student.displayName),
    );
    if (reason == null || !mounted) return;
    final verified = await showLecturerPinVerificationDialog(
      context: context,
      pinService: ref.read(pinSecurityProvider),
      title: 'Lecturer verification',
      message:
          'Enter the 4-digit lecturer PIN to check in ${student.displayName} without face verification.',
      confirmLabel: 'Verify & Check In',
    );
    if (!verified || !mounted) return;

    final sessionState = ref.read(lectureSessionProvider);
    final session = sessionState.activeSession;
    final lecture = sessionState.activeLecture;
    if (session == null || lecture == null) {
      _showRetry('There is no active attendance session.');
      return;
    }
    final elapsedMinutes =
        DateTime.now().difference(session.startedAt).inMinutes;
    final status = elapsedMinutes > lecture.lateGraceMinutes
        ? AttendanceStatus.late
        : AttendanceStatus.present;
    try {
      await ref.read(lectureSessionProvider.notifier).teacherOverrideStatus(
            student: student,
            status: status,
            identityMethod: 'teacher_pin_override',
            reason: '$reasonPrefix $reason'.trim(),
          );
      if (!mounted) return;
      await _finishSuccess(
        '${student.displayName} was checked in by lecturer PIN.',
      );
    } catch (error) {
      _showRetry(
        'Lecturer override failed: ${error.toString().replaceFirst('Bad state: ', '')}',
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final student = widget.student;
    return Scaffold(
      key: const Key('face-verification-screen'),
      appBar: AppBar(
        title: Text(_isQuickScan ? 'Face quick scan' : 'Face verification'),
        leading: IconButton(
          tooltip: 'Close',
          icon: const Icon(Icons.close),
          onPressed: () => Navigator.of(context).maybePop(),
        ),
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            if (student != null)
              Text(
                student.displayName,
                key: const Key('face-verification-student'),
                style: theme.textTheme.titleLarge,
                textAlign: TextAlign.center,
              )
            else
              Text(
                'Look at the camera to check in automatically.',
                style: theme.textTheme.bodyLarge,
                textAlign: TextAlign.center,
              ),
            const SizedBox(height: 16),
            _buildPreview(theme),
            const SizedBox(height: 20),
            _buildInstructionCard(theme),
            const SizedBox(height: 20),
            ..._buildActions(theme),
            const SizedBox(height: 16),
            Text(
              'Camera frames are processed on this device and are not saved. '
              'The liveness prompt is a deterrent, not anti-spoofing.',
              style: theme.textTheme.bodySmall,
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPreview(ThemeData theme) {
    final capture = _capture;
    return AspectRatio(
      aspectRatio: 3 / 4,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(20),
        child: Container(
          key: const Key('face-verification-preview'),
          color: theme.colorScheme.surfaceContainerHighest,
          child: capture != null && _cameraOpen
              ? capture.buildPreview(context)
              : Center(
                  child: Icon(
                    _stage == _VerificationStage.success
                        ? Icons.check_circle_outline
                        : _stage == _VerificationStage.error
                            ? Icons.videocam_off_outlined
                            : Icons.face_outlined,
                    size: 72,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
        ),
      ),
    );
  }

  Widget _buildInstructionCard(ThemeData theme) {
    final success = _stage == _VerificationStage.success;
    final error = _stage == _VerificationStage.error;
    final background = success
        ? const Color(0xFFDCFCE7)
        : error
            ? theme.colorScheme.errorContainer
            : theme.colorScheme.primaryContainer;
    final foreground = success
        ? const Color(0xFF14532D)
        : error
            ? theme.colorScheme.onErrorContainer
            : theme.colorScheme.onPrimaryContainer;
    return Container(
      key: const Key('face-verification-instruction'),
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        children: [
          if (_stage == _VerificationStage.processing)
            const Padding(
              padding: EdgeInsets.only(bottom: 10),
              child: LinearProgressIndicator(),
            ),
          Text(
            _error ?? _instruction,
            style: theme.textTheme.titleMedium?.copyWith(color: foreground),
            textAlign: TextAlign.center,
          ),
        ],
      ),
    );
  }

  List<Widget> _buildActions(ThemeData theme) {
    if (_stage == _VerificationStage.success) {
      return [
        FilledButton.icon(
          key: const Key('face-verification-done'),
          onPressed: () => Navigator.of(context).pop(true),
          icon: const Icon(Icons.check),
          label: const Text('Done'),
        ),
      ];
    }
    if (_stage == _VerificationStage.error) {
      return [
        FilledButton.icon(
          key: const Key('face-verification-retry-camera'),
          onPressed: _busy ? null : _openCamera,
          icon: const Icon(Icons.refresh),
          label: const Text('Retry camera'),
        ),
        if (!_isQuickScan) ...[
          const SizedBox(height: 8),
          OutlinedButton.icon(
            key: const Key('face-verification-pin'),
            onPressed: _busy
                ? null
                : () async {
                    await _pauseCamera();
                    if (!mounted) return;
                    await _askLecturer(
                      widget.student!,
                      reasonPrefix: 'Camera face verification unavailable.',
                    );
                  },
            icon: const Icon(Icons.pin_outlined),
            label: const Text('Use lecturer PIN'),
          ),
        ],
      ];
    }
    if (_stage == _VerificationStage.retry) {
      return [
        FilledButton.icon(
          key: const Key('face-verification-retry'),
          onPressed: _busy ? null : _retry,
          icon: const Icon(Icons.refresh),
          label: const Text('Try again'),
        ),
        if (!_isQuickScan) ...[
          const SizedBox(height: 8),
          OutlinedButton.icon(
            key: const Key('face-verification-pin'),
            onPressed: _busy
                ? null
                : () async {
                    await _pauseCamera();
                    if (!mounted) return;
                    await _askLecturer(
                      widget.student!,
                      reasonPrefix: 'Camera face verification unavailable.',
                    );
                  },
            icon: const Icon(Icons.pin_outlined),
            label: const Text('Use lecturer PIN'),
          ),
        ],
      ];
    }
    return const [];
  }

  Future<void> _retry() async {
    if (!_cameraOpen || _capture == null) {
      await _openCamera();
      return;
    }
    _startLivenessChallenge();
  }
}

class _OverrideReasonDialog extends StatefulWidget {
  final String studentName;

  const _OverrideReasonDialog({required this.studentName});

  @override
  State<_OverrideReasonDialog> createState() => _OverrideReasonDialogState();
}

class _OverrideReasonDialogState extends State<_OverrideReasonDialog> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final canSubmit = _controller.text.trim().isNotEmpty;
    return AlertDialog(
      title: const Text('Reason for lecturer override'),
      content: TextField(
        key: const Key('face-verification-reason'),
        controller: _controller,
        autofocus: true,
        maxLines: 3,
        textCapitalization: TextCapitalization.sentences,
        decoration: InputDecoration(
          labelText: 'Why is ${widget.studentName} being checked in manually?',
          border: const OutlineInputBorder(),
        ),
        onChanged: (_) => setState(() {}),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const Key('face-verification-reason-submit'),
          onPressed: canSubmit
              ? () => Navigator.of(context).pop(_controller.text.trim())
              : null,
          child: const Text('Continue to PIN'),
        ),
      ],
    );
  }
}
