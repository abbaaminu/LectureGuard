# LectureGuard

LectureGuard is an offline-first Flutter app for biometric-assisted lecture
attendance. The mobile app is in `flutter_app/`; the optional React/Vite
prototype is isolated in `web_simulation/`.

## Requirements and setup

- Flutter 3.44.6 or newer with Android tooling installed.
- Xcode and CocoaPods for iOS builds (iOS builds require macOS).
- A Supabase project configured with the migrations below.

From the repository root, copy `flutter_app/env.example.json` to
`flutter_app/env.json` and fill in the project URL and the anon/publishable
client key. `env.json` is ignored by git. Never place a Supabase
`service_role` key in the app.

```powershell
cd flutter_app
flutter pub get
flutter run --dart-define-from-file=env.json
```

The app shows a setup error screen if either Supabase value is missing, or if
`SUPABASE_URL` is not an absolute `https://` URL (the anon key is sent as a
header on every request and must never travel over plain HTTP). For Android,
release APKs require API level 24 (Android 7.0) or newer: `minSdk` follows
`flutter.minSdkVersion`, which is 24 for the Flutter version pinned in
`flutter_app/pubspec.yaml` and in CI. For iOS, configure Face ID and
background fetch capabilities as appropriate for the deployment.

## Supabase migrations

Apply these SQL files in order using the Supabase CLI or SQL editor:

1. `supabase/migrations/001_lectureguard_schema.sql` — core tables, roles,
   policies, and reporting views.
2. `supabase/migrations/002_fix_rls_and_views.sql` — recursion-safe RLS
   helpers and invoker-secure views.
3. `supabase/migrations/003_school_settings_and_analytics.sql` — school-wide
   excused-attendance preference, weekly trends, and chronic-absence paging.
4. `supabase/migrations/004_harden_teacher_submission_logs.sql` — makes the
   teacher submission log staff-only; it is read through the
   `teacher_submission_logs()` function instead of the view.
5. `supabase/migrations/005_school_settings_left_join.sql` — keeps the
   reporting views and the chronic-absence page working when the single
   `school_settings` row is missing (excused absences then use the documented
   default of not counting as attended).
6. `supabase/migrations/006_grants_and_role_provisioning.sql` — grants the
   `anon`/`authenticated` table privileges that 001-005 never added (RLS
   filters rows but does not grant access, so every anon-key request used to
   fail with `permission denied for table ...`), backfills missing profiles,
   and provisions a profile/role for each new auth user.
7. `supabase/migrations/007_teacher_update_own_lecture_schedule.sql` — lets
   teachers update timetable fields on their assigned lectures while keeping
   course identity and teacher assignment administrator-owned.
8. `supabase/migrations/008_teacher_enrollment_and_staff_scope.sql` — moves
   student enrollment to the assigned teacher, limits admin student/enrollment
   access to reporting, and permits missing grade/homeroom details.
9. `supabase/migrations/009_student_face_identity.sql` — prepares consent and
   per-student face-template tables, adds identity-method attendance fields, and
   limits raw templates to assigned teachers. Face capture and matching are
   not implemented by this migration.
10. `supabase/migrations/010_teacher_revoke_student_face_templates.sql` —
    allows an assigned teacher to revoke a student's active face templates
    without granting direct template updates.
11. `supabase/migrations/011_face_privacy_and_cloud_sync.sql` — consent-aware
    encrypted template sync, the school template-key RPC, metadata-only
    biometric audit rows, administrator purge/retention controls, and the
    `departed_at` retention clock.

### Creating staff logins

The Admin Management screen creates teacher/admin Auth users through the
`admin-create-user` Edge Function. Apply migrations through 011, set the
service-role key only as a Supabase Function secret, and deploy the function:

```powershell
supabase secrets set SUPABASE_SERVICE_ROLE_KEY=<service-role-key>
supabase functions deploy admin-create-user
```

`SUPABASE_URL` and `SUPABASE_ANON_KEY` are provided to deployed Supabase
Functions. The function verifies the caller's current `public.profiles.role`
before using the service role to create the Auth user and upsert its profile.
The Admin screen sends only the signed-in user's access token and form values;
never put the service-role key in `flutter_app/env.json` or the mobile app.
Staff logins are created with a confirmed email and the initial password set
by the administrator.

