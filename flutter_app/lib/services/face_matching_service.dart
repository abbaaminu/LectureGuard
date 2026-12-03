import 'dart:math' as math;

import 'face_template_cache.dart';
import 'face_verification_config.dart';

/// Outcome of a 1:1 comparison.
class FaceMatchDecision {
  final bool accepted;
  final double score;
  final String? rejectionReason;

  const FaceMatchDecision({
    required this.accepted,
    required this.score,
    this.rejectionReason,
  });
}

/// Result returned to the Pass Mode verification screen.
class FaceCheckInResult {
  final bool verified;
  final bool alreadyCheckedIn;
  final String? failureCode;
  final String message;
  final double? score;
  final int attemptsRemaining;
  final Duration? cooldownRemaining;

  const FaceCheckInResult({
    required this.verified,
    required this.message,
    this.alreadyCheckedIn = false,
    this.failureCode,
    this.score,
    this.attemptsRemaining = 0,
    this.cooldownRemaining,
  });

  bool get lockedOut => failureCode == 'cooldown';
}

class FaceIdentification {
  final bool accepted;
  final StudentFaceTemplate? bestMatch;
  final double bestScore;
  final double? secondBestScore;
  final double? margin;
  final String? rejectionReason;

  const FaceIdentification({
    required this.accepted,
    required this.bestMatch,
    required this.bestScore,
    this.secondBestScore,
    this.margin,
    this.rejectionReason,
  });
}

/// Cosine/L2 comparison and the optional 1:N best-match rule.
class FaceMatchingService {
  final FaceVerificationConfig config;

  const FaceMatchingService(this.config);

  FaceMatchDecision verify1to1({
    required List<double> liveEmbedding,
    required List<double> templateEmbedding,
  }) {
    final score = cosineSimilarity(liveEmbedding, templateEmbedding);
    if (score >= config.matchThreshold) {
      return FaceMatchDecision(accepted: true, score: score);
    }
    return FaceMatchDecision(
      accepted: false,
      score: score,
      rejectionReason: 'The face did not match the enrolled template.',
    );
  }

  /// Finds the best match only when it clears both the strict threshold and the
  /// margin over the runner-up. A narrow margin means the scan is ambiguous and
  /// must fall back to tapping a name.
  FaceIdentification identify({
    required List<double> liveEmbedding,
    required Iterable<StudentFaceTemplate> templates,
  }) {
    StudentFaceTemplate? best;
    StudentFaceTemplate? second;
    var bestScore = -2.0;
    var secondScore = -2.0;

    for (final template in templates) {
      final score = cosineSimilarity(liveEmbedding, template.embedding);
      if (score > bestScore) {
        second = best;
        secondScore = bestScore;
        best = template;
        bestScore = score;
      } else if (score > secondScore) {
        second = template;
        secondScore = score;
      }
    }

    if (best == null) {
      return const FaceIdentification(
        accepted: false,
        bestMatch: null,
        bestScore: -2,
        rejectionReason: 'No enrolled face templates are available.',
      );
    }

    final hasRunnerUp = second != null;
    final scoreMargin = hasRunnerUp ? bestScore - secondScore : null;
    if (bestScore < config.quickScanThreshold) {
      return FaceIdentification(
        accepted: false,
        bestMatch: best,
        bestScore: bestScore,
        secondBestScore: hasRunnerUp ? secondScore : null,
        margin: scoreMargin,
        rejectionReason: 'The face was not recognized confidently.',
      );
    }
    if (scoreMargin != null && scoreMargin < config.quickScanMargin) {
      return FaceIdentification(
        accepted: false,
        bestMatch: best,
        bestScore: bestScore,
        secondBestScore: secondScore,
        margin: scoreMargin,
        rejectionReason:
            'Two students matched too closely. Tap your name and verify.',
      );
    }
    return FaceIdentification(
      accepted: true,
      bestMatch: best,
      bestScore: bestScore,
      secondBestScore: hasRunnerUp ? secondScore : null,
      margin: scoreMargin,
    );
  }

  /// Cosine similarity in [-1, 1]. Throws when either vector is empty, has a
  /// different length, or has zero magnitude.
  static double cosineSimilarity(List<double> a, List<double> b) {
    if (a.isEmpty || a.length != b.length) {
      throw ArgumentError(
          'Face embeddings must be non-empty and equal length.');
    }
    var dot = 0.0;
    var normA = 0.0;
    var normB = 0.0;
    for (var index = 0; index < a.length; index++) {
      final valueA = a[index];
      final valueB = b[index];
      dot += valueA * valueB;
      normA += valueA * valueA;
      normB += valueB * valueB;
    }
    if (!dot.isFinite || normA <= 1e-12 || normB <= 1e-12) {
      throw ArgumentError('Face embeddings cannot be compared.');
    }
    return dot / (math.sqrt(normA) * math.sqrt(normB));
  }

