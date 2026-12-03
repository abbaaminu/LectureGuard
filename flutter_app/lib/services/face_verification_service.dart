import 'dart:async';
import 'dart:io';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';

import 'face_enrollment_service.dart';
import 'face_liveness_service.dart';

/// Minimal frame source used by the verification flow.
///
/// The camera implementation and test fakes both provide this seam, so the
/// liveness/attempt/cooldown/fallback path can run without a physical camera.
abstract interface class FaceVerificationFrameSource {
  Stream<LivenessObservation> get observations;

  Future<FaceSampleResult> captureSample();

  Future<void> close();
}

/// Camera adapter for Pass Mode verification.
///
/// The stream is used twice: low-cost face observations drive the liveness
/// state machine, and only after the challenge passes does [captureSample] run
/// the full quality gate and embedding model. Frames are zeroed after each
/// callback and are never stored.
abstract interface class FaceVerificationCapture
    implements FaceVerificationFrameSource {
  Widget buildPreview(BuildContext context);

  Future<void> open();
}

typedef FaceVerificationCaptureFactory = FaceVerificationCapture Function();

FaceVerificationCapture createCameraFaceVerificationCapture() =>
    CameraFaceVerificationCapture();

class CameraFaceVerificationCapture implements FaceVerificationCapture {
  final FaceEnrollmentProcessor processor;
  final StreamController<LivenessObservation> _observations =
      StreamController<LivenessObservation>.broadcast();
  CameraController? _controller;
  Completer<FaceSampleResult>? _pendingCapture;
  bool _processing = false;
  bool _closed = false;

  CameraFaceVerificationCapture({FaceEnrollmentProcessor? processor})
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
  Stream<LivenessObservation> get observations => _observations.stream;

  bool get _isStreaming => _controller?.value.isStreamingImages == true;

  @override
  Future<void> open() async {
    if (_closed) {
      throw StateError('This camera session was already closed.');
    }
    if (_controller != null) return;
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
      if (_closed) {
        await controller.dispose();
        _controller = null;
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
    if (!_isStreaming) {
      throw StateError('Camera is not ready. Resume camera access and retry.');
    }
    if (_pendingCapture != null) {
      throw StateError('A face sample capture is already in progress.');
    }
    final capture = Completer<FaceSampleResult>();
    _pendingCapture = capture;
    return capture.future.timeout(
      const Duration(seconds: 10),
      onTimeout: () {
        if (identical(_pendingCapture, capture)) {
          _pendingCapture = null;
        }
        return const FaceSampleResult.rejected(
          'No camera frame received. Check camera access and retry.',
        );
      },
    );
  }

  Future<void> _processCameraImage(CameraImage image) async {
    if (_processing || _closed) {
      _zeroPlanes(image);
      return;
    }
    _processing = true;
    FaceEnrollmentFrame? frame;
    final pending = _pendingCapture;
    try {
      frame = decodeCameraImage(
        image,
        sensorOrientation: _controller?.description.sensorOrientation ?? 0,
      );
      if (pending != null && !pending.isCompleted) {
        final result = await processor.process(frame);
        if (identical(_pendingCapture, pending) && !pending.isCompleted) {
          _pendingCapture = null;
          pending.complete(result);
        }
      } else {
        final faces = await processor.detector.detect(frame);
        if (!_observations.isClosed) {
          if (faces.length == 1) {
            final face = faces.single;
            _observations.add(LivenessObservation(
              faceCount: 1,
              yawDegrees: face.yaw,
              pitchDegrees: face.pitch,
              rollDegrees: face.roll,
              leftEyeOpenProbability: face.leftEyeOpenProbability,
              rightEyeOpenProbability: face.rightEyeOpenProbability,
            ));
          } else {
            _observations.add(LivenessObservation.noFace(faces.length));
          }
        }
      }
    } catch (error, stackTrace) {
      if (pending != null && !pending.isCompleted) {
        _pendingCapture = null;
        pending.completeError(error, stackTrace);
      } else if (!_observations.isClosed) {
        _observations.addError(error, stackTrace);
      }
    } finally {
      frame?.clear();
      _zeroPlanes(image);
      _processing = false;
    }
  }

  void _zeroPlanes(CameraImage image) {
    for (final plane in image.planes) {
      plane.bytes.fillRange(0, plane.bytes.length, 0);
    }
  }

  @override
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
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
    await _observations.close();
    await processor.detector.close();
    await processor.embedder.close();
  }
}