### Accounts, profiles and roles

A `public.profiles` row is created automatically for every new `auth.users`
row by the `on_auth_user_created` trigger. The role comes from
`raw_app_meta_data.role` (only the service role or a dashboard administrator
can write it); anything else, including a self-asserted
`raw_user_meta_data.role` from public sign-up, becomes `student`.

To provision or change a role, use one of these — never edit
`public.profiles` by hand:

- Dashboard → Authentication → Users → *Edit user* → *App metadata*:
  `{ "role": "teacher" }`. The `on_auth_user_role_changed` trigger copies it
  to the profile.
- SQL editor or an admin session:
  `select public.admin_set_user_role('teacher@school.edu', 'teacher');`
- Accounts that exist without any profile (imported, or created while the
  trigger was missing) are repaired with
  `select public.backfill_profiles_from_auth_users();` — it returns how many
  profiles it inserted.

Role changes are applied by the server immediately, but a user who is already
signed in keeps the cached role until they sign out and back in (or restart the
app). Both role helpers are revoked from `anon`, so the publishable key cannot
change roles. The client uses only the anon/publishable key; RLS enforces
access.

Teachers enroll students in their assigned lecture using a name and
registration number. This creates a student roster record, not a student login.
The teacher enrollment RPC checks the caller's role and lecture assignment and
creates/reactivates the corresponding enrollment. Admin Management does not
create student records or manage lecture enrollment.

Student accounts can sign in to the read-only **My Attendance** screen only
when their auth profile is linked to a student row in `students.profile_id`.
Student self-check-in is not enabled; Pass Mode remains a shared invigilator
tablet.

## Attendance and biometric limitations

Check-ins are written to local SQLite before sync. The app caches the current
roster for offline use and syncs in batches when network reachability returns.
Completed session history remains available from local SQLite.

The optional **teacher device check before leaving Pass Mode** uses `local_auth`.
It returns only a yes/no answer from the operating system: *some* biometric
credential already enrolled on the lecturer's device was presented
successfully. It does **not** verify a named person, cannot tell which teacher
or which enrolled finger/face was used, has no link to a school account, and
cannot distinguish a student's finger from the lecturer's. The app labels the
result "Teacher device check" (never "biometric verified"), does not record it
as a student identity method, and still requires the admin exit PIN after the
check passes. Treat it as a convenience gate on a shared tablet, not as
authentication of the lecturer and not as evidence about the student.

Student roster enrolment requires only a name and registration number; face
enrolment is a separate optional step. A student check-in is recorded according
to the device's identity mode as `manual`, `face_match`, or
`teacher_pin_override` with a stored reason and actor. The legacy
`device_biometric` value is only a report label for older rows and is not
produced by the Pass Mode exit check.

Student face enrollment is an explicit, consent-gated teacher action. Images
are processed in memory and not retained; only SFace embeddings are stored,
encrypted with AES-GCM in SQLite. At check-in the live embedding is compared
with the tapped student's enrolled template on-device. The approved OpenCV Zoo
SFace ONNX model is for internal pilot/development only. Its model-directory
license is Apache 2.0, but its training-data provenance is unconfirmed;
commercial release is blocked pending a separate training-data rights review.
Pass Mode remains an assisted attendance workflow, not proof of student
identity.

Face verification is a deterrent and an additional signal, not a secure
identity system. The default 1:1 cosine threshold is `0.363`. Three failed
comparisons lock that student out for two minutes and offer the lecturer-PIN
fallback. The optional 1:N quick scan is off by default; when enabled it uses a
stricter `0.45` threshold and requires an `0.08` margin over the runner-up, and
rejects ambiguous matches instead of guessing. Blink/head-turn liveness reduces
trivial photo or replay attempts but is **not** presentation-attack detection.
A head-turn challenge asks the student to face front again before the sample is
captured, so the embedding always comes from a frontal frame.
Accuracy varies with lighting, camera quality, pose, age and demographics, so a
school must validate the thresholds on its own devices and keep a
human-reviewed fallback. The thresholds live in
`flutter_app/lib/services/face_verification_config.dart`. Templates carry a
model/preprocessing version; when that version changes, older templates are
ignored and the student must be enrolled again.

