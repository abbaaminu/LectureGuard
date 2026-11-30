import 'dart:math';

import 'face_verification_config.dart';

/// A single camera observation used by the liveness state machine.
///
/// Only geometry and eye-open probabilities are retained. No image and no
/// embedding is stored here, which keeps liveness processing in memory.
class LivenessObservation {
  final int faceCount;
  final double? yawDegrees;
  final double? pitchDegrees;
  final double? rollDegrees;
  final double? leftEyeOpenProbability;
  final double? rightEyeOpenProbability;

  const LivenessObservation({
    required this.faceCount,
    this.yawDegrees,
    this.pitchDegrees,
    this.rollDegrees,
    this.leftEyeOpenProbability,
    this.rightEyeOpenProbability,
  });

  const LivenessObservation.noFace([this.faceCount = 0])
      : yawDegrees = null,
        pitchDegrees = null,
        rollDegrees = null,
        leftEyeOpenProbability = null,
        rightEyeOpenProbability = null;

  bool get hasSingleFace => faceCount == 1;
}

enum LivenessChallengeType {
  blink,
  turnHead;

  String get instruction => switch (this) {
        LivenessChallengeType.blink => 'Look at the camera and blink slowly.',
        LivenessChallengeType.turnHead =>
          'Look at the camera, then slowly turn your head to one side.',
      };
}

/// Picks a random challenge for a verification attempt.
///
/// Use [Random.secure] in production so a student cannot predict the prompt.
LivenessChallengeType randomLivenessChallenge(Random random) {
  const challenges = LivenessChallengeType.values;
  return challenges[random.nextInt(challenges.length)];
}

enum LivenessPhase {
  waitingForFace,
  waitingForNeutralPose,
  waitingForAction,

  /// The action was observed, but the head must come back to the front before
  /// the caller captures the embedding. Capturing while the head is still
  /// turned would fail the straight-on quality gate.
  returningToNeutral,
  passed,
  failed,
}

/// Result of feeding one observation into [LivenessStateMachine].
class LivenessUpdate {
  final LivenessPhase phase;
  final LivenessChallengeType challenge;
  final String instruction;
  final String? failureReason;

  const LivenessUpdate({
    required this.phase,
    required this.challenge,
    required this.instruction,
    this.failureReason,
  });

  bool get passed => phase == LivenessPhase.passed;
  bool get failed => phase == LivenessPhase.failed;
}

/// Pure-Dart blink / head-turn challenge.
///
/// The state machine first waits for a neutral, front-facing pose, then looks
/// for the requested action. It deliberately produces no identity decision:
/// a passed challenge only means the caller may capture an embedding and compare
/// it. It is a deterrent against trivial photo or video replay, not anti-spoofing.
class LivenessStateMachine {
  final FaceVerificationConfig config;
  final LivenessChallengeType challenge;
  final DateTime _startedAt;
  final DateTime Function() _clock;

  LivenessPhase _phase = LivenessPhase.waitingForFace;
  String? _failureReason;
  bool _blinkClosedSeen = false;
  LivenessUpdate? _lastUpdate;

  LivenessStateMachine({
    required this.config,
    required this.challenge,
    DateTime Function() clock = DateTime.now,
  })  : _clock = clock,
        _startedAt = clock();

  LivenessPhase get phase => _phase;

  String? get failureReason => _failureReason;

  LivenessUpdate update(LivenessObservation observation) {
    if (_phase == LivenessPhase.passed || _phase == LivenessPhase.failed) {
      return _lastUpdate!;
    }

    if (_clock().difference(_startedAt) > config.livenessTimeout) {
      _phase = LivenessPhase.failed;
      _failureReason = 'Liveness check timed out. Try again in better light.';
      return _emit('Time ran out. Ask your lecturer for help.');
    }

    if (!observation.hasSingleFace) {
      _phase = LivenessPhase.waitingForFace;
      final instruction = observation.faceCount == 0
          ? 'Position your face inside the frame.'
          : 'Only one person should be in the frame.';
      return _emit(instruction);
    }

    switch (_phase) {
      case LivenessPhase.waitingForFace:
      case LivenessPhase.waitingForNeutralPose:
        if (!_isNeutral(observation)) {
          _phase = LivenessPhase.waitingForNeutralPose;
          return _emit('Face the camera and hold still.');
        }
        _phase = LivenessPhase.waitingForAction;
        return _emit(challenge.instruction);

      case LivenessPhase.waitingForAction:
        return _checkAction(observation);

      case LivenessPhase.returningToNeutral:
        if (!_isNeutral(observation)) {
          return _emit(
            'Now face the camera again so the check-in photo is clear.',
          );
        }
        _phase = LivenessPhase.passed;
        return _emit('Liveness confirmed.');

      case LivenessPhase.passed:
      case LivenessPhase.failed:
        return _lastUpdate!;
    }
  }

  bool _isNeutral(LivenessObservation observation) {
    final yaw = observation.yawDegrees;
    if (yaw == null || yaw.abs() > config.neutralHeadDegrees) {
      return false;
    }
    if (challenge == LivenessChallengeType.blink) {
      final left = observation.leftEyeOpenProbability;
      final right = observation.rightEyeOpenProbability;
      return left != null &&
          right != null &&
          left >= config.eyeOpenProbability &&
          right >= config.eyeOpenProbability;
    }
    return true;
  }

  LivenessUpdate _checkAction(LivenessObservation observation) {
    switch (challenge) {
      case LivenessChallengeType.blink:
        final left = observation.leftEyeOpenProbability;
        final right = observation.rightEyeOpenProbability;
        if (left == null || right == null) {
          return _emit(challenge.instruction);
        }
        if (!_blinkClosedSeen) {
          if (left <= config.eyeClosedProbability &&
              right <= config.eyeClosedProbability) {
            _blinkClosedSeen = true;
            return _emit('Now open your eyes wide.');
          }
          return _emit(challenge.instruction);
        }
        if (left >= config.eyeOpenProbability &&
            right >= config.eyeOpenProbability) {
          _phase = LivenessPhase.passed;
          return _emit('Liveness confirmed.');
        }
        return _emit('Now open your eyes wide.');

      case LivenessChallengeType.turnHead:
        final yaw = observation.yawDegrees;
        if (yaw != null && yaw.abs() >= config.headTurnDegrees) {
          _phase = LivenessPhase.returningToNeutral;
          return _emit(
            'Now face the camera again so the check-in photo is clear.',
          );
        }
        return _emit(challenge.instruction);
    }
  }

  LivenessUpdate _emit(String instruction) {
    _lastUpdate = LivenessUpdate(
      phase: _phase,
      challenge: challenge,
      instruction: instruction,
      failureReason: _failureReason,
    );
    return _lastUpdate!;
  }
}
