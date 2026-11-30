import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:flutter_onnxruntime/flutter_onnxruntime.dart';
import 'package:google_mlkit_face_detection/google_mlkit_face_detection.dart';
import 'package:image/image.dart' as img;

export 'face_template_cache.dart' show faceEmbeddingModelVersion;

class FaceQualityMetrics {
  final int faceCount;
  final double faceWidthRatio;
  final double faceHeightRatio;
  final double? yaw;
  final double? pitch;
  final double? roll;
  final double? leftEyeOpenProbability;
  final double? rightEyeOpenProbability;
  final double brightness;
  final double sharpness;
  final bool hasAlignmentLandmarks;

  const FaceQualityMetrics({
    required this.faceCount,
    required this.faceWidthRatio,
    required this.faceHeightRatio,
    required this.yaw,
    required this.pitch,
    required this.roll,
    required this.leftEyeOpenProbability,
    required this.rightEyeOpenProbability,
    required this.brightness,
    required this.sharpness,
    required this.hasAlignmentLandmarks,
  });
}

class FaceQualityGate {
  static const minFaceWidthRatio = 0.24;
  static const minFaceHeightRatio = 0.28;
  static const maxHeadAngleDegrees = 18.0;
  static const minEyeOpenProbability = 0.5;
  static const minBrightness = 55.0;
  static const minSharpness = 18.0;

  static String? rejectionReason(FaceQualityMetrics metrics) {
    if (metrics.faceCount != 1) return 'Show exactly one face.';
    if (metrics.faceWidthRatio < minFaceWidthRatio ||
        metrics.faceHeightRatio < minFaceHeightRatio) {
      return 'Move closer until your face fills the oval.';
    }
    if (metrics.yaw == null ||
        metrics.pitch == null ||
        metrics.roll == null ||
        metrics.yaw!.abs() > maxHeadAngleDegrees ||
        metrics.pitch!.abs() > maxHeadAngleDegrees ||
        metrics.roll!.abs() > maxHeadAngleDegrees) {
      return 'Look straight at the camera and keep your head level.';
    }
    if (metrics.leftEyeOpenProbability == null ||
        metrics.rightEyeOpenProbability == null ||
        metrics.leftEyeOpenProbability! < minEyeOpenProbability ||
        metrics.rightEyeOpenProbability! < minEyeOpenProbability) {
      return 'Keep both eyes open.';
    }
    if (metrics.brightness < minBrightness) {
      return 'Low light. Move to a brighter place.';
    }
    if (metrics.sharpness < minSharpness) {
      return 'Hold still; the image is blurry.';
    }
    if (!metrics.hasAlignmentLandmarks) {
      return 'Face landmarks are unclear. Centre your face and try again.';
    }
    return null;
  }
}

List<double> averageNormalizedEmbeddings(
  List<List<double>> embeddings, {
  double minimumPairwiseCosine = 0.65,
}) {
  if (embeddings.isEmpty) {
    throw ArgumentError('At least one sample is required.');
  }
  final dimensions = embeddings.first.length;
  if (dimensions == 0) throw ArgumentError('Embeddings cannot be empty.');
  if (embeddings.any((sample) =>
      sample.length != dimensions || sample.any((value) => !value.isFinite))) {
    throw ArgumentError(
        'Embeddings must have equal dimensions and finite values.');
  }

  final normalized = embeddings.map(_normalize).toList();
  for (var i = 0; i < normalized.length; i++) {
    for (var j = i + 1; j < normalized.length; j++) {
      if (_cosine(normalized[i], normalized[j]) < minimumPairwiseCosine) {
        throw StateError('Face samples disagree. Please capture them again.');
      }
    }
  }

  final mean = List<double>.filled(dimensions, 0);
  for (final sample in normalized) {
    for (var i = 0; i < dimensions; i++) {
      mean[i] += sample[i] / normalized.length;
    }
  }
  return _normalize(mean);
}

List<double> _normalize(List<double> values) {
  final magnitude = math.sqrt(values.fold<double>(
    0,
    (sum, value) => sum + value * value,
  ));
  if (magnitude == 0 || !magnitude.isFinite) {
    throw ArgumentError('Embedding must have a finite non-zero norm.');
  }
  return values.map((value) => value / magnitude).toList();
}

double _cosine(List<double> a, List<double> b) {
  return a.indexed.fold<double>(
    0,
    (sum, entry) => sum + entry.$2 * b[entry.$1],
  );
}

