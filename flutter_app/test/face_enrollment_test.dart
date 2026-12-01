import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_mlkit_face_detection/google_mlkit_face_detection.dart';
import 'package:image/image.dart' as img;
import 'package:lecture_guard/models/attendance_models.dart';
import 'package:lecture_guard/screens/face_enrollment_screen.dart';
import 'package:lecture_guard/services/face_enrollment_service.dart';
import 'package:lecture_guard/services/face_template_encryption_service.dart';
import 'package:lecture_guard/services/local_database_service.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  setUpAll(sqfliteFfiInit);

  test('embedding average is unit-normalized and rejects disagreement', () {
    final average = averageNormalizedEmbeddings([
      [3, 4],
      [3, 4],
      [3, 4],
    ]);

    expect(average[0], closeTo(0.6, 1e-10));
    expect(average[1], closeTo(0.8, 1e-10));
    expect(
      () => averageNormalizedEmbeddings([
        [1, 0],
        [0, 1],
      ]),
      throwsStateError,
    );
  });

  test('quality gate rejects bad count, size, pose, eyes, light and blur', () {
    const acceptable = FaceQualityMetrics(
      faceCount: 1,
      faceWidthRatio: 0.4,
      faceHeightRatio: 0.45,
      yaw: 2,
      pitch: -2,
      roll: 1,
      leftEyeOpenProbability: 0.9,
      rightEyeOpenProbability: 0.9,
      brightness: 100,
      sharpness: 35,
      hasAlignmentLandmarks: true,
    );
    expect(FaceQualityGate.rejectionReason(acceptable), isNull);
    expect(
      FaceQualityGate.rejectionReason(
        _replaceMetrics(acceptable, faceCount: 2),
      ),
      'Show exactly one face.',
    );
    expect(
      FaceQualityGate.rejectionReason(
        _replaceMetrics(acceptable, faceWidthRatio: 0.1),
      ),
      contains('Move closer'),
    );
    expect(
      FaceQualityGate.rejectionReason(_replaceMetrics(acceptable, yaw: 24)),
      contains('Look straight'),
    );
    expect(
      FaceQualityGate.rejectionReason(
        _replaceMetrics(acceptable, leftEyeOpenProbability: 0.1),
      ),
      'Keep both eyes open.',
    );
    expect(
      FaceQualityGate.rejectionReason(
        _replaceMetrics(acceptable, brightness: 20),
      ),
      contains('Low light'),
    );
    expect(
      FaceQualityGate.rejectionReason(
        _replaceMetrics(acceptable, sharpness: 2),
      ),
      contains('blurry'),
    );
  });

  test('face template encryption produces ciphertext and round trips',
      () async {
    final storage = _MemoryKeyStorage();
    final encryption = FaceTemplateEncryptionService(keyStorage: storage);
    final plaintext = Uint8List.fromList(List.generate(512, (i) => i % 256));

    final encrypted = await encryption.encrypt(plaintext);

    expect(encrypted.ciphertext, isNot(orderedEquals(plaintext)));
    expect(
      await encryption.decrypt(encrypted),
      orderedEquals(plaintext),
    );
    expect(storage.value, isNotNull);
  });

  test('alignment puts the subject-right eye on the OpenCV image-left target',
      () async {
    const width = 200;
    const height = 200;
    final pixels = Uint8List(width * height * 3);
    for (var y = 0; y < height; y++) {
      for (var x = 0; x < width; x++) {
        final value = ((x ~/ 4) + (y ~/ 4)).isEven ? 200 : 80;
        final offset = (y * width + x) * 3;
        pixels[offset] = value;
        pixels[offset + 1] = value;
        pixels[offset + 2] = value;
      }
    }
    void paintMarker(int cx, int cy, int red, int green, int blue) {
      for (var dy = -2; dy <= 2; dy++) {
        for (var dx = -2; dx <= 2; dx++) {
          final offset = ((cy + dy) * width + (cx + dx)) * 3;
          pixels[offset] = red;
          pixels[offset + 1] = green;
          pixels[offset + 2] = blue;
        }
      }
    }

    // Subject-right landmarks are on the image-left in an unmirrored frame.
    paintMarker(80, 70, 255, 0, 0);
    paintMarker(120, 70, 0, 0, 255);
    final embedder = _MarkerInspectingEmbeddingEngine();
    final processor = FaceEnrollmentProcessor(
      detector: _FixedFaceDetector(
        const FaceObservation(
          boundingBox: Rect.fromLTWH(40, 30, 120, 140),
          yaw: 0,
          pitch: 0,
          roll: 0,
          leftEyeOpenProbability: 0.99,
          rightEyeOpenProbability: 0.99,
          landmarks: {
            FaceLandmarkType.rightEye: Offset(80, 70),
            FaceLandmarkType.leftEye: Offset(120, 70),
            FaceLandmarkType.noseBase: Offset(100, 95),
            FaceLandmarkType.rightMouth: Offset(85, 120),
            FaceLandmarkType.leftMouth: Offset(115, 120),
          },
        ),
      ),
      embedder: embedder,
    );

    final result = await processor.process(FaceEnrollmentFrame(
      width: width,
      height: height,
      rgbBytes: pixels,
    ));

    expect(result.accepted, isTrue, reason: result.rejectionReason);
    expect(embedder.redCentroidX, isNotNull);
    expect(embedder.blueCentroidX, isNotNull);
    expect(embedder.redCentroidX, lessThan(embedder.blueCentroidX! - 10));
  });

  testWidgets('camera stays closed until consent, then enrols five samples',
      (tester) async {
    final database = _MemoryEnrollmentDatabase();
    const lecture = Lecture(
      id: 'lecture-face-test',
      courseCode: 'BIO-1',
      title: 'Biology',
      teacherId: 'teacher-face-test',
      teacherName: 'Teacher',
      roomNumber: 'A1',
      periodNumber: 1,
    );
    const student = Student(
      id: 'student-face-test',
      studentCode: 'REG-1',
      firstName: 'Sam',
      lastName: 'Student',
    );
    final capture = _FakeCameraCapture();
    var cameraFactoryCalls = 0;

    await tester.pumpWidget(
      MaterialApp(
        home: FaceEnrollmentScreen(
          student: student,
          database: database,
          teacherId: lecture.teacherId,
          captureFactory: () {
            cameraFactoryCalls++;
            return capture;
          },
        ),
      ),
    );

    expect(cameraFactoryCalls, 0);
    final continueButton = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, 'Continue to camera'),
    );
    expect(continueButton.onPressed, isNull);
    await tester.tap(find.byType(CheckboxListTile));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Continue to camera'));
    await _pumpUntil(
      tester,
      () =>
          capture.opened &&
          find.text('fake camera preview').evaluate().isNotEmpty,
    );

    expect(capture.opened, isTrue);
    expect(cameraFactoryCalls, 1);
    expect(await database.getBiometricConsents(student.id), hasLength(1));
    expect(find.text('fake camera preview'), findsOneWidget);
    expect(find.text('Accepted samples: 0 of 5'), findsOneWidget);

    for (var sample = 0; sample < 5; sample++) {
      final captureButton = find.text('Capture sample ${sample + 1} of 5');
      await tester.scrollUntilVisible(
        captureButton,
        300,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.text('Capture sample ${sample + 1} of 5'));
      await _pumpUntil(
        tester,
        () =>
            find
                .text('Capture sample ${sample + 2} of 5')
                .evaluate()
                .isNotEmpty ||
            find.textContaining('queued for sync').evaluate().isNotEmpty,
      );
    }

    expect(capture.sampleCount, 5);
    expect(find.textContaining('queued for sync'), findsOneWidget);
    expect(database.templateSaves, 1);
    expect(database.templateModelVersion, faceEmbeddingModelVersion);
    final updatedRoster = await database.getAlphabeticalRoster(lecture.id);
    expect(updatedRoster.single.faceEnrolledAt, isNotNull);
    final pending = await database.getPendingFaceIdentitySync();
    expect(pending.map((row) => row['operation']),
        containsAll(['consent', 'template']));

    await tester.scrollUntilVisible(
      find.text('Delete face data'),
      300,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(find.text('Delete face data'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Delete face data'));
    await _pumpUntil(
      tester,
      () => find.textContaining('deleted locally').evaluate().isNotEmpty,
    );
    expect(
      (await database.getAlphabeticalRoster(lecture.id)).single.faceEnrolledAt,
      isNull,
    );
    expect(
      (await database.getPendingFaceIdentitySync())
          .map((row) => row['operation']),
      contains('revoke'),
    );
  });
}

