import 'package:flutter/services.dart';

/// Checks whether the bundled SFace ONNX model is actually present.
///
/// Face identity modes must never be offered when the model asset is missing:
/// the camera can open and liveness can run, but no embedding can be produced,
/// which would strand students in a face-required session.
class FaceModelAvailability {
  static const assetPath = 'assets/models/face_recognition_sface_2021dec.onnx';

  final AssetBundle _bundle;

  FaceModelAvailability({AssetBundle? bundle}) : _bundle = bundle ?? rootBundle;

  Future<bool> isInstalled() async {
    try {
      // Inspect the asset manifest rather than loading the ONNX file itself;
      // the model is tens of megabytes and must not be read just to check for
      // its presence at startup.
      final manifest = await AssetManifest.loadFromAssetBundle(_bundle);
      return manifest.listAssets().contains(assetPath);
    } catch (_) {
      // Missing manifest/asset, unreadable bundle, or no Flutter binding in a
      // unit test.
      return false;
    }
  }
}