class FaceEnrollmentSample {
  final List<double> embedding;
  final double qualityScore;

  const FaceEnrollmentSample(this.embedding, this.qualityScore);
}

class FaceSampleResult {
  final FaceEnrollmentSample? sample;
  final String? rejectionReason;

  const FaceSampleResult.accepted(FaceEnrollmentSample this.sample)
      : rejectionReason = null;
  const FaceSampleResult.rejected(this.rejectionReason) : sample = null;

  bool get accepted => sample != null;
}

class FaceEnrollmentFrame {
  final int width;
  final int height;
  final Uint8List rgbBytes;

  FaceEnrollmentFrame({
    required this.width,
    required this.height,
    required this.rgbBytes,
  });

  void clear() => rgbBytes.fillRange(0, rgbBytes.length, 0);
}

class FaceObservation {
  final ui.Rect boundingBox;
  final double? yaw;
  final double? pitch;
  final double? roll;
  final double? leftEyeOpenProbability;
  final double? rightEyeOpenProbability;
  final Map<FaceLandmarkType, ui.Offset> landmarks;

  const FaceObservation({
    required this.boundingBox,
    required this.yaw,
    required this.pitch,
    required this.roll,
    required this.leftEyeOpenProbability,
    required this.rightEyeOpenProbability,
    required this.landmarks,
  });
}

abstract interface class FaceDetectionEngine {
  Future<List<FaceObservation>> detect(FaceEnrollmentFrame frame);
  Future<void> close();
}

abstract interface class FaceEmbeddingEngine {
  Future<List<double>> embed(img.Image alignedFace);
  Future<void> close();
}

class MlKitFaceDetectionEngine implements FaceDetectionEngine {
  final FaceDetector _detector = FaceDetector(
    options: FaceDetectorOptions(
      enableClassification: true,
      enableLandmarks: true,
      performanceMode: FaceDetectorMode.accurate,
      minFaceSize: 0.2,
    ),
  );

  @override
  Future<List<FaceObservation>> detect(FaceEnrollmentFrame frame) async {
    final pixels = img.Image.fromBytes(
      width: frame.width,
      height: frame.height,
      bytes: frame.rgbBytes.buffer,
      numChannels: 3,
      order: img.ChannelOrder.rgb,
    );
    final inputBytes = Platform.isAndroid ? _toNv21(pixels) : _toBgra(pixels);
    final input = InputImage.fromBytes(
      bytes: inputBytes,
      metadata: InputImageMetadata(
        size: ui.Size(frame.width.toDouble(), frame.height.toDouble()),
        rotation: InputImageRotation.rotation0deg,
        format: Platform.isAndroid
            ? InputImageFormat.nv21
            : InputImageFormat.bgra8888,
        bytesPerRow: Platform.isAndroid ? frame.width : frame.width * 4,
      ),
    );
    try {
      final faces = await _detector.processImage(input);
      return faces
          .map(
            (face) => FaceObservation(
              boundingBox: face.boundingBox,
              yaw: face.headEulerAngleY,
              pitch: face.headEulerAngleX,
              roll: face.headEulerAngleZ,
              leftEyeOpenProbability: face.leftEyeOpenProbability,
              rightEyeOpenProbability: face.rightEyeOpenProbability,
              landmarks: {
                for (final type in FaceLandmarkType.values)
                  if (face.landmarks[type]?.position case final point?)
                    type: ui.Offset(point.x.toDouble(), point.y.toDouble()),
              },
            ),
          )
          .toList();
    } finally {
      inputBytes.fillRange(0, inputBytes.length, 0);
      pixels.data?.toUint8List().fillRange(
            0,
            pixels.data!.toUint8List().length,
            0,
          );
    }
  }

  @override
  Future<void> close() => _detector.close();

  Uint8List _toBgra(img.Image pixels) {
    final output = Uint8List(pixels.width * pixels.height * 4);
    var index = 0;
    for (final pixel in pixels) {
      output[index++] = pixel.b.toInt();
      output[index++] = pixel.g.toInt();
      output[index++] = pixel.r.toInt();
      output[index++] = 255;
    }
    return output;
  }