### Student face workflow

**Entry points.** The lecturer opens the lecture picker and chooses *Manage face
enrolment* for a lecture. The roster screen lists every enrolled student as
"Not enrolled" or "Face enrolled · <date>"; the button enrols or re-enrols that
student. The same enrolment screen is offered from the check-in flow when a
tapped student has no usable template ("Enroll now"). Face enrolment never
replaces roster enrolment: the student exists as a name plus registration
number first, and a face template is optional.

**Consent gate.** Before the camera opens, the lecturer records who is
consenting (Student or Guardian), types the consenter's name, and ticks the
explicit consent box. The `student_biometric_consents` row (type
`self`/`guardian`, consenter, UTC timestamp) is written before the first frame.
Withdrawing consent or pressing *Delete face data* revokes the active template
locally, clears `face_enrolled_at`, queues the revocation for sync, and keeps
the consent history.

**Capture and template creation.** The front camera opens with an oval guide and
five accepted samples are required. Each frame passes the quality gate before an
embedding is computed: exactly one face, face width ≥ 0.24 and height ≥ 0.28 of
the frame, head yaw/pitch/roll within ±18°, both eyes open, brightness ≥ 55,
sharpness ≥ 18, and detectable alignment landmarks. A rejected sample shows the
reason ("Move closer...", "Look straight...", "Low light...", "Hold still...")
and is not added. The five embeddings must agree pairwise at cosine ≥ 0.65;
they are averaged, L2-normalised, and stored as an AES-GCM envelope
(`LGE1 | nonce | MAC | ciphertext`) with the model/preprocessing version
(`opencv-sface-2021dec-128-fp32-align2`) and a quality score. Raw frames and the
averaged embedding are zeroed in memory; only ciphertext is queued for sync.

**Verification at check-in.** The identity mode is a device-local setting
changed in the teacher monitor after the 4-digit lecturer PIN. Face modes are
disabled when `assets/models/face_recognition_sface_2021dec.onnx` is missing or
unreadable. In Pass Mode the student taps their name and the camera runs a
blink/head-turn liveness challenge (15 s timeout); a head-turn challenge ends
with a "face the camera" step so the submitted frame is frontal. The live
embedding is compared 1:1 with the tapped student's template:

- cosine ≥ `0.363` → the check-in is written as `face_match` with its score;
- below the threshold → retry, with 3 attempts per student and then a 2-minute
  cooldown;
- no template or exhausted attempts → the "Enroll now" / "Lecturer PIN" dialog;
  the PIN path records `teacher_pin_override` with a reason and actor;
- Face preferred falls back to lecturer attestation (`manual`) when the student
  has no usable template; Face required never silently does.

The optional 1:N quick scan is off by default and compares one live face with
every loaded roster template (threshold `0.45`, margin `0.08` over the
runner-up); ambiguous results are rejected rather than guessed.

**Match evaluation (debug only).** In debug builds the teacher monitor shows a
flask icon that opens the *Face match evaluation* screen. It captures several
consented faces, computes the pairwise score matrix, and lets an operator move
the threshold to see false-accept/false-reject effects. It writes nothing to
SQLite, the network, logs or exports, and zeroes its embeddings when it closes.
It is not built into the release UI.

On iPhone and iPad, Guided Access must be enabled and started by the device
operator, or a school MDM must apply supervised Single App Mode. Pass Mode
cannot enable Guided Access programmatically.

## Biometric data protection

Face templates are sensitive personal data and are treated as a separate,
consent-gated data set:

- **Consent first.** Enrollment requires an active `student_biometric_consents`
  row (`self` or `guardian`). Withdrawing consent immediately stops new
  template uploads and starts removal locally and on the server. For students
  under 18, obtain verifiable parental/guardian consent before enrollment.