class _MemoryEnrollmentDatabase extends LocalDatabaseService {
  final List<StudentBiometricConsent> consents = [];
  final List<Map<String, Object?>> pendingOperations = [];
  DateTime? _faceEnrolledAt;
  String? templateModelVersion;
  int templateSaves = 0;

  _MemoryEnrollmentDatabase()
      : super(
          factory: databaseFactoryFfi,
          databasePath: inMemoryDatabasePath,
        );

  @override
  Future<void> saveBiometricConsent(StudentBiometricConsent consent) async {
    consents.add(consent);
    pendingOperations.add({
      'operation': 'consent',
      'student_id': consent.studentId,
    });
  }

  @override
  Future<List<StudentBiometricConsent>> getBiometricConsents(
    String studentId,
  ) async =>
      consents.where((consent) => consent.studentId == studentId).toList();

  @override
  Future<void> saveFaceTemplate({
    required String id,
    required String studentId,
    required List<int> embedding,
    required String modelVersion,
    required String createdBy,
    double? qualityScore,
    DateTime? createdAt,
  }) async {
    templateSaves++;
    templateModelVersion = modelVersion;
    _faceEnrolledAt = createdAt ?? DateTime.now().toUtc();
    pendingOperations.add({
      'operation': 'template',
      'student_id': studentId,
    });
  }