  Uint8List _toNv21(img.Image pixels) {
    final width = pixels.width;
    final height = pixels.height;
    final output = Uint8List(width * height * 3 ~/ 2);
    var yIndex = 0;
    var uvIndex = width * height;
    for (var row = 0; row < height; row++) {
      for (var column = 0; column < width; column++) {
        final pixel = pixels.getPixel(column, row);
        final red = pixel.r.toDouble();
        final green = pixel.g.toDouble();
        final blue = pixel.b.toDouble();
        output[yIndex++] = _clampByte(
          ((66 * red + 129 * green + 25 * blue + 128) / 256) + 16,
        );
        if (row.isEven && column.isEven && uvIndex + 1 < output.length) {
          output[uvIndex++] = _clampByte(
            ((112 * red - 94 * green - 18 * blue + 128) / 256) + 128,
          );
          output[uvIndex++] = _clampByte(
            ((-38 * red - 74 * green + 112 * blue + 128) / 256) + 128,
          );
        }
      }
    }
    return output;
  }

  int _clampByte(double value) => value.round().clamp(0, 255).toInt();
}

class SFaceOnnxEmbeddingEngine implements FaceEmbeddingEngine {
  OnnxRuntime? _runtime;
  OrtSession? _session;

  Future<OrtSession> _load() async {
    return _session ??=
        await (_runtime ??= OnnxRuntime()).createSessionFromAsset(
      'assets/models/face_recognition_sface_2021dec.onnx',
      options: OrtSessionOptions(intraOpNumThreads: 2),
    );
  }

  @override
  Future<List<double>> embed(img.Image alignedFace) async {
    final session = await _load();
    // OpenCV Zoo's FaceRecognizerSF::feature() runs
    // blobFromImage(image, scale=1, size=112x112, mean=0, swapRB=true).
    // OpenCV supplies a BGR image, so swapRB leaves the network expecting RGB
    // in [0, 255] with no mean subtraction. `alignedFace` is already RGB, so
    // feed R, G, B in that order without scaling.
    // Keep this in sync with
    // https://github.com/opencv/opencv/blob/4.x/modules/objdetect/src/face_recognize.cpp
    final input = Float32List(3 * 112 * 112);
    for (var y = 0; y < 112; y++) {
      for (var x = 0; x < 112; x++) {
        final pixel = alignedFace.getPixel(x, y);
        final offset = y * 112 + x;
        input[offset] = pixel.r.toDouble();
        input[112 * 112 + offset] = pixel.g.toDouble();
        input[2 * 112 * 112 + offset] = pixel.b.toDouble();
      }
    }
    final tensor = await OrtValue.fromList(input, [1, 3, 112, 112]);
    try {
      final outputs = await session.run({session.inputNames.first: tensor});
      try {
        final vector =
            (await outputs[session.outputNames.first]!.asFlattenedList())
                .cast<num>()
                .map((value) => value.toDouble())
                .toList();
        if (vector.length != 128) {
          throw StateError(
              'SFace returned ${vector.length} values, expected 128.');
        }
        return vector;
      } finally {
        for (final output in outputs.values) {
          await output.dispose();
        }
      }
    } finally {
      input.fillRange(0, input.length, 0);
      await tensor.dispose();
    }
  }

  @override
  Future<void> close() async {
    await _session?.close();
    _session = null;
  }
}

class FaceEnrollmentProcessor {
  final FaceDetectionEngine detector;
  final FaceEmbeddingEngine embedder;

  const FaceEnrollmentProcessor({
    required this.detector,
    required this.embedder,
  });

