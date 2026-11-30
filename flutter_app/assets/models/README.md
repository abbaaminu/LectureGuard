# Face embedding model

- **Model:** SFace `face_recognition_sface_2021dec.onnx`, FP32, 128-dimensional output.
- **Pinned source:** [OpenCV Zoo, commit `ba91a3b91d00d76e86540d4013f944bd6b514e39`](https://github.com/opencv/opencv_zoo/tree/ba91a3b91d00d76e86540d4013f944bd6b514e39/models/face_recognition_sface)
- **Model file:** [face_recognition_sface_2021dec.onnx](https://github.com/opencv/opencv_zoo/raw/ba91a3b91d00d76e86540d4013f944bd6b514e39/models/face_recognition_sface/face_recognition_sface_2021dec.onnx)
- **Model version:** OpenCV Zoo `2021dec` SFace FP32, 128 dimensions.
- **License:** Apache License 2.0. The upstream model directory says all files in that directory are Apache 2.0; the unmodified license text is included as [LICENSE](./LICENSE).
- **Expected size:** 38,696,353 bytes.
- **Expected SHA-256:** `0ba9fbfa01b5270c96627c4ef784da859931e02f04419c829e83484087c34e79`.
- **Runtime:** `flutter_onnxruntime`; the model remains replaceable at this asset path.

The model's training-data provenance is unconfirmed. The Apache 2.0 model-directory license does not resolve rights in the training data. This model is approved only for development and internal pilot testing, **not commercial release**, until that provenance and commercial rights have been reviewed.

Only face embeddings are persisted, encrypted with AES-GCM. Camera frame and aligned-crop buffers are zeroed after processing and are never written to disk.