  /// Euclidean (L2) distance, retained for diagnostics and future thresholding.
  static double euclideanDistance(List<double> a, List<double> b) {
    if (a.isEmpty || a.length != b.length) {
      throw ArgumentError(
          'Face embeddings must be non-empty and equal length.');
    }
    var sum = 0.0;
    for (var index = 0; index < a.length; index++) {
      final difference = a[index] - b[index];
      sum += difference * difference;
    }
    return math.sqrt(sum);
  }
}

/// Per-student failed-attempt state for one Pass Mode session.
class FaceAttemptStatus {
  final int failedAttempts;
  final int attemptsRemaining;
  final bool lockedOut;
  final Duration cooldownRemaining;
  final DateTime? lockedUntil;

  const FaceAttemptStatus({
    required this.failedAttempts,
    required this.attemptsRemaining,
    required this.lockedOut,
    required this.cooldownRemaining,
    this.lockedUntil,
  });
}

/// Persisted subset of an attempt record. The tracker itself remains a pure
/// in-memory state machine; the database layer stores these snapshots so a
/// force-kill cannot reset the counter or cooldown.
class FaceAttemptSnapshot {
  final int failedAttempts;
  final DateTime? lockedUntil;

  const FaceAttemptSnapshot({
    required this.failedAttempts,
    this.lockedUntil,
  });
}

class _FaceAttemptRecord {
  int failures = 0;
  DateTime? lockedUntil;
}

/// Enforces the 3-strikes rule. The caller persists snapshots to SQLite.
///
/// The tracker belongs to the active session and is cleared when Pass Mode ends,
/// but [snapshotFor] lets the database keep the failed count and cooldown across
/// process death. It does not store an embedding, image or PIN.
class FaceAttemptTracker {
  final FaceVerificationConfig config;
  final DateTime Function() _clock;
  final Map<String, _FaceAttemptRecord> _records = {};

  FaceAttemptTracker({
    required this.config,
    DateTime Function() clock = DateTime.now,
  }) : _clock = clock;

  FaceAttemptStatus statusFor(String studentId) {
    final now = _clock();
    final record = _records[studentId];
    if (record == null) {
      return _openStatus(failedAttempts: 0);
    }
    final lockedUntil = record.lockedUntil;
    if (lockedUntil != null) {
      if (now.isBefore(lockedUntil)) {
        return FaceAttemptStatus(
          failedAttempts: config.maxAttemptsPerStudent,
          attemptsRemaining: 0,
          lockedOut: true,
          cooldownRemaining: lockedUntil.difference(now),
          lockedUntil: lockedUntil,
        );
      }
      _records.remove(studentId);
      return _openStatus(failedAttempts: 0);
    }
    return _openStatus(failedAttempts: record.failures);
  }

  FaceAttemptStatus registerFailure(String studentId) {
    var status = statusFor(studentId);
    if (status.lockedOut) {
      return status;
    }
    final record = _records.putIfAbsent(studentId, _FaceAttemptRecord.new);
    record.failures += 1;
    if (record.failures >= config.maxAttemptsPerStudent) {
      record.failures = config.maxAttemptsPerStudent;
      record.lockedUntil = _clock().add(config.cooldown);
    }
    status = statusFor(studentId);
    return status;
  }

  void registerSuccess(String studentId) {
    _records.remove(studentId);
  }

  /// Returns the persisted subset of a student's state, or null when no
  /// failure remains. Expired cooldowns are pruned by [statusFor] first.
  FaceAttemptSnapshot? snapshotFor(String studentId) {
    statusFor(studentId);
    final record = _records[studentId];
    if (record == null) return null;
    return FaceAttemptSnapshot(
      failedAttempts: record.failures,
      lockedUntil: record.lockedUntil,
    );
  }

  /// Rehydrates counters loaded from SQLite after an app restart.
  void restore(Map<String, FaceAttemptSnapshot> snapshots) {
    _records
      ..clear()
      ..addEntries(snapshots.entries.map((entry) {
        final record = _FaceAttemptRecord()
          ..failures = entry.value.failedAttempts
          ..lockedUntil = entry.value.lockedUntil;
        return MapEntry(entry.key, record);
      }));
  }

  void clear() {
    _records.clear();
  }

  FaceAttemptStatus _openStatus({required int failedAttempts}) {
    final remaining =
        (config.maxAttemptsPerStudent - failedAttempts).clamp(0, 1 << 30);
    return FaceAttemptStatus(
      failedAttempts: failedAttempts,
      attemptsRemaining: remaining,
      lockedOut: false,
      cooldownRemaining: Duration.zero,
    );
  }
}