  Future<FaceSampleResult> process(FaceEnrollmentFrame frame) async {
    img.Image? source;
    img.Image? aligned;
    try {
      final observations = await detector.detect(frame);
      if (observations.length != 1) {
        return FaceSampleResult.rejected('Show exactly one face.');
      }
      final face = observations.single;
      final box = face.boundingBox;
      final left = box.left.floor().clamp(0, frame.width - 1);
      final top = box.top.floor().clamp(0, frame.height - 1);
      final right = box.right.ceil().clamp(left + 1, frame.width);
      final bottom = box.bottom.ceil().clamp(top + 1, frame.height);
      source = img.Image.fromBytes(
        width: frame.width,
        height: frame.height,
        bytes: frame.rgbBytes.buffer,
        numChannels: 3,
        order: img.ChannelOrder.rgb,
      );
      final lightAndFocus = _imageQuality(source, left, top, right, bottom);
      final metrics = FaceQualityMetrics(
        faceCount: 1,
        faceWidthRatio: box.width / frame.width,
        faceHeightRatio: box.height / frame.height,
        yaw: face.yaw,
        pitch: face.pitch,
        roll: face.roll,
        leftEyeOpenProbability: face.leftEyeOpenProbability,
        rightEyeOpenProbability: face.rightEyeOpenProbability,
        brightness: lightAndFocus.$1,
        sharpness: lightAndFocus.$2,
        hasAlignmentLandmarks: _alignmentPoints(face).length == 5,
      );
      final rejection = FaceQualityGate.rejectionReason(metrics);
      if (rejection != null) return FaceSampleResult.rejected(rejection);

      aligned = _align(source, _alignmentPoints(face));
      final embedding = await embedder.embed(aligned);
      final magnitude = math.sqrt(embedding.fold<double>(
        0,
        (sum, value) => sum + value * value,
      ));
      if (embedding.length != 128 ||
          magnitude == 0 ||
          !magnitude.isFinite ||
          embedding.any((value) => !value.isFinite)) {
        throw StateError('SFace returned an invalid embedding.');
      }
      return FaceSampleResult.accepted(
        FaceEnrollmentSample(
          _normalize(embedding),
          (metrics.brightness / 255).clamp(0, 1) *
              (metrics.sharpness / 80).clamp(0, 1),
        ),
      );
    } finally {
      frame.clear();
      source?.data?.toUint8List().fillRange(
            0,
            source.data!.toUint8List().length,
            0,
          );
      aligned?.data?.toUint8List().fillRange(
            0,
            aligned.data!.toUint8List().length,
            0,
          );
    }
  }

  List<ui.Offset> _alignmentPoints(FaceObservation face) {
    // ML Kit documents LEFT/RIGHT from the subject's perspective, while the
    // OpenCV SFace target below is ordered image-left first. Camera analysis
    // buffers are not mirrored (only the on-screen preview may be), so the
    // subject's right eye/mouth corner is on the image-left and maps to the
    // first target pair.
    const required = [
      FaceLandmarkType.rightEye,
      FaceLandmarkType.leftEye,
      FaceLandmarkType.noseBase,
      FaceLandmarkType.rightMouth,
      FaceLandmarkType.leftMouth,
    ];
    final points = <ui.Offset>[];
    for (final type in required) {
      final point = face.landmarks[type];
      if (point == null) return const [];
      points.add(point);
    }
    return points;
  }

  (double, double) _imageQuality(
    img.Image image,
    int left,
    int top,
    int right,
    int bottom,
  ) {
    final gray = <double>[];
    var brightnessTotal = 0.0;
    for (var y = top; y < bottom; y++) {
      for (var x = left; x < right; x++) {
        final pixel = image.getPixel(x, y);
        final value = 0.299 * pixel.r + 0.587 * pixel.g + 0.114 * pixel.b;
        gray.add(value);
        brightnessTotal += value;
      }
    }
    final mean = brightnessTotal / gray.length;
    var laplacianTotal = 0.0;
    var laplacianSquaredTotal = 0.0;
    var count = 0;
    final width = right - left;
    final height = bottom - top;
    for (var y = 1; y < height - 1; y++) {
      for (var x = 1; x < width - 1; x++) {
        final index = y * width + x;
        final laplacian = gray[index - width] +
            gray[index - 1] +
            gray[index + 1] +
            gray[index + width] -
            4 * gray[index];
        laplacianTotal += laplacian;
        laplacianSquaredTotal += laplacian * laplacian;
        count++;
      }
    }
    if (count == 0) return (mean, 0);
    final laplacianMean = laplacianTotal / count;
    return (
      mean,
      laplacianSquaredTotal / count - laplacianMean * laplacianMean
    );
  }