- **Encrypted templates only.** The server never receives a raw image or a
  plaintext embedding. A template is an AES-GCM envelope
  (`LGE1 | nonce | MAC | ciphertext`) produced on the teacher's device. The
  cloud template table stores only that envelope plus non-sensitive metadata
  (model version, quality score, actor and timestamps). Images are discarded
  after in-memory processing.
- **Scoped cloud sync.** Templates are downloaded only for students in a
  teacher's assigned rosters and only while consent is active. Row-level
  security enforces the roster scope. A school-scoped key, served by the
  `ensure_school_face_template_key` definer RPC, lets the same teacher decrypt
  the envelope on another device. The RPC is available only to a teacher
  account with an active enrolment in one of its assigned lectures; an
  unassigned teacher cannot request the key. The key is never written into a
  template row, an audit row, a report or a log, and no client can select it
  from `school_biometric_settings`. An administrator can call
  `rotate_school_face_template_key` to replace it; rotation revokes active
  envelopes, clears the affected `face_enrolled_at` timestamps and requires
  those students to re-enrol. If a teacher account is compromised, remove its
  roster assignments and rotate the key.
- **Withdrawal and purge.** A teacher can withdraw consent; an administrator can
  withdraw consent and purge a student's server templates from the
  **Biometrics & Privacy** tab. The purge also clears `face_enrolled_at` and
  writes a metadata-only audit row (`consent_withdrawn`, `purged`). Other
  devices delete their local copy on the next roster sync.
- **Retention.** Administrators set `face_template_retention_months` (1-120,
  default 12). `students.departed_at` is set when a roster row is deactivated,
  and `purge_expired_face_templates()` removes templates for students who left
  longer ago than the setting, plus any template whose consent was withdrawn.
  Schedule it daily with `pg_cron`, for example:

  ```sql
  SELECT cron.schedule(
    'lectureguard-purge-face-templates',
    '0 2 * * *',
    $$SELECT public.purge_expired_face_templates();$$
  );
  ```

- **Audit without embeddings.** `student_biometric_audit` records only the
  action, actor, template id, model version, counts and a reason. It never
  stores embedding bytes or encryption material. Administrators can read the
  audit trail; no client role can insert or alter it directly.
- **Privacy-safe reporting.** History and CSV exports show the identity method
  (`face_match`, `device_biometric`, `teacher_pin_override`) and a coarse match
  band rather than a raw similarity score. No embedding, template byte or
  encryption key is included in a report or export.

These controls support the consent, security and retention duties of the
Nigeria Data Protection Act 2023 (NDPA), but they are not a legal compliance
certificate. A school must document its lawful basis, provide a privacy notice,
handle data-subject requests, assess the need for a DPIA, and obtain local
legal review before production use, especially for minors. This repository
does not provide legal advice.

## Student identity options

Pass Mode records attendance against a student row, but the app has to be told
*which* student is standing at the tablet. The device-local **identity mode**
is chosen by the lecturer after PIN confirmation and shown in the Pass Mode
header:

| Identity mode | Behaviour |
| --- | --- |
| **Teacher attested** (default) | The student taps their name and the lecturer confirms. The record uses `identity_method = 'manual'` and includes the confirming lecturer plus a reason. No camera or face model is required. |
| **Face preferred** | Face verification runs when the model is installed and that student has a template. A student without a usable template falls back to lecturer attestation for that check-in. |
| **Face required** | Face verification is the normal path; the lecturer-PIN override with a reason remains available for exceptions. |

Face modes are disabled in the teacher monitor when the bundled SFace model
asset is missing, with a message explaining that teacher-attested mode works
without a camera. Face-required also refuses to start a camera-only dead end:
if a stored face mode is encountered without the model, the lecturer-PIN
override is the only path. The lecturer can still mark Present, Late, Excused or
Absent from the teacher monitor in every mode; every such change stores
`override_by` and a reason.

**Implemented today: configurable identity mode with supervisor evidence.**
Teacher-attested check-in records `manual`; a face match records `face_match`;
a lecturer-PIN exception records `teacher_pin_override` with the reason and
actor. QR/NFC, student PIN, and BYOD self-check-in remain unimplemented. Face
matching is on-device and stores only encrypted templates; model
commercialization remains blocked pending training-data rights review.

