import 'face_matching_service.dart';
import 'face_verification_config.dart';

/// One person with two independent enrolments captured for evaluation.
///
/// A pair is only useful when both enrolments exist: the first-to-second score
/// estimates how well the same person matches, while every score between two
/// different people estimates the impostor distribution.
class FaceEnrolmentPair {
  final String personId;
  final String label;
  final List<double> firstEmbedding;
  final List<double> secondEmbedding;

  const FaceEnrolmentPair({
    required this.personId,
    required this.label,
    required this.firstEmbedding,
    required this.secondEmbedding,
  });

  bool get isComplete =>
      firstEmbedding.isNotEmpty &&
      secondEmbedding.isNotEmpty &&
      firstEmbedding.length == secondEmbedding.length;
}

/// One comparison between two enrolments, tagged with whether it is genuine.
class FaceScorePair {
  final String leftPersonId;
  final String rightPersonId;
  final double score;
  final bool samePerson;

  const FaceScorePair({
    required this.leftPersonId,
    required this.rightPersonId,
    required this.score,
    required this.samePerson,
  });
}

/// Acceptance counts for one candidate threshold.
class FaceThresholdRow {
  final double threshold;
  final int trueAccepts;
  final int falseRejects;
  final int falseAccepts;
  final int trueRejects;

  const FaceThresholdRow({
    required this.threshold,
    required this.trueAccepts,
    required this.falseRejects,
    required this.falseAccepts,
    required this.trueRejects,
  });

  int get samePersonComparisons => trueAccepts + falseRejects;

  int get differentPersonComparisons => falseAccepts + trueRejects;

  /// Share of impostor comparisons wrongly accepted, or null without impostors.
  double? get falseAcceptRate => differentPersonComparisons == 0
      ? null
      : falseAccepts / differentPersonComparisons;

  /// Share of genuine comparisons wrongly rejected, or null without genuines.
  double? get falseRejectRate =>
      samePersonComparisons == 0 ? null : falseRejects / samePersonComparisons;
}

/// Counts in one score bucket of the same-person / different-person histogram.
class FaceScoreBin {
  /// Inclusive lower bound.
  final double lowerBound;

  /// Exclusive upper bound, except for the final bin which includes its bound.
  final double upperBound;
  final int samePersonCount;
  final int differentPersonCount;

  const FaceScoreBin({
    required this.lowerBound,
    required this.upperBound,
    required this.samePersonCount,
    required this.differentPersonCount,
  });

  bool get isEmpty => samePersonCount == 0 && differentPersonCount == 0;
}

/// In-memory evaluation of the captured enrolments.
///
/// Nothing here is persisted. The class exists for developer builds only and
/// never stores images, frames or embeddings on disk.
class FaceMatchEvaluation {
  final List<FaceScorePair> scores;
  final List<FaceThresholdRow> thresholdTable;
  final List<FaceScoreBin> histogram;

  const FaceMatchEvaluation({
    required this.scores,
    required this.thresholdTable,
    required this.histogram,
  });

  List<FaceScorePair> get samePersonScores =>
      scores.where((pair) => pair.samePerson).toList(growable: false);

  List<FaceScorePair> get differentPersonScores =>
      scores.where((pair) => !pair.samePerson).toList(growable: false);

  bool get hasAnyScores => scores.isNotEmpty;
}

/// Builds the candidate thresholds shown in the developer table.
///
/// Starts at 0 and walks up in [step] increments, then always includes the
/// production [FaceVerificationConfig.matchThreshold] so the deployed value can
/// be compared with the measured curve.
List<double> buildFaceEvaluationThresholds({double step = 0.05}) {
  if (!step.isFinite || step <= 0 || step > 1) {
    throw ArgumentError.value(step, 'step', 'must be in (0, 1]');
  }
  final buckets = (1 / step).round();
  final values = <double>[
    for (var index = 0; index <= buckets; index++) _roundScore(index * step),
  ];
  values.add(FaceVerificationConfig.defaults.matchThreshold);
  values.sort();

  final unique = <double>[];
  for (final value in values) {
    if (unique.isEmpty || (value - unique.last).abs() > 1e-9) {
      unique.add(value);
    }
  }
  return List<double>.unmodifiable(unique);
}