  @override
  Future<void> deleteStudentFaceData(String studentId) async {
    _faceEnrolledAt = null;
    pendingOperations.add({
      'operation': 'revoke',
      'student_id': studentId,
    });
  }

  @override
  Future<List<Map<String, Object?>>> getPendingFaceIdentitySync({
    int limit = 50,
    Set<String>? operations,
  }) async =>
      pendingOperations
          .where(
            (operation) =>
                operations == null ||
                operations.contains(operation['operation']),
          )
          .take(limit)
          .toList();

  @override
  Future<List<Student>> getAlphabeticalRoster(String lectureId) async => [
        Student(
          id: 'student-face-test',
          studentCode: 'REG-1',
          firstName: 'Sam',
          lastName: 'Student',
          faceEnrolledAt: _faceEnrolledAt,
        ),
      ];
}

Future<void> _pumpUntil(
  WidgetTester tester,
  bool Function() condition,
) async {
  for (var i = 0; i < 100 && !condition(); i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
  expect(condition(), isTrue,
      reason: 'Widget did not reach the expected state.');
}

FaceQualityMetrics _replaceMetrics(
  FaceQualityMetrics source, {
  int? faceCount,
  double? faceWidthRatio,
  double? faceHeightRatio,
  double? yaw,
  double? pitch,
  double? roll,
  double? leftEyeOpenProbability,
  double? rightEyeOpenProbability,
  double? brightness,
  double? sharpness,
  bool? hasAlignmentLandmarks,
}) =>
    FaceQualityMetrics(
      faceCount: faceCount ?? source.faceCount,
      faceWidthRatio: faceWidthRatio ?? source.faceWidthRatio,
      faceHeightRatio: faceHeightRatio ?? source.faceHeightRatio,
      yaw: yaw ?? source.yaw,
      pitch: pitch ?? source.pitch,
      roll: roll ?? source.roll,
      leftEyeOpenProbability:
          leftEyeOpenProbability ?? source.leftEyeOpenProbability,
      rightEyeOpenProbability:
          rightEyeOpenProbability ?? source.rightEyeOpenProbability,
      brightness: brightness ?? source.brightness,
      sharpness: sharpness ?? source.sharpness,
      hasAlignmentLandmarks:
          hasAlignmentLandmarks ?? source.hasAlignmentLandmarks,
    );

class _MemoryKeyStorage implements FaceTemplateKeyStorage {
  String? value;

  @override
  Future<String?> readKey() async => value;

  @override
  Future<void> writeKey(String value) async => this.value = value;
}

class _FakeCameraCapture implements FaceEnrollmentCapture {
  final FaceEnrollmentProcessor processor;
  bool opened = false;
  int sampleCount = 0;

  _FakeCameraCapture()
      : processor = FaceEnrollmentProcessor(
          detector: _FakeFaceDetector(),
          embedder: _FakeEmbeddingEngine(),
        );

  @override
  Widget buildPreview(BuildContext context) => const ColoredBox(
        color: Colors.black,
        child: Center(child: Text('fake camera preview')),
      );

  @override
  Future<void> open() async => opened = true;

  @override
  Future<FaceSampleResult> captureSample() async {
    sampleCount++;
    final result = await processor.process(_checkerboardFrame());
    return result;
  }

  FaceEnrollmentFrame _checkerboardFrame() {
    const width = 112;
    const height = 112;
    final pixels = Uint8List(width * height * 3);
    for (var y = 0; y < height; y++) {
      for (var x = 0; x < width; x++) {
        final value = (x ~/ 2 + y ~/ 2).isEven ? 220 : 80;
        final offset = (y * width + x) * 3;
        pixels[offset] = value;
        pixels[offset + 1] = value;
        pixels[offset + 2] = value;
      }
    }
    return FaceEnrollmentFrame(width: width, height: height, rgbBytes: pixels);
  }

  @override
  Future<void> close() async {}
}

class _FakeFaceDetector implements FaceDetectionEngine {
  @override
  Future<List<FaceObservation>> detect(FaceEnrollmentFrame frame) async => [
        const FaceObservation(
          boundingBox: Rect.fromLTWH(10, 10, 92, 92),
          yaw: 0,
          pitch: 0,
          roll: 0,
          leftEyeOpenProbability: 0.99,
          rightEyeOpenProbability: 0.99,
          landmarks: {
            FaceLandmarkType.leftEye: Offset(72, 40),
            FaceLandmarkType.rightEye: Offset(34, 40),
            FaceLandmarkType.noseBase: Offset(53, 58),
            FaceLandmarkType.leftMouth: Offset(68, 75),
            FaceLandmarkType.rightMouth: Offset(39, 75),
          },
        ),
      ];

  @override
  Future<void> close() async {}
}

class _FixedFaceDetector implements FaceDetectionEngine {
  final FaceObservation observation;

  const _FixedFaceDetector(this.observation);

  @override
  Future<List<FaceObservation>> detect(FaceEnrollmentFrame frame) async =>
      [observation];

  @override
  Future<void> close() async {}
}

class _MarkerInspectingEmbeddingEngine implements FaceEmbeddingEngine {
  double? redCentroidX;
  double? blueCentroidX;

  @override
  Future<List<double>> embed(img.Image alignedFace) async {
    var redTotal = 0.0;
    var redCount = 0;
    var blueTotal = 0.0;
    var blueCount = 0;
    for (var y = 0; y < alignedFace.height; y++) {
      for (var x = 0; x < alignedFace.width; x++) {
        final pixel = alignedFace.getPixel(x, y);
        if (pixel.r > 200 && pixel.g < 60 && pixel.b < 60) {
          redTotal += x;
          redCount++;
        } else if (pixel.b > 200 && pixel.r < 60 && pixel.g < 60) {
          blueTotal += x;
          blueCount++;
        }
      }
    }
    if (redCount > 0) redCentroidX = redTotal / redCount;
    if (blueCount > 0) blueCentroidX = blueTotal / blueCount;
    return List<double>.filled(128, 1);
  }

  @override
  Future<void> close() async {}
}

class _FakeEmbeddingEngine implements FaceEmbeddingEngine {
  @override
  Future<List<double>> embed(img.Image alignedFace) async =>
      List<double>.filled(128, 1);

  @override
  Future<void> close() async {}
}