The table below compares the available and unimplemented identity options.

| Option | How it would work | What it proves | Status in LectureGuard |
| --- | --- | --- | --- |
| Per-student QR / NFC card | The student presents their own card; the camera (QR) or NFC reader resolves the card token to a student id. | Possession of the card. | Not implemented. No scanner or NFC dependency is shipped. |
| Student-entered PIN bound to the student id | After the roster tap, the student types a short PIN that is bound to their student id (`students.id`). | Knowledge of a secret tied to one student. | Not implemented. The PIN in the app is the lecturer/admin exit and override PIN (`PinSecurityService`), never a student credential. |
| One device per student (BYOD) | Each student signs in on their own phone and checks themselves in; the session is scoped to their account. | Account possession. | Partially implemented. An admin-linked student account can sign in to a read-only **My Attendance** history; self check-in is not implemented. Pass Mode remains a shared invigilator tablet. |
| Teacher attestation | The student taps their name and the lecturer confirms the identity. | The invigilator's judgement, recorded as `identity_method = 'manual'`, `override_by`, and `override_reason`. | **Implemented and the default.** Works offline with no camera or face model. |
| Teacher-attested face verification | The invigilator taps the student, a liveness challenge runs, and the live SFace embedding is compared 1:1 with that student's enrolled template. | Similarity to the enrolled face, supervised by the invigilator. | **Implemented for internal pilot under Face preferred / Face required.** A match records `identity_method = 'face_match'`; no match, no template, or an exhausted cooldown can fall back to lecturer-PIN override with a stored reason. |
| Optional 1:N face quick scan | One live face is compared with every enrolled roster template; a unique winner checks the student in without a roster tap. | Similarity plus a clear margin over the runner-up. | **Implemented but off by default.** Requires a stricter threshold and margin, and rejects ambiguity. False matches are more likely than with a tapped 1:1 check. |
| Lecturer-PIN exception | The lecturer records a status after face verification is unavailable or fails, using the lecturer PIN and a reason. | The invigilator's explicit exception, recorded as `override_by` + `override_reason`. | **Implemented.** Records `teacher_pin_override`; it is not proof of student identity. |

## Pass Mode device lockdown

Pass Mode is not a kiosk out of the box. On Android the app calls
`startLockTask()`, and the operating system grants one of two levels:

| Level | How it is granted | Can the operator leave without the PIN? |
| --- | --- | --- |
| Screen pinning (`LOCK_TASK_MODE_PINNED`) | The default on a stock device with no device owner. | **Yes.** From Recents: **Unpin** (or Back + Recents) releases the task without asking for the app PIN. |
| Kiosk (`LOCK_TASK_MODE_LOCKED`) | A device-owner / MDM allow-lists the package with `setLockTaskPackages()`. | No. Only the device owner, or a reboot, leaves the task. |

Because Android screen pinning can be dismissed from Recents, Pass Mode on its
own is a deterrent, not an anti-cheat control. The app reports the level back to
Dart and the Pass Mode screen keeps a persistent warning banner visible for the
whole session whenever the lock did not engage; the banner is not a snackbar and
does not disappear after a few seconds.

### MDM / device-owner guide (real kiosk)

1. Enroll the attendance tablets as **fully managed devices** and make your MDM
   app the device owner. (A running app cannot promote itself to device owner;
   the device must be freshly provisioned or factory reset.)
2. From the device owner, allow-list the package for lock-task mode, e.g. in your
   DPC or MDM profile:

   ```java
   DevicePolicyManager dpm =
       (DevicePolicyManager) context.getSystemService(Context.DEVICE_POLICY_SERVICE);
   dpm.setLockTaskPackages(adminComponent, new String[] {
       "com.lectureguard.lecture_guard"
   });
   // Optional: lock down system UI while the task is running (API 28+).
   dpm.setLockTaskFeatures(adminComponent, DevicePolicyManager.LOCK_TASK_FEATURE_NONE);
   ```

