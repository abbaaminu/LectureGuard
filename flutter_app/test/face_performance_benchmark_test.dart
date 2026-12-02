import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:lecture_guard/models/attendance_models.dart';
import 'package:lecture_guard/services/face_matching_service.dart';
import 'package:lecture_guard/services/face_template_cache.dart';
import 'package:lecture_guard/services/face_template_encryption_service.dart';
import 'package:lecture_guard/services/face_verification_config.dart';
import 'package:lecture_guard/services/local_database_service.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

/// Host-machine benchmarks for the 300-student roster.
///
/// These measure the Dart/SQLite code paths, not a phone. Device latency and
/// memory must still be confirmed with qa/DEVICE_CHECKLIST_FACE.md; the values
/// here are a regression guard and are printed for the QA record.
void main() {
  setUpAll(sqfliteFfiInit);

  group('roster and template budget', () {
    late LocalDatabaseService database;

    setUp(() async {
      database = LocalDatabaseService(
        factory: databaseFactoryFfi,
        databasePath: inMemoryDatabasePath,
        faceTemplateEncryption: FaceTemplateEncryptionService(
          keyStorage: _MemoryFaceTemplateKeyStorage(),
        ),
      );
      await database.database;
    });

    tearDown(() => database.close());

    test('caches and reloads a 300-student roster', () async {
      final students = buildRoster(300);
      final lecture = buildLecture(studentCount: students.length);

      final cacheWatch = Stopwatch()..start();
      await database.cacheLectureRoster(lecture, students);
      cacheWatch.stop();

      final loadWatch = Stopwatch()..start();
      final roster = await database.getAlphabeticalRoster(lecture.id);
      loadWatch.stop();

      _report(
          'roster cache (300 students): ${cacheWatch.elapsedMilliseconds} ms');
      _report(
          'alphabetical roster load (300): ${loadWatch.elapsedMilliseconds} ms');

      expect(roster, hasLength(300));
      expect(roster.first.lastName, 'Álvarez000');
      expect(roster.last.studentCode, 'STU-299');
      expect(cacheWatch.elapsed, lessThan(const Duration(seconds: 30)));
      expect(loadWatch.elapsed, lessThan(const Duration(seconds: 30)));
    });

    test('keeps a 300-template cache inside the memory budget', () async {
      final students = buildRoster(300);
      final lecture = buildLecture(studentCount: students.length);
      await database.cacheLectureRoster(lecture, students);

      final embedding = encodeFaceEmbedding(
        normalizedVector(128, seed: 7),
      );
      final saveWatch = Stopwatch()..start();
      for (final student in students) {
        await database.saveFaceTemplate(
          id: 'template-${student.id}',
          studentId: student.id,
          embedding: embedding,
          modelVersion: faceEmbeddingModelVersion,
          createdBy: 'teacher-1',
        );
      }
      saveWatch.stop();

      final beforeBytes = ProcessInfo.currentRss;
      final loadWatch = Stopwatch()..start();
      final loaded = await database.getFaceTemplateEmbeddingsForStudents(
        [for (final student in students) student.id],
      );
      loadWatch.stop();
      final afterBytes = ProcessInfo.currentRss;

      final cache = FaceTemplateCache()..replaceAll(loaded.templates);
      final estimate = estimateFaceTemplateCacheBytes(loaded.templates.length);
      final measuredDelta = math.max(0, afterBytes - beforeBytes);
      final budget = faceTemplateCacheMemoryBudgetBytes;

      _report(
          'encrypt+save 300 templates: ${saveWatch.elapsedMilliseconds} ms');
      _report(
          'decrypt+decode 300 templates: ${loadWatch.elapsedMilliseconds} ms');
      _report(
        'estimated retained cache: $estimate bytes '
        '(${(estimate / 1024).toStringAsFixed(1)} KiB)',
      );
      _report(
        'measured RSS delta around load: $measuredDelta bytes '
        '(${(measuredDelta / 1024).toStringAsFixed(1)} KiB; includes transient '
        'SQLite/decrypt buffers, not just the retained cache)',
      );
      _report('cache budget: $budget bytes (${budget ~/ 1024} KiB)');

      expect(loaded.templates, hasLength(300));
      expect(loaded.unreadableCount, 0);
      expect(cache.length, 300);
      expect(cache.templateFor('student-299'), isNotNull);
      expect(estimate, lessThanOrEqualTo(budget));
      expect(saveWatch.elapsed, lessThan(const Duration(seconds: 60)));
      expect(loadWatch.elapsed, lessThan(const Duration(seconds: 30)));
    });

    test('budget estimate scales with dimensions and validates input', () {
      expect(estimateFaceTemplateCacheBytes(0), 0);
      expect(
        estimateFaceTemplateCacheBytes(300),
        300 * (128 * 8 + 512),
      );
      expect(
        estimateFaceTemplateCacheBytes(300),
        lessThan(faceTemplateCacheMemoryBudgetBytes),
      );
      expect(
        estimateFaceTemplateCacheBytes(300, dimensions: 512),
        greaterThan(faceTemplateCacheMemoryBudgetBytes),
      );
      expect(
        () => estimateFaceTemplateCacheBytes(-1),
        throwsArgumentError,
      );
      expect(
        () => estimateFaceTemplateCacheBytes(1, dimensions: 0),
        throwsArgumentError,
      );
    });
  });

  group('verification latency', () {
    const service = FaceMatchingService(FaceVerificationConfig.defaults);

    test('measures 1:1 and 300-template 1:N verification', () {
      final templates = <StudentFaceTemplate>[
        for (var index = 0; index < 300; index++)
          StudentFaceTemplate(
            id: 'template-$index',
            studentId: 'student-$index',
            modelVersion: faceEmbeddingModelVersion,
            embedding: normalizedVector(128, seed: index),
            createdAt: DateTime.utc(2026, 1, 1),
          ),
      ];
      final live = templates[150].embedding;

      for (var index = 0; index < 50; index++) {
        service.verify1to1(
          liveEmbedding: live,
          templateEmbedding: live,
        );
        service.identify(liveEmbedding: live, templates: templates);
      }

      final oneToOne = <int>[];
      for (var index = 0; index < 1000; index++) {
        final watch = Stopwatch()..start();
        final decision = service.verify1to1(
          liveEmbedding: live,
          templateEmbedding: live,
        );
        watch.stop();
        oneToOne.add(watch.elapsedMicroseconds);
        if (index == 0) {
          expect(decision.accepted, isTrue);
          expect(decision.score, closeTo(1, 1e-9));
        }
      }

      final oneToMany = <int>[];
      for (var index = 0; index < 200; index++) {
        final watch = Stopwatch()..start();
        final result = service.identify(
          liveEmbedding: live,
          templates: templates,
        );
        watch.stop();
        oneToMany.add(watch.elapsedMicroseconds);
        if (index == 0) {
          expect(result.accepted, isTrue);
          expect(result.bestMatch?.studentId, 'student-150');
        }
      }

      oneToOne.sort();
      oneToMany.sort();
      _reportLatency('1:1 verify', oneToOne);
      _reportLatency('1:N identify (300 templates)', oneToMany);

      // Generous host guards: debug JIT and shared CI runners are noisy. The
      // device checklist records the real Pass Mode latency.
      expect(_percentile(oneToOne, 0.95), lessThan(50000));
      expect(_percentile(oneToMany, 0.95), lessThan(250000));
    });
  });
}