  img.Image _align(img.Image source, List<ui.Offset> sourcePoints) {
    const target = [
      ui.Offset(38.2946, 51.6963),
      ui.Offset(73.5318, 51.5014),
      ui.Offset(56.0252, 71.7366),
      ui.Offset(41.5493, 92.3655),
      ui.Offset(70.7299, 92.2041),
    ];
    final sourceCenter = _center(sourcePoints);
    final targetCenter = _center(target);
    var denominator = 0.0;
    var aNumerator = 0.0;
    var bNumerator = 0.0;
    for (var i = 0; i < target.length; i++) {
      final sx = sourcePoints[i].dx - sourceCenter.dx;
      final sy = sourcePoints[i].dy - sourceCenter.dy;
      final tx = target[i].dx - targetCenter.dx;
      final ty = target[i].dy - targetCenter.dy;
      denominator += sx * sx + sy * sy;
      aNumerator += sx * tx + sy * ty;
      bNumerator += sx * ty - sy * tx;
    }
    if (denominator == 0) throw StateError('Face landmarks cannot be aligned.');
    final a = aNumerator / denominator;
    final b = bNumerator / denominator;
    final scaleSquared = a * a + b * b;
    final aligned = img.Image(width: 112, height: 112);
    for (var y = 0; y < 112; y++) {
      for (var x = 0; x < 112; x++) {
        final tx = x - targetCenter.dx;
        final ty = y - targetCenter.dy;
        final sx = sourceCenter.dx + (a * tx + b * ty) / scaleSquared;
        final sy = sourceCenter.dy + (-b * tx + a * ty) / scaleSquared;
        final ix = sx.round();
        final iy = sy.round();
        if (ix >= 0 && ix < source.width && iy >= 0 && iy < source.height) {
          aligned.setPixel(x, y, source.getPixel(ix, iy));
        }
      }
    }
    return aligned;
  }

  ui.Offset _center(List<ui.Offset> points) {
    return points.fold<ui.Offset>(
          ui.Offset.zero,
          (sum, point) => sum + point,
        ) /
        points.length.toDouble();
  }
}

abstract interface class FaceEnrollmentCapture {
  Widget buildPreview(BuildContext context);
  Future<void> open();
  Future<FaceSampleResult> captureSample();
  Future<void> close();
}

typedef FaceEnrollmentCaptureFactory = FaceEnrollmentCapture Function();

class CameraFaceEnrollmentCapture implements FaceEnrollmentCapture {
  final FaceEnrollmentProcessor processor;
  CameraController? _controller;
  Completer<FaceSampleResult>? _pendingCapture;
  bool _processing = false;
  bool _disposed = false;

  CameraFaceEnrollmentCapture({FaceEnrollmentProcessor? processor})
      : processor = processor ??
            FaceEnrollmentProcessor(
              detector: MlKitFaceDetectionEngine(),
              embedder: SFaceOnnxEmbeddingEngine(),
            );

  @override
  Widget buildPreview(BuildContext context) {
    final controller = _controller;
    if (controller == null || !controller.value.isInitialized) {
      return const Center(child: CircularProgressIndicator());
    }
    return CameraPreview(controller);
  }

  @override
  Future<void> open() async {
    final cameras = await availableCameras();
    CameraDescription? frontCamera;
    for (final camera in cameras) {
      if (camera.lensDirection == CameraLensDirection.front) {
        frontCamera = camera;
        break;
      }
    }
    if (frontCamera == null) {
      throw StateError('This device does not have a front-facing camera.');
    }
    final controller = CameraController(
      frontCamera,
      ResolutionPreset.medium,
      enableAudio: false,
      imageFormatGroup:
          Platform.isIOS ? ImageFormatGroup.bgra8888 : ImageFormatGroup.yuv420,
    );
    _controller = controller;
    try {
      await controller.initialize();
      if (_disposed) {
        await controller.dispose();
        return;
      }
      await controller.startImageStream(_processCameraImage);
    } on CameraException catch (error) {
      await controller.dispose();
      _controller = null;
      final errorCode = error.code.toLowerCase();
      if (errorCode.contains('permission') || errorCode.contains('denied')) {
        throw StateError(
          'Camera permission is denied. Allow camera access in device settings and try again.',
        );
      }
      rethrow;
    }
  }

  @override
  Future<FaceSampleResult> captureSample() {
    if (_controller?.value.isStreamingImages != true) {
      throw StateError('Camera is not ready. Resume camera access and retry.');
    }
    if (_pendingCapture != null) {
      throw StateError('A sample capture is already in progress.');
    }
    final capture = Completer<FaceSampleResult>();
    _pendingCapture = capture;
    return capture.future.timeout(
      const Duration(seconds: 10),
      onTimeout: () {
        _pendingCapture = null;
        return const FaceSampleResult.rejected(
          'No camera frame received. Check camera access and retry.',
        );
      },
    );
  }