3. Keep LectureGuard installed for the work profile / managed device user and
   distribute it through the MDM. `startLockTask()` then enters
   `LOCK_TASK_MODE_LOCKED`, and the Pass Mode warning banner stays hidden.
4. Verify on a provisioned device with
   `adb shell dumpsys activity activities | findstr mLockTaskModeState`: it must
   report `LOCKED`. `PINNED` means step 2 did not apply.
5. Keep the exit PIN enabled: kiosk mode blocks Recents and Home, but ending a
   session still needs an authorised exit path.

### iOS

iOS has no equivalent API. Guided Access has to be started by the device
operator (triple-click the side or top button) or by an MDM applying supervised
Single App Mode. Pass Mode cannot enable it programmatically and shows no lock
warning on iOS.

## Development and validation

```powershell
cd flutter_app
flutter analyze
flutter test
```

The GitHub Actions workflow runs Flutter analysis and tests, then applies the
migrations to a disposable PostgreSQL 16 database and executes two SQL suites:
`supabase/tests/rls_test.sql` (the committed regression suite) and
`qa/rls_verify_v3.sql` (independent QA suite covering migrations 001-011). Run
the QA suite locally from the repository root:

```powershell
psql -v ON_ERROR_STOP=1 -f qa/rls_verify_v3.sql
```

It creates the `anon`/`authenticated` cluster roles when they are missing,
applies every migration, impersonates each role and rolls everything back.

## Release builds, signing and branding

```powershell
cd flutter_app
flutter build apk --release --dart-define-from-file=env.json
```

Release builds are minified by R8. `android/app/proguard-rules.pro` keeps Room's
generated database classes, WorkManager's workers and the Flutter workmanager
plugin by name because they are resolved reflectively at startup; removing those
rules reintroduces the "LectureGuard keeps stopping" crash on launch. WorkManager
is created on demand by `LectureGuardApplication` (the default
`androidx.startup` initialiser is removed in the manifest) so a failure there is
reported by the in-app startup guard instead of killing the process.

Signing is read from `flutter_app/android/key.properties`:

```properties
storePassword=...
keyPassword=...
keyAlias=upload
storeFile=upload-keystore.jks
```

`storeFile` is resolved relative to `android/app`. Without that file the release
APK is signed with the debug key; Gradle prints a warning and the artifact must
not be published or installed as an update over a Play-signed build.

The launcher icon, adaptive/themed icons, splash mark and iOS app icons all come
from `branding/lectureguard_icon.svg`. Regenerate them after changing the
artwork (Pillow is the only requirement):

```powershell
cd flutter_app
python tool/generate_app_icons.py
```

## Installing the APK on a phone

```powershell
cd flutter_app
bash tool/build_release_apks.sh
```

The script produces exactly one artifact, the universal
`build/app/outputs/flutter-apk/app-release.apk`, verifies it with `zipalign -c`
and `apksigner verify`, prints the signer and writes
`build/app/outputs/flutter-apk/SHA256SUMS.txt` for that one file. Split per-ABI
APKs (`app-arm64-v8a-release.apk`, `app-armeabi-v7a-release.apk`,
`app-x86_64-release.apk`) are no longer built, and copies left in the output
directory by an older `--split-per-abi` run are deleted: Flutter offsets their
`versionCode` (2002/3002/4002 against 3 for the universal APK), so switching
between them reads as a downgrade to Android and the install fails. The build
also fails when the APK is unsigned, misaligned or missing the v1 (JAR)
signature — the checks that decide whether an OEM package installer accepts the
file.

Re-check the APK that is already built (seconds instead of a full build):

```powershell
bash tool/build_release_apks.sh --verify-only
```

Pass `--require-release-signing` (the CI workflow sets this automatically on
`v*` tag pushes) to make a missing `android/key.properties`, an unreadable
keystore or a debug-signed APK a hard build failure.

Check the APK against the install invariants before copying it to a phone
(applicationId, not debuggable, `arm64-v8a` + `armeabi-v7a` present, versionCode,
`zipalign`, valid v1+v2 signature, signing key):

```powershell
bash tool/check_install_readiness.sh --post-build
```