void _reportLatency(String label, List<int> sortedMicros) {
  final p50 = _percentile(sortedMicros, 0.50) / 1000;
  final p95 = _percentile(sortedMicros, 0.95) / 1000;
  final p99 = _percentile(sortedMicros, 0.99) / 1000;
  final max = _percentile(sortedMicros, 1) / 1000;
  _report(
    '$label: p50 ${p50.toStringAsFixed(3)} ms, '
    'p95 ${p95.toStringAsFixed(3)} ms, '
    'p99 ${p99.toStringAsFixed(3)} ms, '
    'max ${max.toStringAsFixed(3)} ms (host, debug)',
  );
}

int _percentile(List<int> sorted, double percentile) {
  if (sorted.isEmpty) return 0;
  final index = ((sorted.length - 1) * percentile).round();
  return sorted[index.clamp(0, sorted.length - 1)];
}

void _report(String message) {
  // ignore: avoid_print
  print('[face-benchmark] $message');
}

List<Student> buildRoster(int count) => List<Student>.generate(
      count,
      (index) {
        final suffix = index.toString().padLeft(3, '0');
        return Student(
          id: 'student-$suffix',
          studentCode: 'STU-$suffix',
          firstName: 'Learner $suffix',
          lastName: index == 0 ? 'Álvarez000' : 'Student$suffix',
          gradeLevel: 10,
          homeroom: '10A',
        );
      },
      growable: false,
    );

Lecture buildLecture({required int studentCount}) => Lecture(
      id: 'lecture-$studentCount',
      courseCode: 'BIO-$studentCount',
      title: 'Biology $studentCount',
      teacherId: 'teacher-1',
      teacherName: 'Teacher',
      roomNumber: 'A1',
      periodNumber: 1,
      academicTerm: '2026-T1',
    );

List<double> normalizedVector(int dimensions, {required int seed}) {
  final random = math.Random(seed);
  final values = List<double>.generate(
    dimensions,
    (_) => random.nextDouble() * 2 - 1,
    growable: false,
  );
  var sum = 0.0;
  for (final value in values) {
    sum += value * value;
  }
  final length = math.sqrt(sum);
  return List<double>.generate(
    dimensions,
    (index) => values[index] / length,
    growable: false,
  );
}

class _MemoryFaceTemplateKeyStorage implements FaceTemplateKeyStorage {
  String? value;

  @override
  Future<String?> readKey() async => value;

  @override
  Future<void> writeKey(String value) async {
    this.value = value;
  }
}
