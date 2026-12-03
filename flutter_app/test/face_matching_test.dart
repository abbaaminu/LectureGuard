import 'package:flutter_test/flutter_test.dart';
import 'package:lecture_guard/services/face_matching_service.dart';
import 'package:lecture_guard/services/face_template_cache.dart';
import 'package:lecture_guard/services/face_verification_config.dart';

StudentFaceTemplate _template(String studentId, List<double> embedding) =>
    StudentFaceTemplate(
      id: 'template-$studentId',
      studentId: studentId,
      modelVersion: faceEmbeddingModelVersion,
      embedding: embedding,
      createdAt: DateTime.utc(2026, 11, 30),
    );

void main() {
  const config = FaceVerificationConfig(
    matchThreshold: 0.5,
    quickScanThreshold: 0.45,
    quickScanMargin: 0.08,
    maxAttemptsPerStudent: 3,
    cooldown: Duration(minutes: 2),
  );

  group('1:1 verification', () {
    test('accepts a score at or above the match threshold', () {
      final decision = FaceMatchingService(config).verify1to1(
        liveEmbedding: [1, 0],
        templateEmbedding: [0.8, 0.6],
      );

      expect(decision.accepted, isTrue);
      expect(decision.score, closeTo(0.8, 1e-10));
      expect(decision.rejectionReason, isNull);
    });

    test('rejects a score below the match threshold', () {
      final decision = FaceMatchingService(config).verify1to1(
        liveEmbedding: [1, 0],
        templateEmbedding: [0, 1],
      );

      expect(decision.accepted, isFalse);
      expect(decision.score, closeTo(0, 1e-10));
      expect(decision.rejectionReason, contains('did not match'));
    });

    test('rejects empty, mismatched and zero-magnitude embeddings', () {
      final service = FaceMatchingService(config);

      expect(
        () => service.verify1to1(
          liveEmbedding: const [],
          templateEmbedding: const [],
        ),
        throwsArgumentError,
      );
      expect(
        () => service.verify1to1(
          liveEmbedding: [1, 0],
          templateEmbedding: [1, 0, 0],
        ),
        throwsArgumentError,
      );
      expect(
        () => service.verify1to1(
          liveEmbedding: [0, 0],
          templateEmbedding: [1, 0],
        ),
        throwsArgumentError,
      );
    });

    test('euclidean distance is available for diagnostics', () {
      expect(
        FaceMatchingService.euclideanDistance([0, 0], [3, 4]),
        closeTo(5, 1e-10),
      );
    });
  });

  group('1:N quick scan', () {
    final service = FaceMatchingService(config);

    test('accepts a unique best match above the strict threshold', () {
      final identification = service.identify(
        liveEmbedding: [1, 0],
        templates: [
          _template('student-a', [1, 0]),
          _template('student-b', [0.5, 0.8660254]),
        ],
      );

      expect(identification.accepted, isTrue);
      expect(identification.bestMatch?.studentId, 'student-a');
      expect(identification.bestScore, closeTo(1, 1e-6));
      expect(identification.margin, closeTo(0.5, 1e-6));
      expect(identification.rejectionReason, isNull);
    });

    test('rejects when the best score misses the quick-scan threshold', () {
      final identification = service.identify(
        liveEmbedding: [1, 0],
        templates: [
          _template('student-a', [0, 1]),
          _template('student-b', [0, -1]),
        ],
      );

      expect(identification.accepted, isFalse);
      expect(identification.rejectionReason, contains('not recognized'));
    });

    test('rejects an ambiguous result without a clear margin', () {
      final nearTie = [1.0, 0.001];
      final identification = service.identify(
        liveEmbedding: [1, 0],
        templates: [
          _template('student-a', [1, 0]),
          _template('student-b', nearTie),
        ],
      );

      expect(identification.accepted, isFalse);
      expect(identification.margin, lessThan(config.quickScanMargin));
      expect(identification.rejectionReason, contains('too closely'));
    });

    test('rejects an empty template set', () {
      final identification = service.identify(
        liveEmbedding: [1, 0],
        templates: const [],
      );

      expect(identification.accepted, isFalse);
      expect(identification.bestMatch, isNull);
      expect(identification.rejectionReason, contains('No enrolled'));
    });
  });

  group('failed attempt tracker', () {
    test('locks after three failures and reopens after the cooldown', () {
      var now = DateTime.utc(2026, 11, 30, 9);
      final tracker = FaceAttemptTracker(
        config: config,
        clock: () => now,
      );

      expect(tracker.statusFor('student-a').attemptsRemaining, 3);
      expect(tracker.registerFailure('student-a').attemptsRemaining, 2);
      expect(tracker.registerFailure('student-a').attemptsRemaining, 1);
      final locked = tracker.registerFailure('student-a');
      expect(locked.lockedOut, isTrue);
      expect(locked.attemptsRemaining, 0);
      expect(locked.cooldownRemaining, const Duration(minutes: 2));

      now = now.add(const Duration(minutes: 1));
      expect(tracker.statusFor('student-a').lockedOut, isTrue);

      now = now.add(const Duration(minutes: 1));
      final reopened = tracker.statusFor('student-a');
      expect(reopened.lockedOut, isFalse);
      expect(reopened.failedAttempts, 0);
      expect(reopened.attemptsRemaining, 3);
    });

    test('a successful match clears the failure count', () {
      final tracker = FaceAttemptTracker(config: config);

      tracker.registerFailure('student-a');
      expect(tracker.statusFor('student-a').attemptsRemaining, 2);

      tracker.registerSuccess('student-a');

      expect(tracker.statusFor('student-a').attemptsRemaining, 3);
      expect(tracker.statusFor('student-a').failedAttempts, 0);
    });

    test('a snapshot restores the failed count and cooldown', () {
      var now = DateTime.utc(2026, 11, 30, 9);
      final tracker = FaceAttemptTracker(config: config, clock: () => now);
      tracker.registerFailure('student-a');
      final snapshot = tracker.snapshotFor('student-a');
      expect(snapshot?.failedAttempts, 1);
      expect(snapshot?.lockedUntil, isNull);

      final restored = FaceAttemptTracker(
        config: config,
        clock: () => now,
      )..restore({'student-a': snapshot!});
      expect(restored.statusFor('student-a').attemptsRemaining, 2);
    });

    test('a persisted cooldown survives a new tracker instance', () {
      var now = DateTime.utc(2026, 11, 30, 9);
      final tracker = FaceAttemptTracker(config: config, clock: () => now);
      tracker.registerFailure('student-a');
      tracker.registerFailure('student-a');
      tracker.registerFailure('student-a');
      final snapshot = tracker.snapshotFor('student-a')!;
      expect(snapshot.lockedUntil, isNotNull);

      final restored = FaceAttemptTracker(
        config: config,
        clock: () => now,
      )..restore({'student-a': snapshot});
      final status = restored.statusFor('student-a');
      expect(status.lockedOut, isTrue);
      expect(status.cooldownRemaining, const Duration(minutes: 2));

      now = now.add(const Duration(minutes: 2));
      expect(restored.statusFor('student-a').lockedOut, isFalse);
    });
  });
}
