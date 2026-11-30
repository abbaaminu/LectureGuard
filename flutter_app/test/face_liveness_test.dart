import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:lecture_guard/services/face_liveness_service.dart';
import 'package:lecture_guard/services/face_verification_config.dart';

void main() {
  const config = FaceVerificationConfig(
    livenessTimeout: Duration(seconds: 15),
    neutralHeadDegrees: 9,
    headTurnDegrees: 22,
  );

  group('head-turn challenge', () {
    test('waits for one face before advancing', () {
      final machine = LivenessStateMachine(
        config: config,
        challenge: LivenessChallengeType.turnHead,
      );

      final noFace = machine.update(const LivenessObservation.noFace());
      expect(noFace.phase, LivenessPhase.waitingForFace);
      expect(noFace.instruction, contains('Position your face'));

      final twoFaces = machine.update(const LivenessObservation(faceCount: 2));
      expect(twoFaces.phase, LivenessPhase.waitingForFace);
      expect(twoFaces.instruction, contains('Only one person'));
    });

    test('requires a neutral pose, then accepts a head turn', () {
      final machine = LivenessStateMachine(
        config: config,
        challenge: LivenessChallengeType.turnHead,
      );

      final offCentre = machine.update(
        const LivenessObservation(faceCount: 1, yawDegrees: 30),
      );
      expect(offCentre.phase, LivenessPhase.waitingForNeutralPose);
      expect(offCentre.instruction, contains('Face the camera'));

      final neutral = machine.update(
        const LivenessObservation(faceCount: 1, yawDegrees: 2),
      );
      expect(neutral.phase, LivenessPhase.waitingForAction);
      expect(neutral.instruction, LivenessChallengeType.turnHead.instruction);
      expect(neutral.passed, isFalse);

      final turned = machine.update(
        const LivenessObservation(faceCount: 1, yawDegrees: -23),
      );
      expect(turned.phase, LivenessPhase.returningToNeutral);
      expect(turned.instruction, contains('face the camera again'));
      expect(turned.passed, isFalse);

      final stillTurning = machine.update(
        const LivenessObservation(faceCount: 1, yawDegrees: -20),
      );
      expect(stillTurning.phase, LivenessPhase.returningToNeutral);
      expect(stillTurning.passed, isFalse);

      final returned = machine.update(
        const LivenessObservation(faceCount: 1, yawDegrees: 3),
      );
      expect(returned.phase, LivenessPhase.passed);
      expect(returned.instruction, 'Liveness confirmed.');

      final repeated = machine.update(const LivenessObservation.noFace());
      expect(repeated.phase, LivenessPhase.passed);
    });

    test('fails after the configured timeout', () {
      var now = DateTime.utc(2026, 11, 30, 9);
      final machine = LivenessStateMachine(
        config: config,
        challenge: LivenessChallengeType.turnHead,
        clock: () => now,
      );

      now = now.add(const Duration(seconds: 16));
      final result = machine.update(
        const LivenessObservation(faceCount: 1, yawDegrees: 0),
      );

      expect(result.phase, LivenessPhase.failed);
      expect(result.failureReason, contains('timed out'));
    });
  });

  group('blink challenge', () {
    test('requires open eyes for neutral, a blink, then open eyes again', () {
      final machine = LivenessStateMachine(
        config: config,
        challenge: LivenessChallengeType.blink,
      );

      final eyesClosed = machine.update(
        const LivenessObservation(
          faceCount: 1,
          yawDegrees: 0,
          leftEyeOpenProbability: 0.1,
          rightEyeOpenProbability: 0.1,
        ),
      );
      expect(eyesClosed.phase, LivenessPhase.waitingForNeutralPose);

      final neutral = machine.update(
        const LivenessObservation(
          faceCount: 1,
          yawDegrees: 0,
          leftEyeOpenProbability: 0.9,
          rightEyeOpenProbability: 0.9,
        ),
      );
      expect(neutral.phase, LivenessPhase.waitingForAction);

      final blink = machine.update(
        const LivenessObservation(
          faceCount: 1,
          yawDegrees: 0,
          leftEyeOpenProbability: 0.1,
          rightEyeOpenProbability: 0.1,
        ),
      );
      expect(blink.phase, LivenessPhase.waitingForAction);
      expect(blink.instruction, contains('open your eyes'));

      final open = machine.update(
        const LivenessObservation(
          faceCount: 1,
          yawDegrees: 0,
          leftEyeOpenProbability: 0.9,
          rightEyeOpenProbability: 0.9,
        ),
      );
      expect(open.phase, LivenessPhase.passed);
    });

    test('ignores missing eye-open probabilities', () {
      final machine = LivenessStateMachine(
        config: config,
        challenge: LivenessChallengeType.blink,
      );

      final neutral = machine.update(
        const LivenessObservation(
          faceCount: 1,
          yawDegrees: 0,
          leftEyeOpenProbability: 0.9,
          rightEyeOpenProbability: 0.9,
        ),
      );
      expect(neutral.phase, LivenessPhase.waitingForAction);

      final missing = machine.update(
        const LivenessObservation(faceCount: 1, yawDegrees: 0),
      );
      expect(missing.phase, LivenessPhase.waitingForAction);
      expect(missing.instruction, LivenessChallengeType.blink.instruction);
    });
  });

  test('random challenge always returns a supported type', () {
    final random = Random(7);

    for (var index = 0; index < 20; index++) {
      expect(
        randomLivenessChallenge(random),
        isIn(LivenessChallengeType.values),
      );
    }
  });
}