  Future<void> _processCameraImage(CameraImage image) async {
    final pending = _pendingCapture;
    if (pending == null || _processing || pending.isCompleted) return;
    _processing = true;
    try {
      final frame = _frameFromCameraImage(image);
      final result = await processor.process(frame);
      if (identical(_pendingCapture, pending) && !pending.isCompleted) {
        pending.complete(result);
        _pendingCapture = null;
      }
    } catch (error) {
      if (!pending.isCompleted) {
        pending.completeError(error);
      }
      _pendingCapture = null;
    } finally {
      for (final plane in image.planes) {
        plane.bytes.fillRange(0, plane.bytes.length, 0);
      }
      _processing = false;
    }
  }

  FaceEnrollmentFrame _frameFromCameraImage(CameraImage cameraImage) {
    return decodeCameraImage(
      cameraImage,
      sensorOrientation: _controller?.description.sensorOrientation ?? 0,
    );
  }

  @override
  Future<void> close() async {
    _disposed = true;
    final pending = _pendingCapture;
    if (pending != null && !pending.isCompleted) {
      pending.completeError(StateError('Camera session was stopped.'));
    }
    _pendingCapture = null;
    final controller = _controller;
    _controller = null;
    if (controller != null) {
      if (controller.value.isStreamingImages) {
        await controller.stopImageStream();
      }
      await controller.dispose();
    }
    await processor.detector.close();
    await processor.embedder.close();
  }
}

/// Converts a camera stream image into tightly packed RGB and applies the
/// sensor rotation. Shared by enrollment and Pass Mode verification so both
/// paths feed the detector identical pixels.
FaceEnrollmentFrame decodeCameraImage(
  CameraImage cameraImage, {
  required int sensorOrientation,
}) {
  final width = cameraImage.width;
  final height = cameraImage.height;
  final rgb = Uint8List(width * height * 3);
  if (cameraImage.format.group == ImageFormatGroup.bgra8888 &&
      cameraImage.planes.isNotEmpty) {
    final plane = cameraImage.planes.first;
    for (var y = 0; y < height; y++) {
      for (var x = 0; x < width; x++) {
        final input = y * plane.bytesPerRow + x * 4;
        final output = (y * width + x) * 3;
        rgb[output] = plane.bytes[input + 2];
        rgb[output + 1] = plane.bytes[input + 1];
        rgb[output + 2] = plane.bytes[input];
      }
    }
  } else if (cameraImage.format.group == ImageFormatGroup.yuv420 &&
      cameraImage.planes.length >= 3) {
    final yPlane = cameraImage.planes[0];
    final uPlane = cameraImage.planes[1];
    final vPlane = cameraImage.planes[2];
    for (var y = 0; y < height; y++) {
      for (var x = 0; x < width; x++) {
        final yValue = yPlane.bytes[y * yPlane.bytesPerRow + x];
        final uvX = x ~/ 2;
        final uvY = y ~/ 2;
        final u = uPlane.bytes[
            uvY * uPlane.bytesPerRow + uvX * (uPlane.bytesPerPixel ?? 1)];
        final v = vPlane.bytes[
            uvY * vPlane.bytesPerRow + uvX * (vPlane.bytesPerPixel ?? 1)];
        final c = math.max(0, yValue - 16);
        final d = u - 128;
        final e = v - 128;
        final output = (y * width + x) * 3;
        rgb[output] = _clampByte((298 * c + 409 * e + 128) >> 8);
        rgb[output + 1] = _clampByte((298 * c - 100 * d - 208 * e + 128) >> 8);
        rgb[output + 2] = _clampByte((298 * c + 516 * d + 128) >> 8);
      }
    }
  } else {
    rgb.fillRange(0, rgb.length, 0);
    throw StateError('The camera returned an unsupported image format.');
  }
  if (sensorOrientation == 0) {
    return FaceEnrollmentFrame(width: width, height: height, rgbBytes: rgb);
  }
  final source = img.Image.fromBytes(
    width: width,
    height: height,
    bytes: rgb.buffer,
    numChannels: 3,
    order: img.ChannelOrder.rgb,
  );
  final rotated = img.copyRotate(source, angle: sensorOrientation);
  final result = Uint8List.fromList(
    rotated.getBytes(order: img.ChannelOrder.rgb),
  );
  rgb.fillRange(0, rgb.length, 0);
  source.data?.toUint8List().fillRange(0, source.data!.toUint8List().length, 0);
  rotated.data
      ?.toUint8List()
      .fillRange(0, rotated.data!.toUint8List().length, 0);
  return FaceEnrollmentFrame(
    width: rotated.width,
    height: rotated.height,
    rgbBytes: result,
  );
}

int _clampByte(int value) => value.clamp(0, 255).toInt();
