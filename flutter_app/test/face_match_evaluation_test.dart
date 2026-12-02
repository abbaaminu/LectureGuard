import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:lecture_guard/services/face_match_evaluation.dart';
import 'package:lecture_guard/services/face_verification_config.dart';

void main() {
  group('buildFaceEvaluationThresholds', () {
    test('is sorted, deduplicated and includes the production default', () {
      final thresholds = buildFaceEvaluationThresholds();

      expect(thresholds.first, 0);
      expect(thresholds.last, 1);
      expect(
        thresholds,
        contains(FaceVerificationConfig.defaults.matchThreshold),
      );
      for (var index = 1; index < thresholds.length; index++) {
        expect(thresholds[index], greaterThan(thresholds[index - 1]));
      }
    });

    test('rejects an invalid step', () {
      expect(() => buildFaceEvaluationThresholds(step: 0), throwsArgumentError);
      expect(
        () => buildFaceEvaluationThresholds(step: 2),
        throwsArgumentError,
      );
    });
  });

  group('evaluateFaceMatches', () {
    final personA = FaceEnrolmentPair(
      personId: 'a',
      label: 'Person A',
      firstEmbedding: const [1, 0, 0, 0],
      secondEmbedding: normalize(const [0.99, 0.05, 0, 0]),
    );
    final personB = FaceEnrolmentPair(
      personId: 'b',
      label: 'Person B',
      firstEmbedding: const [0.6, 0.8, 0, 0],
      secondEmbedding: normalize(const [0.62, 0.78, 0, 0]),
    );

    test('computes genuine and cross-person comparisons', () {
      final evaluation = evaluateFaceMatches(
        people: [personA, personB],
        thresholds: const [0.5, 0.9],
      );

      expect(evaluation.samePersonScores, hasLength(2));
      expect(evaluation.differentPersonScores, hasLength(4));
      expect(evaluation.scores, hasLength(6));
      expect(
        evaluation.samePersonScores.every((pair) => pair.samePerson),
        isTrue,
      );
      expect(
        evaluation.differentPersonScores.every((pair) => !pair.samePerson),
        isTrue,
      );

      final low = evaluation.thresholdTable.first;
      expect(low.threshold, 0.5);
      expect(low.trueAccepts, 2);
      expect(low.falseRejects, 0);
      expect(low.falseAccepts, 4);
      expect(low.trueRejects, 0);
      expect(low.falseAcceptRate, 1);
      expect(low.falseRejectRate, 0);

      final high = evaluation.thresholdTable.last;
      expect(high.threshold, 0.9);
      expect(high.trueAccepts, 2);
      expect(high.falseRejects, 0);
      expect(high.falseAccepts, 0);
      expect(high.trueRejects, 4);
      expect(high.falseAcceptRate, 0);
      expect(high.falseRejectRate, 0);
    });

    test('counts every enrolment combination for each person pair', () {
      final third = FaceEnrolmentPair(
        personId: 'c',
        label: 'Person C',
        firstEmbedding: const [0, 1, 0, 0],
        secondEmbedding: normalize(const [0.02, 0.99, 0, 0]),
      );

      final evaluation = evaluateFaceMatches(
        people: [personA, personB, third],
        thresholds: const [0.5],
      );

      expect(evaluation.samePersonScores, hasLength(3));
      expect(evaluation.differentPersonScores, hasLength(12));
      expect(
        evaluation.thresholdTable.single.samePersonComparisons,
        3,
      );
      expect(
        evaluation.thresholdTable.single.differentPersonComparisons,
        12,
      );
    });

    test('histogram contains every comparison exactly once', () {
      final evaluation = evaluateFaceMatches(
        people: [personA, personB],
        thresholds: const [0.5],
        binWidth: 0.5,
      );

      expect(evaluation.histogram, hasLength(4));
      final sameTotal = evaluation.histogram
          .fold<int>(0, (sum, bin) => sum + bin.samePersonCount);
      final differentTotal = evaluation.histogram
          .fold<int>(0, (sum, bin) => sum + bin.differentPersonCount);
      expect(sameTotal, 2);
      expect(differentTotal, 4);
    });

    test('reports unavailable rates when a class has one person', () {
      final evaluation = evaluateFaceMatches(
        people: [personA],
        thresholds: const [0.5],
      );

      final row = evaluation.thresholdTable.single;
      expect(row.samePersonComparisons, 1);
      expect(row.differentPersonComparisons, 0);
      expect(row.falseAcceptRate, isNull);
      expect(row.falseRejectRate, 0);
    });

    test('rejects incomplete or mismatched enrolments without echoing values',
        () {
      expect(
        () => evaluateFaceMatches(people: [
          FaceEnrolmentPair(
            personId: 'incomplete',
            label: 'Incomplete',
            firstEmbedding: const [1, 0],
            secondEmbedding: const [],
          ),
        ]),
        throwsA(
          isA<ArgumentError>().having(
            (error) => error.message,
            'message',
            contains('Incomplete'),
          ),
        ),
      );

      expect(
        () => evaluateFaceMatches(people: [
          personA,
          FaceEnrolmentPair(
            personId: 'wrong-length',
            label: 'Wrong length',
            firstEmbedding: const [1, 0, 0],
            secondEmbedding: const [1, 0, 0],
          ),
        ]),
        throwsArgumentError,
      );
    });

    test('rejects an empty threshold list', () {
      expect(
        () => evaluateFaceMatches(people: [personA], thresholds: const []),
        throwsArgumentError,
      );
    });
  });
}

List<double> normalize(List<double> values) {
  var sum = 0.0;
  for (final value in values) {
    sum += value * value;
  }
  final length = math.sqrt(sum);
  return [for (final value in values) value / length];
}
