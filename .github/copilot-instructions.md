# Face identity rules (LectureGuard)
- Device fingerprint via local_auth only proves "some fingerprint enrolled on this phone was used". Never describe it as student identity.
- Student identity = face template match. Store ONLY embeddings (encrypted at rest), never photos or frames. Never log, export or print embeddings.
- Face enrolment requires recorded consent (student or guardian) before the camera opens.
- Face verification must always have a fallback: lecturer-PIN override with a reason, stored as identity_method='teacher_pin_override'.
- Attendance is written to SQLite first, then synced. Keep batches of 50 and the existing retry rules.
- RLS: no cross-table policy recursion; use SECURITY DEFINER helpers. Admins can never read raw embeddings.
- Finish every task with flutter analyze, flutter test and the SQL suites, show the output, and add tests for each change. Mark anything needing a physical device as NOT VERIFIED.