/// Computes genuine and impostor score distributions and the FAR/FRR table.
///
/// Genuine scores compare the two enrolments of the same person. Impostor
/// scores compare every enrolment of one person with every enrolment of every
/// other person, so [people] must contain at least two complete pairs before
/// the false-accept side of the table has data. Cross-comparison scores are
/// correlated; the table is an exploration aid, not an accuracy claim.
///
/// Throws [ArgumentError] when an embedding is empty, lengths differ, or a
/// vector cannot be compared. No embedding values appear in the error message.
FaceMatchEvaluation evaluateFaceMatches({
  required Iterable<FaceEnrolmentPair> people,
  Iterable<double>? thresholds,
  double binWidth = 0.1,
  double minScore = -1,
  double maxScore = 1,
}) {
  final complete = <FaceEnrolmentPair>[];
  int? dimension;
  for (final person in people) {
    if (!person.isComplete) {
      throw ArgumentError(
        'Person "${person.label}" needs two non-empty enrolments of equal '
        'length.',
      );
    }
    dimension ??= person.firstEmbedding.length;
    if (person.firstEmbedding.length != dimension ||
        person.secondEmbedding.length != dimension) {
      throw ArgumentError('Face embeddings must all have the same length.');
    }
    complete.add(person);
  }

  final scores = <FaceScorePair>[];
  for (var left = 0; left < complete.length; left++) {
    final person = complete[left];
    final genuine = FaceMatchingService.cosineSimilarity(
      person.firstEmbedding,
      person.secondEmbedding,
    );
    scores.add(FaceScorePair(
      leftPersonId: person.personId,
      rightPersonId: person.personId,
      score: genuine,
      samePerson: true,
    ));

    for (var right = left + 1; right < complete.length; right++) {
      final other = complete[right];
      final mine = <List<double>>[
        person.firstEmbedding,
        person.secondEmbedding,
      ];
      final theirs = <List<double>>[
        other.firstEmbedding,
        other.secondEmbedding,
      ];
      for (final leftEmbedding in mine) {
        for (final rightEmbedding in theirs) {
          scores.add(FaceScorePair(
            leftPersonId: person.personId,
            rightPersonId: other.personId,
            score: FaceMatchingService.cosineSimilarity(
              leftEmbedding,
              rightEmbedding,
            ),
            samePerson: false,
          ));
        }
      }
    }
  }

  final candidateThresholds = thresholds == null
      ? buildFaceEvaluationThresholds()
      : thresholds.toList();
  if (candidateThresholds.isEmpty) {
    throw ArgumentError.value(
        candidateThresholds, 'thresholds', 'must not be empty');
  }
  final sortedThresholds = candidateThresholds.toList()..sort();

  final thresholdTable = <FaceThresholdRow>[];
  for (final threshold in sortedThresholds) {
    var trueAccepts = 0;
    var falseRejects = 0;
    var falseAccepts = 0;
    var trueRejects = 0;
    for (final pair in scores) {
      final accepted = pair.score >= threshold;
      if (pair.samePerson) {
        accepted ? trueAccepts++ : falseRejects++;
      } else {
        accepted ? falseAccepts++ : trueRejects++;
      }
    }
    thresholdTable.add(FaceThresholdRow(
      threshold: threshold,
      trueAccepts: trueAccepts,
      falseRejects: falseRejects,
      falseAccepts: falseAccepts,
      trueRejects: trueRejects,
    ));
  }

  return FaceMatchEvaluation(
    scores: List<FaceScorePair>.unmodifiable(scores),
    thresholdTable: List<FaceThresholdRow>.unmodifiable(thresholdTable),
    histogram: _buildHistogram(
      scores: scores,
      binWidth: binWidth,
      minScore: minScore,
      maxScore: maxScore,
    ),
  );
}

List<FaceScoreBin> _buildHistogram({
  required List<FaceScorePair> scores,
  required double binWidth,
  required double minScore,
  required double maxScore,
}) {
  if (!binWidth.isFinite || binWidth <= 0) {
    throw ArgumentError.value(binWidth, 'binWidth', 'must be positive');
  }
  if (!minScore.isFinite ||
      !maxScore.isFinite ||
      maxScore <= minScore ||
      binWidth > maxScore - minScore + 1e-9) {
    throw ArgumentError('Invalid histogram bounds.');
  }
  final binCount = ((maxScore - minScore) / binWidth).round();
  final sameCounts = List<int>.filled(binCount, 0);
  final differentCounts = List<int>.filled(binCount, 0);
  for (final pair in scores) {
    final clamped = pair.score.clamp(minScore, maxScore);
    final index =
        ((clamped - minScore) / binWidth).floor().clamp(0, binCount - 1);
    if (pair.samePerson) {
      sameCounts[index]++;
    } else {
      differentCounts[index]++;
    }
  }
  return List<FaceScoreBin>.unmodifiable([
    for (var index = 0; index < binCount; index++)
      FaceScoreBin(
        lowerBound: _roundScore(minScore + index * binWidth),
        upperBound: _roundScore(minScore + (index + 1) * binWidth),
        samePersonCount: sameCounts[index],
        differentPersonCount: differentCounts[index],
      ),
  ]);
}

double _roundScore(double value) => (value * 1000).round() / 1000;