`tool/last_version_code.txt` records the build number of the last successful
build: `build_release_apks.sh` refuses to build unless `version: x.y.z+N` is
greater than it, and rewrites it to N once the build, signing, alignment and
checksum checks have all passed — commit that change with the release. Because
the APK the build just produced therefore carries
`versionCode == last_version_code.txt`, pass `--post-build` when checking it
(that relaxes the versionCode test from the strict `>` of a plain run to `>=`);
an APK older than the recorded number fails either way. `--verify-only` builds
nothing, so it leaves `last_version_code.txt` untouched. CI runs the same
command after the build and before the artifact is uploaded, with
`REQUIRE_RELEASE_SIGNING=true` on `v*` tag pushes so a debug-signed APK fails
instead of being published.

`apksigner verify -v` only validates the v1 signature when the SDK range being
checked includes an API level below 24, so pass `--min-sdk-version 21` when you
run it by hand — without it a correctly v1+v2+v3 signed APK still reports
`Verified using v1 scheme (JAR signing): false`. The script does this for you.

Copy the APK **from this machine** instead of re-downloading a release asset, so
a truncated download cannot masquerade as a broken build:

```powershell
# Phone connected over USB (debugging enabled, "File transfer" mode):
adb install -r flutter_app/build/app/outputs/flutter-apk/app-release.apk
# Otherwise: copy the APK over USB/Bluetooth/Drive and tap it in the file manager.
```

The universal APK bundles the `arm64-v8a`, `armeabi-v7a` and `x86_64` native
libraries, so it installs on every supported device. It is larger than a per-ABI
build; leave roughly twice the APK size free on the phone.

If Android still refuses the file:

1. **"App not installed as package appears to be invalid"** — the file is
   truncated/re-compressed by the transfer, or it is signed with a different key
   from the build already on the phone. Compare checksums first:
   `sha256sum app-release.apk` on Linux/macOS,
   `Get-FileHash -Algorithm SHA256 app-release.apk` in PowerShell, against the
   matching line in `SHA256SUMS.txt`. If the download is intact, uninstall the
   old copy once (below) and install again.
2. **`INSTALL_FAILED_UPDATE_INCOMPATIBLE` / "App not installed" over an existing
   copy** — a LectureGuard build signed with a different key is already on the
   device: an older debug-key sideload, or a build from before the upload key was
   configured. End any running session, then **sync pending attendance first**.
   Uninstalling deletes unsynced local records, so confirm the pending queue has
   synced before continuing. Remove it once:
   `adb uninstall com.lectureguard.lecture_guard` (or Settings → Apps →
   LectureGuard → Uninstall) and install `app-release.apk` again. Local data
   under the app id is removed with it; synced rows stay in Supabase.
3. **`INSTALL_FAILED_VERSION_DOWNGRADE`** — a per-ABI APK from an older
   `--split-per-abi` build (`versionCode` 2002/3002/4002) is installed. Uninstall
   it as in step 2, then install the universal APK.
4. **`INSTALL_FAILED_INSUFFICIENT_STORAGE`** — the installer needs roughly twice
   the APK size free; free space and retry.
5. **"Install unknown apps"** — grant that permission to the app you tap the file
   in (Files/Downloads), and open the APK from the file manager rather than from
   an in-app browser preview, which often only offers a partial download.
6. **Android version** — API 24 (Android 7.0) or newer is required; confirm with
   `aapt2 dump badging app-release.apk | grep sdkVersion`.

Release APKs are signed with the v1 (JAR), v2 and v3 schemes
(`android/app/build.gradle.kts`); v4 is requested as well, but its `.idsig`
companion is written next to the APK rather than inside it. Keep
`enableV1Signing = true` so strict OEM package installers keep accepting the
artifact. On a `v*` tag push the workflow decodes `ANDROID_KEYSTORE_BASE64` into
`android/app/upload-keystore.jks`, writes `android/key.properties`, validates it
with `keytool` and refuses to build or publish when the signing secrets are
missing — so the released `app-release.apk` is always signed with the upload
key.

## Optional web prototype

The React/Vite demonstration is separate from the Flutter app under
`web_simulation/`. Its packages and build are independent of mobile setup.
