# Release checklist

- [ ] Run `flutter analyze`, `flutter test`, SQL suites, and `flutter build apk --debug`.
- [ ] Verify consent is persisted before opening the camera; confirm no photo/frame is written to disk.
- [ ] On physical Android and iOS devices, verify front-camera selection, permission denial, low light, app background/resume, sample quality checks, and deletion/revocation. **NOT VERIFIED until device-tested.**
- [ ] Verify the SFace asset is 38,696,353 bytes with SHA-256 `0ba9fbfa01b5270c96627c4ef784da859931e02f04419c829e83484087c34e79`.
- [ ] Review OpenCV Zoo SFace training-data provenance and rights. **Commercial release is blocked** until the training-data provenance is confirmed and the required commercial-use rights are documented.
- [ ] Keep face matching disabled until its own privacy, fallback, and device validation work is complete.
