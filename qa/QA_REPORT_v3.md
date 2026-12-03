# LectureGuard — Independent QA Report (v3)

| | |
|---|---|
| Pass date | 2026-12-03 (SQL, app checks and artifact verification re-run in this pass) |
| Repository | `/home/abba/LectureGuard`, branch `main` |
| HEAD | `2e1be00` — "Untrack supabase/.temp, update README/CI, and add QA v3 report and RLS checks" |
| Working tree | 2 modified QA paths (this report and `qa/rls_verify_v3.sql`); application code and migrations match `HEAD` |
| Artifacts | `/tmp/analyze_v3_final.log`, `/tmp/test_v3_final.log`, `/tmp/apk_verify_v3.log`, `/tmp/no_default_pin.log`; SQL logs were deleted by a host restart after the runs (see §1) |
| **Verdict** | **READY WITH RISKS** |

This report replaces the earlier draft in the same path. It re-uses no verdict
from `qa/QA_REPORT.md`; the numbers below were produced by commands run for
this pass against this working tree.

---

## 1. Method and independence

* The database work ran on a **locally built PostgreSQL 16.16** cluster
  (`/tmp/pg16`, data directory `/tmp/pgdata`, port 55432). Each suite created an
  empty database and applied all migrations from scratch, so no state leaked
  between suites.
* `qa/rls_verify_v3.sql` is independent of `supabase/tests/rls_test.sql`:
  different fixtures (two lectures, three teachers, four students), explicit
  per-role row-count assertions, migration `011`, and adversarial denial checks.
* The app checks ran with Flutter 3.44.6, the version pinned in CI. Analysis and
  the test suite are quoted from `/tmp/analyze_v3_final.log` and
  `/tmp/test_v3_final.log` in §3.
* **Host restart disclosure.** The PostgreSQL runs completed before the host
  restarted. The restart removed `/tmp/pg16`, `/tmp/pgdata` and the SQL log
  files, so the SQL commands cannot be replayed in this session without
  rebuilding the cluster. The results recorded in §3 are those observed from the
  completed runs; the committed suite and migrations make them reproducible
  with §9. This does not affect the app checks, APK checks or secret scan, all of
  which were repeated after the restart.
* Anything requiring a physical camera, a device biometric sensor, an emulator
  or a hosted Supabase project is marked **NOT VERIFIED**, not assumed.

## 2. Environment

| Component | Value | Note |
|---|---|---|
| Flutter | 3.44.6 stable, revision `ee80f08bbf` | same as `.github/workflows/flutter-ci.yml` |
| Dart / JDK | bundled Dart; JDK 21 (`/home/abba/toolchains/jdk21`) | **CI uses JDK 17** |
| Android | `flutter build apk`, Gradle 9.1.0, R8 minification | debug-signed release APK (§3, G7) |
| PostgreSQL | 16.16, built from source, `pgcrypto` built locally | CI image is `postgres:16` |
| Host | 4 vCPU, 7.8 GB RAM, swap | timings are not CI-representative |
| Not available | camera, physical device/emulator, hosted Supabase, sudo | face E2E and hosted-JWT behaviour not executed |

## 3. Gate results

| # | Gate | Command | Result |
|---|---|---|---|
| G1 | Static analysis | `flutter analyze --no-pub` | **PASS** — `No issues found! (ran in 24.7s)`, exit 0 |
| G2 | Test suite | `flutter test --coverage --no-pub` | **PASS** — `01:59 +175: All tests passed!`, exit 0, 0 `[E]` lines, 32 test files |
| G3 | Coverage | `python3 qa/coverage_summary.py flutter_app/coverage/lcov.info` | **63.2 %** lines, 4405/6973 over 43 measured files |
| G4 | Committed RLS suite (001–010) | `psql -X -v ON_ERROR_STOP=1 -f supabase/tests/rls_test.sql` | **PASS** — exit 0, suite printed its passed message |
| G5 | Independent QA suite (001–011) | fresh database + `psql -X -v ON_ERROR_STOP=1 -f qa/rls_verify_v3.sql` | **PASS** — 105 assertions printed `PASS`, 0 `FAIL`/`ERROR`, exit 0, tail `qa/rls_verify_v3.sql passed` |
| G6 | PIN default regression | `node qa/no_default_pin_regression.test.mjs` | **PASS** — `PASS: missing, invalid, and unreadable PIN state has no default PIN`, exit 0 |
| G7 | Release APK integrity | `bash tool/build_release_apks.sh --verify-only` | **PASS** — v1/v2/v3 `true`, v3.1/v4 `false`; signer `C=US, O=Android, CN=Android Debug`; SHA-256 matches `SHA256SUMS.txt` |
| G8 | Release APK checksum | `sha256sum app-release.apk` vs `SHA256SUMS.txt` | **PASS** — both `cfb86352d21159f5939a1b245f60d5c5f9220e447cfeeb354650ac893845db8b` |
| G9 | ONNX model bundled | `unzip -l app-debug.apk` / `app-release.apk` | **PASS** — `assets/flutter_assets/assets/models/face_recognition_sface_2021dec.onnx`, 38,696,353 bytes, in both APKs |
| G10 | Schema shape | catalog queries on the migrated database | 11 public tables, RLS enabled on all 11, 27 policies, 18 `SECURITY DEFINER` functions |

Of the 105 SQL assertions, **103 are control assertions** and **2 are explicit
defect reproductions** at `qa/rls_verify_v3.sql:695` and `:697`; the latter are
labelled `(DEFECT)` and pass when the insecure acceptance is observed. Their
presence is intentional evidence for D12, not a claim that the behaviour is
correct.

Coverage by folder (`flutter_app/coverage/lcov.info`):

| Folder | Lines hit / found | Coverage |
|---|---|---|
| models | 227 / 241 | 94.2 % |
| services | 1698 / 2353 | 72.2 % |
| widgets | 190 / 252 | 75.4 % |
| providers | 451 / 700 | 64.4 % |
| screens | 1819 / 3355 | 54.2 % |
| root | 20 / 72 | 27.8 % |
| **total** | **4405 / 6973** | **63.2 %** |

Lowest-covered files remain `background_sync_service.dart` 0/22,
`change_lecturer_pin_screen.dart` 0/59, `class_history_screen.dart` 0/98,
`face_enrollment_roster_screen.dart` 0/35, `face_verification_service.dart`
0/95 (camera adapter), `student_attendance_screen.dart` 1/78,
`biometric_service.dart` 1/24 and `pass_mode_lock_service.dart` 2/12.

---

## 4. Requirement verdicts

**Count: 12 PASS, 2 FAIL, 5 NOT VERIFIED (19 requirements).** PASS means the
claim was observed in a command output or in code at the cited `file:line`.
Camera-, device- and hosted-service behaviour is not inferred.

| ID | Requirement | Verdict | Evidence |
|---|---|---|---|
| R1 | Static analysis and build hygiene | **PASS** | G1: `No issues found!`, exit 0 |
| R2 | Automated app behaviour coverage | **PASS** | G2: 175/175 tests, 32 files, 0 errors |
| R3 | Installable, verifiable release artifact | **PASS (local, debug-signed)** | G7–G8; `tool/build_release_apks.sh --verify-only`, matching SHA-256 |
| R4 | Attendance identity recording and labels | **PASS** | `test/identity_mode_test.dart`, `identity_mode_pin_test.dart`, `report_identity_labels_test.dart`; labels at `services/report_identity_labels.dart:8`; `identity_method` CHECK at `supabase/migrations/009_student_face_identity.sql:7-14` |
| R5 | Offline-first SQLite-then-network sync | **PASS** | `providers/lecture_guard_providers.dart:1326` writes SQLite, `:1336` schedules sync; `services/sync_engine_service.dart:163-364` batches/retries; `test/sync_engine_test.dart`; `background_sync_service.dart` itself is 0/22 |
| R6 | RLS tenant isolation for teacher/student/admin/anon | **PASS** | G5: 105 assertions; role matrix in `qa/rls_verify_v3.sql:279-723` (anon, student 1, teachers 1–3, admin) |
| R7 | Template confidentiality at the database boundary | **PASS** | Grants/policies at `supabase/migrations/009_student_face_identity.sql:73-120`; consent-scoped insert at `011_face_privacy_and_cloud_sync.sql:100-110`; key table revoked at `011:27-37`; G5 assertions at `qa/rls_verify_v3.sql:228-277`, `:482-521` |
| R8 | Consent-gated enrolment, withdrawal and retention purge | **PASS (database + code)** | Local consent write before camera at `screens/face_enrollment_screen.dart:82-105`; server consent predicate at `011:100-110`; withdrawal/purge at `011:266-391`; retention at `011:398-470`; G5 `qa/rls_verify_v3.sql:419-431`, `:541-598` |
| R9 | Audit trail is append-only **and complete** | **FAIL** | Append-only itself PASS (`011:72-75`, G5 `qa/rls_verify_v3.sql:240-243`, `:570-578`), but an administrative revoke writes no audit row: `009:124-148` updates `revoked_at` with no insert, the action CHECK omits a revoke action (`011:45-51`), and the suite observes the gap at `qa/rls_verify_v3.sql:537-538`. See D13. |
| R10 | Face match at check-in on a real device | **NOT VERIFIED** | Orchestration exists at `screens/student_face_verification_screen.dart:243-361` and provider `:1217-1344`, but no camera/device run. The 1:1 comparison and thresholds are unit-tested (`face_matching_service.dart:66-79`; `test/face_matching_test.dart`). |
| R11 | Five-sample quality gate and disagreement rejection | **NOT VERIFIED on device** | Constants at `face_enrollment_service.dart:43-81`; five samples at `face_enrollment_screen.dart:151-173`; pairwise ≥0.65 and average at `face_enrollment_service.dart:84-115`; unit-tested, no live capture |
| R12 | CI executes migration 011 and the face RPC surface | **PASS locally; runner NOT VERIFIED** | `.github/workflows/flutter-ci.yml:163-170` runs the 105-assertion suite on a fresh database. The workflow edit is committed in `2e1be00`; no GitHub runner result was observed. |
| R13 | Documentation/UI does not overclaim biometric verification | **PASS** | `README.md:135-150`, `:160`, `:334-336`; no "biometric verified"/"identity verified" UI string (`grep` over `flutter_app/lib`); device label at `services/biometric_service.dart:51`, `:71`, `:84`; report label at `report_identity_labels.dart:8` |
| R14 | Face workflow documented | **PASS** | `README.md:179-238`; model asset/licence at `flutter_app/assets/models/README.md:1-14` |
| R15 | Production signing | **NOT VERIFIED** | No keystore; absence degrades to debug key with a loud notice (`tool/build_release_apks.sh --verify-only`, G7). CI tag guard exists, but a production-signed install was not produced. |
| R16 | School key accepts only a 32-byte base64url value and can be repaired/rotated | **FAIL** | Server accepts any 40–128-character first-writer value (`supabase/migrations/011_face_privacy_and_cloud_sync.sql:237-246`); client requires decodable 32-byte base64url (`face_template_encryption_service.dart:95-104`); G5 reproduces `!`×64 acceptance at `qa/rls_verify_v3.sql:687-698`. No rotation RPC exists. See D12/D14. |
| R17 | Model licence and commercial-use rights | **NOT VERIFIED** | Apache-2.0 text and pinned upstream commit at `flutter_app/assets/models/README.md:3-12`; training-data provenance unresolved, so commercial release is not approved |
| R18 | NDPA 2023 / parental-consent handling documented | **PASS (documentation)** | `README.md:240-296`: self/guardian consent, under-18 parental consent, retention, audit, reporting; explicitly not a legal compliance certificate |
| R19 | Physical-device validation of face capture, liveness, retries and fallbacks | **NOT VERIFIED** | No camera/device; `qa/DEVICE_CHECKLIST_FACE.md` is tracked but has not been executed and signed off (§12) |

---

## 5. Control-level evidence

The following is the code trail behind the PASS rows. Each item names the
current working-tree location rather than a summary claim.

### Consent and enrolment

* **Consent before the first frame.** `Continue to camera` stays disabled until
  the checkbox is true (`screens/face_enrollment_screen.dart:303-314`);
  `_openCamera()` independently rejects an empty consenter or unchecked box
  (`:82-87`) and writes the local consent row at `:94-105` before `capture.open()`
  at `:107-109`. The queued consent is uploaded first (`sync_engine_service.dart:519-535`).
* **Server gate.** An insert into `student_face_templates` requires an active
  consent row and an assigned teacher (`supabase/migrations/011_face_privacy_and_cloud_sync.sql:100-110`).
* **Five accepted samples.** `_samples.length < 5` drives the loop
  (`face_enrollment_screen.dart:150-157`); only five accepted samples reach
  `averageNormalizedEmbeddings` (`:159-173`). Rejected quality samples return a
  reason and are not appended (`:141-149`).
* **Pairwise disagreement.** Every pair of L2-normalised samples must have
  cosine ≥ 0.65, otherwise `Face samples disagree` is thrown
  (`services/face_enrollment_service.dart:84-115`); the UI catches it and asks
  for five clear samples (`face_enrollment_screen.dart:187-195`).
* **Quality gate.** Exactly one face, width ≥0.24, height ≥0.28, yaw/pitch/roll
  ≤18°, both eyes open, brightness ≥55, sharpness ≥18 and five alignment
  landmarks (`face_enrollment_service.dart:43-81`, `:376-412`).
* **Template only, no image.** The local table stores three encrypted BLOB
  columns and metadata, never an image path (`services/local_database_service.dart:670-684`);
  the screen persists only the encoded/averaged embedding and zeroes the
  plaintext buffers (`face_enrollment_screen.dart:162-175`, `:207-212`).
* **Re-enrol and delete.** A new template marks old rows revoked, queues
  revocations, deletes the old local rows and overwrites `face_enrolled_at`
  (`local_database_service.dart:743-820`). `Delete face data` withdraws consent,
  queues consent + revoke, deletes local templates and clears
  `face_enrolled_at` in one transaction (`:822-859`; UI
  `face_enrollment_screen.dart:214-252`).

### Encryption and key handling

* **AES-GCM envelope.** `AesGcm.with256bits()` encrypts the embedding into
  ciphertext/nonce/MAC (`face_template_encryption_service.dart:42-73`); the
  uploader prefixes `LGE1` (`76,71,69,49`) and stores the envelope as `bytea`
  (`sync_engine_service.dart:663-685`).
* **Key storage.** The 32-byte key is kept in `flutter_secure_storage` under
  `lectureguard_face_template_aes_key` (`face_template_encryption_service.dart:13-27`);
  imported keys are validated as decodable 32-byte base64url (`:88-104`).
* **No plaintext in audit.** The audit trigger writes metadata only
  (`supabase/migrations/011_face_privacy_and_cloud_sync.sql:116-162`); the
  withdrawal/purge/retention paths write counts/reason, not bytes
  (`:305-316`, `:362-373`, `:443-453`); G5 asserts no embedding/cipher/nonce
  text in audit rows (`qa/rls_verify_v3.sql:570-574`).
* **No frame persistence or logging.** Camera frames and aligned buffers are
  cleared in `finally` (`services/face_verification_service.dart:176-186`) and
  the face services/screens contain no `print`/`debugPrint`, file-write,
  gallery or photo API. The only base64 use is base64url for the key
  (`face_template_encryption_service.dart:79-127`) and decoding a `bytea`
  response (`sync_engine_service.dart:823`).

### Matching, liveness and fallback

* **One-to-one matching.** The tapped student's template is compared with the
  live embedding at `providers/lecture_guard_providers.dart:1273-1278`; cosine
  ≥ `matchThreshold` accepts (`face_matching_service.dart:66-79`), default
  0.363 in `face_verification_config.dart:45-55`.
* **Randomised liveness.** `Random.secure()` selects the challenge
  (`screens/student_face_verification_screen.dart:183-188`); the state machine
  supports blink or head-turn, a 15 s timeout and a return-to-neutral step
  (`face_liveness_service.dart:47-159`, `:177-209`; config `:51-55`).
* **Three attempts and cooldown.** Defaults are 3 attempts / 2 minutes
  (`face_verification_config.dart:49-50`); the tracker returns `cooldown` while
  locked (`lecture_guard_providers.dart:1238-1248`) and failure increments the
  count (`:1287-1300`).
* **PIN fallback with reason and actor.** No template and exhausted attempts
  open the PIN/reason path (`student_face_verification_screen.dart:332-400`,
  `:451-490`); the override is written as `teacher_pin_override` with the reason
  and actor (`:485-489`).
* **Off-by-default 1:N.** `quickScanEnabled` defaults to false
  (`face_verification_config.dart:137-146`; SQLite default `0` at
  `local_database_service.dart:731-733`); the scan button renders only when
  enabled (`student_pass_mode_screen.dart:519-527`). 1:N uses 0.45 + 0.08 margin
  and rejects ambiguity (`face_matching_service.dart:115-136`; config `:47-48`).
* **Tap serialisation.** `_onStudentTap`, attestation, PIN and face routes all
  return early while `_busy`, and rows are disabled when locked or busy
  (`student_pass_mode_screen.dart:166-193`, `:266-281`, `:342-347`, `:557-574`).

### Persistence, sync and deletion

* **SQLite before network.** A face match upserts the attendance row locally
  (`lecture_guard_providers.dart:1326`) and only then calls
  `scheduleDebouncedSync()` (`:1336`).
* **Order and batch size.** `batchChunkSize = 50`
  (`sync_engine_service.dart:50`); sessions upload before records (`:228-296`);
  consents, revocations and templates upload before any attendance (`:217-225`),
  in phases `consent → revoke → template` (`:519-570`).
* **Failure isolation.** Each face phase and each attendance batch has its own
  try/catch; a poisoned operation is marked with a retry time and the loop
  continues (`sync_engine_service.dart:549-565`, `:245-252`, `:278-282`).
* **Row-version guard.** Local acknowledgements update only
  `WHERE id = ? AND row_version = ?` and bump the version
  (`local_database_service.dart:2170-2216`); writes reset retry state
  (`:2018-2044`).
* **Assigned-lecture scope.** The uploader refuses a student outside the
  teacher's lectures (`sync_engine_service.dart:643-650`); the database policy
  uses the same enrollment/lecture join (`supabase/migrations/009_student_face_identity.sql:48-85`).
* **Withdrawal/purge removes local and server data.** Local deletion queues
  consent + revocations (`local_database_service.dart:822-859`); the server
  withdrawal deletes rows and clears enrollment (`011:266-319`), admin purge
  does the same (`011:327-391`), and retention purge removes departed/withdrawn
  students' rows (`011:398-470`).
* **Downloaded purge/withdrawal.** Roster sync removes local rows with no active
  consent and skips revoked rows (`sync_engine_service.dart:708-747`).
* **Missing configuration is a readable error.** Empty or non-HTTPS URL/key
  returns a human-readable message before plugins start
  (`flutter_app/lib/main.dart:18-33`, `:44-52`).

---

## 6. Defects and gaps

**No Critical and no High defect was found.** There are four Medium findings
(one fixed, three open), seven Low findings and four informational gaps. The
earlier "High candidate" for the school-key format was re-assessed and recorded
as **Medium**: only an authenticated teacher assigned to an active lecture can
trigger it, it does not expose ciphertext or let a client read another roster,
and local face verification plus all non-face attendance paths continue to work.
It would be High if the school key were the confidentiality boundary; it is not
— RLS is.

| ID | Severity | State | Finding | Evidence |
|---|---|---|---|---|
| D1 | Medium | **Fixed in `2e1be00`** | The committed RLS suite stops at migration 010, so migration 011 (key, purge, retention, sync) was never built in CI. | `supabase/tests/rls_test.sql:55` is the last `\ir` (010); new step `.github/workflows/flutter-ci.yml:163-170` runs the 105-assertion suite on a fresh DB; not yet observed on a GitHub runner (R12) |
| D2 | Medium | **Open** | The highest-risk path — camera capture, liveness, retry/cooldown, PIN fallback — has no device run and no coverage of the camera adapter. | `services/face_verification_service.dart` 0/95; `face_enrollment_roster_screen.dart` 0/35; `student_face_verification_screen.dart` 194/362; no camera/emulator on this host |
| D3 | Medium | **Open** | The tested QA state is not committed: the 105-assertion suite and this report are modified relative to `HEAD`, so the exact evidence cannot be reproduced from `2e1be00` alone. | `git status --short` → `M qa/rls_verify_v3.sql`, `M qa/QA_REPORT_v3.md`; `git diff --stat` → 612 insertions/449 deletions in the suite |
| D12 | Medium | **Open** | `ensure_school_face_template_key(text)` validates only length 40–128, not base64url or 32 decoded bytes. An assigned teacher can first-write a non-decodable 64-character value; every client then fails to import the school key, cloud template sync stops, and there is no rotation/repair RPC. | `supabase/migrations/011_face_privacy_and_cloud_sync.sql:237-246`; client decode/validate `face_template_encryption_service.dart:88-104`; sync abort `sync_engine_service.dart:529-533`; G5 reproduction `qa/rls_verify_v3.sql:687-698` |
| D13 | Low | **Open** | `admin_revoke_student_face_templates` only sets `revoked_at`; it deletes no bytes and writes no audit row. The audit action CHECK has no revoke action. The admin UI currently uses the audited withdraw-and-purge RPC instead, so this is an exposed-but-unused path rather than an app workflow regression. | `supabase/migrations/009_student_face_identity.sql:124-148`; `011:45-51`; G5 `qa/rls_verify_v3.sql:526-538`; admin UI uses `admin_withdraw_and_purge_student_face_data` at `providers/lecture_guard_providers.dart:454` |
| D4 | Low | **Open** | Policies are defined `TO public` and `anon` still holds table `SELECT` on eight public tables. Exploitation needs a predicate true without a JWT subject; none was found, and every anon row-count assertion is zero. Defence-in-depth only. | Catalog: `pg_policies.roles = {public}` ×27; anon grants on `attendance_records`, `attendance_sessions`, `enrollments`, `lectures`, `profiles`, `student_biometric_consents`, `student_face_templates`, `students`; G5 `qa/rls_verify_v3.sql:282-308` |
| D5 | Low | **Open** | Five `SECURITY DEFINER` helpers are callable by client roles: `is_enrolled_in`, `teaches_lecture`, `my_student_id`, `current_user_role` (default `PUBLIC` execute) and `teacher_can_manage_student_biometrics` (explicitly granted to `anon`, `authenticated` at `009:68-71`). They return false/NULL without a JWT subject; no bypass was found. | Catalog `pg_proc.proacl`; explicit grant at `supabase/migrations/009_student_face_identity.sql:68-71` |
| D6 | Low | **Open (history rewrite optional)** | History still contains the nine `supabase/.temp` files across four commits, plus two ~93 MB `app.dill` artifacts. No credential material was found: no keystore/key.properties/.env/env.json was ever tracked, JWT-shaped and PEM-header scans return no credential, and `service_role` is only a SQL role name. | `git log --all -- supabase/.temp` → `a02a2e8`, `20fdd85`, `ea7ec86`, `2e1be00`; current ignore `git check-ignore -v` → `.gitignore:26`; `.git` 74 MB |
| D7 | Low | **Fixed in this pass** | A bare `flutter build apk --release` can leave the previous checksum beside a new binary and omits `env.json`. The sanctioned script rebuilds and rewrites `SHA256SUMS.txt`; current SHA matches. | `flutter_app/tool/build_release_apks.sh:223-225` is the only writer; G7–G8 show `cfb86352…` on both sides |
| D8 | Low | **Open** | `qa/no_default_pin_regression.test.mjs` passes but is not wired into any workflow. | `grep -n 'no_default_pin' .github/workflows/flutter-ci.yml` → no match |
| D14 | Low | **Open** | README says "Anyone with a teacher login can request the school key" and "rotate the key and re-enroll if a teacher account is compromised", but the RPC requires an active assigned lecture and no rotation RPC/UI exists. | `README.md:260-262`; role gate `011:225-236`; only `INSERT … ON CONFLICT DO NOTHING` at `011:242-246`, no update/delete path |
| D9 | Info | Accepted | Local build used JDK 21; CI pins JDK 17. Timings (analyze 24.7 s, tests 1:59) are not CI-representative. | §2 |
| D10 | Info | Accepted (documented) | SFace training-data provenance is unresolved; commercial release remains blocked pending a rights review. Apache-2.0 licence text is present. | `flutter_app/assets/models/README.md:7-12` |
| D11 | Info | Open | Zero coverage on `class_history_screen.dart` (0/98), `change_lecturer_pin_screen.dart` (0/59), `background_sync_service.dart` (0/22); `student_attendance_screen.dart` 1/78. | G3 lowest-covered list |
| D15 | Info | Open | The two known gaps are encoded as **passing** assertions (`… (DEFECT)`, `revocation adds no audit row (observed gap)`). CI will stay green when they are fixed, so these assertions do not guard against regression. | `qa/rls_verify_v3.sql:537-538`, `:695-698` |

---

## 7. Git hygiene and secret-material audit

### 7.1 `supabase/.temp/` (Supabase CLI local state)

| Check | Result |
|---|---|
| Tracked files at `HEAD` | **0** — the 9 files were removed by `2e1be00` |
| Local files | still present (9 files, untouched) |
| Ignore rule | `.gitignore:26  supabase/.temp/`; `git check-ignore -v supabase/.temp/project-ref` matches |
| History | four commits touch the path: `a02a2e8`, `20fdd85`, `ea7ec86`, `2e1be00` |

The files are machine-specific project metadata (project ref, pooler URL,
versions), not a credential. They remain in history but are no longer tracked.

### 7.2 Signing and environment material

`git log --all -- <paths>` returns **0 commits** for every path below, and none
is tracked today:

| Path | On disk | Tracked | In history | Ignored by |
|---|---|---|---|---|
| `flutter_app/android/app/upload-keystore.jks` | no | no | no | `*.jks` (`.gitignore:21`) |
| `flutter_app/android/key.properties` | no | no | no | `flutter_app/android/.gitignore:12` |
| `.env` / `flutter_app/.env` | no | no | no | `.env*` (`.gitignore:7`) |
| `flutter_app/env.json` | **yes** | no | no | `env.json` (`.gitignore:20`) |
| `flutter_app/env.example.json` | yes | **yes** (template) | yes | — |

`flutter_app/env.json` contains only `SUPABASE_URL` and `SUPABASE_ANON_KEY`; the
anon key is the client-side, RLS-constrained key that is compiled into the APK.
No service-role key, JWT, private key or keystore material exists in the working
tree or in the 25 commits reachable from `HEAD`.

### 7.3 History and artifact scan

| Check | Result |
|---|---|
| JWT-shaped string in `HEAD` (`eyJ[A-Za-z0-9_-]{20,}\.`) | **0** |
| JWT-shaped string in any commit (same regex) | **0 commits** |
| PEM private-key header regex across history | only the **previous revision of this report's prose** (the phrase was quoted as evidence); no key block |
| `BEGIN … PRIVATE KEY` pickaxe over all commits | two committed `app.dill` build artifacts plus the previous report revision; no key material |
| `service_role` in `HEAD` | one SQL role-name comparison in `supabase/migrations/006_grants_and_role_provisioning.sql:287`; no key value |
| Keystore/key.properties/.env/env.json history | **0 commits** |
| `.git` size | 74 MB, dominated by the two committed `app.dill` blobs (93,449,328 and 94,661,240 bytes, deleted in `10b344a`) |

The `.dart_tool` blobs are build output, not credentials. Removing them needs a
history rewrite and is optional.

## 8. Changes made during this pass

Committed in `2e1be00`:

1. `.gitignore` — `supabase/.temp/` block (lines 23-26).
2. `supabase/.temp/` — untracked with `git rm -r --cached`; local files kept.
3. `README.md` — replaced the fingerprint overclaim with the “Teacher device
   check” limitation, added the “Student face workflow”, and documented both SQL
   suites.
4. `.github/workflows/flutter-ci.yml` — new independent RLS step for migrations
   001–011.
5. `qa/rls_verify_v3.sql` and `qa/QA_REPORT_v3.md` — first committed version.

Uncommitted at the time of this final report:

6. `qa/rls_verify_v3.sql` — expanded from 79 to **105 assertions**, including the
   key-format defect reproduction and the observed admin-revoke audit gap.
7. `qa/QA_REPORT_v3.md` — this evidence-backed rewrite.
8. Release artifacts — the local release APK was rebuilt through
   `tool/build_release_apks.sh`; `SHA256SUMS.txt` now describes the binary on
   disk (`cfb86352…`). The debug APK was rebuilt later and also contains the ONNX
   asset.

`D3` stays open until items 6–7 are committed and the suite is run once from
that commit.

---

## 9. Reproduction

```bash
# PostgreSQL 16 (this host had no system Postgres; a local build was used)
export PATH=/tmp/pg16/bin:$PATH
pg_ctl -D /tmp/pgdata \
  -o '-p 55432 -k /tmp -c listen_addresses=127.0.0.1' -l /tmp/pg_server.log start

# committed suite (migrations 001-010)
createdb -h localhost -p 55432 -U postgres lg_repo
psql -X -v ON_ERROR_STOP=1 -h localhost -p 55432 -U postgres -d lg_repo \
     -f supabase/tests/rls_test.sql

# independent QA suite (001-011, 105 assertions) — same as the CI step
createdb -h localhost -p 55432 -U postgres qa_v3_run
psql -X -v ON_ERROR_STOP=1 -h localhost -p 55432 -U postgres \
     -d qa_v3_run -f qa/rls_verify_v3.sql

# app
cd flutter_app
flutter analyze --no-pub
flutter test --coverage --no-pub
bash tool/build_release_apks.sh                 # build + verify + checksum
bash tool/build_release_apks.sh --verify-only   # re-check an existing APK
cd .. && python3 qa/coverage_summary.py flutter_app/coverage/lcov.info
node qa/no_default_pin_regression.test.mjs
```

## 10. Verdict

**READY WITH RISKS.**

Every automated gate that could run on this machine is green: analysis clean,
175/175 tests passing, 63.2 % line coverage, 105 SQL assertions passing on
migrations 001–011, and a release APK that verifies v1+v2+v3 and whose SHA-256
matches its checksum file. The database-side privacy model held under adversarial
role impersonation: outside the assigned roster teacher, no client role could
read template ciphertext; the school key table was denied with `42501`, admin
template byte reads returned zero rows; students could not write attendance;
consent is enforced before enrolment; and withdrawal/retention purge bytes,
flags and audit in one transaction.

The findings that keep this from a clean READY are:

1. **The school key format is not validated and cannot be rotated** (D12). A
   single assigned teacher can first-write a non-decodable value; cloud template
   sync then fails for every device. Local verification and the PIN fallback
   still work, so this is a Medium availability/integrity defect, not a data
   breach. Fix the RPC to accept only a decodable 32-byte base64url value and add
   an audited rotation path.
2. **The camera/liveness/cooldown path is not validated on a device** (D2). This
   is the product's differentiator and its least-covered code. Run
   `qa/DEVICE_CHECKLIST_FACE.md` on a physical Android device and record the
   results.
3. **One administrative revoke path is not audited** (D13). The app currently
   uses the audited withdraw-and-purge RPC, but the exposed
   `admin_revoke_student_face_templates` path should either write an audit row or
   be revoked.
4. **The tested tree is not committed** (D3), so the exact 105-assertion result
   cannot be reproduced from `2e1be00` alone.
5. **The migration-011 CI step is new and has not run on a GitHub runner** (D1);
   confirm it on the next push.
6. **Production signing is untested here** (R15). It is proven only that a
   missing keystore degrades safely and loudly.

Recommended follow-ups, in order: commit the QA changes; fix and test the key
format validator plus rotation; audit or remove the admin revoke RPC; run the
device checklist; add a frame-source seam to `face_verification_service.dart` so
the attempt/cooldown decision logic can be unit-tested without a camera; wire
`qa/no_default_pin_regression.test.mjs` into CI; optionally scope policies
`TO authenticated` (D4) and revoke the public execute grants on the definer
helpers (D5).

---

## 11. Sign-off

| Question | Answer |
|---|---|
| Are the privacy/RLS controls correct for migrations 001–011? | **Yes for RLS/confidentiality** — 103 control assertions, exit 0. **No for key format/rotation (D12) and audit completeness (D13).** |
| Can the app be built and shipped from this tree? | Yes locally (debug-signed release APK); production signing unverified by design |
| Is the documented behaviour honest about biometrics? | Yes on device-fingerprint and face limitations; the key-rotation sentence is inaccurate (D14) |
| Is the highest-risk feature (camera face verification) validated? | No — automated logic only, no device run |
| Are there leaked credentials in the repository? | No — keystore/key.properties/.env/env.json never tracked; no JWT-shaped string in history; no private-key block |
| Overall | **READY WITH RISKS** — approve for a supervised pilot after the device checklist and D12 fix, not for unattended production |

---

## 12. Manual device checklist (NOT VERIFIED here)

The full procedure is in the tracked `qa/DEVICE_CHECKLIST_FACE.md`. At minimum,
execute and record these on a physical Android device, with the script-built APK
and a test Supabase project:

1. **Model availability.** Install the APK; confirm
   `assets/models/face_recognition_sface_2021dec.onnx` is present and the face
   identity modes are offered. Remove/replace the asset in a test build and
   confirm face modes are refused rather than failing after camera open.
2. **Consent gate.** With the box unchecked or the consenter name empty, confirm
   `Continue to camera` cannot open the camera. Then confirm the consent row
   exists locally and on the server before the first frame.
3. **Five-sample quality gate.** Capture five accepted samples in varied light
   and pose; confirm every rejection gives the documented reason and is not
   counted. Force five disagreeing samples and confirm the template is not saved.
4. **1:1 accept.** Verify the correct student against the tapped template;
   confirm `identity_method = face_match` and a stored `match_score`, not a raw
   image or embedding in a report/export.
5. **1:1 reject and cooldown.** Verify a different face is rejected; repeat
   three times and confirm the two-minute cooldown and the PIN-with-reason
   fallback. Kill/relaunch mid-cooldown and record that the in-memory tracker
   resets.
6. **No-template path.** For a student with no template under Face preferred,
   confirm the attestation fallback; under Face required, confirm the
   PIN-with-reason path records `teacher_pin_override`, not `face_match`.
7. **Liveness.** Repeat blink and head-turn challenges; confirm the challenge is
   random, the 15 s timeout is enforced, and a head-turn finishes with a frontal
   frame. A printed photo/screen replay is a known limitation, not a pass.
8. **1:N quick scan.** Confirm it is off by default. Enable it, verify a unique
   winner checks in, and verify an ambiguous pair falls back to tapping a name.
9. **Double-tap/tile lock.** Tap the same student rapidly and during a face
   session; confirm only one attendance record is written and locked/busy tiles
   cannot be re-entered.
10. **Delete face data.** Press Delete face data; confirm local template removal,
    consent withdrawal, queued revocation, server row removal after sync, and
    removal on a second device. Re-enrolment must be required.
11. **Admin purge/audit.** As an administrator, withdraw and purge; confirm the
    audit row exists and contains metadata only (no embedding, nonce, MAC or
    key), while attendance history remains.
12. **Retention.** Mark a test student departed, set retention to 1 month, run
    `purge_expired_face_templates()`; confirm template removal, consent
    withdrawal, cleared `face_enrolled_at` and a `retention_purged` audit row.
13. **Offline/online.** Enrol and check in offline; confirm SQLite writes first,
    queued operations upload in 50-row batches, and a poisoned batch does not
    stop later batches or attendance. Kill/relaunch and confirm encrypted
    templates persist.
14. **No image leakage.** After enrolment and verification, inspect gallery, app
    documents/cache, SQLite files and logs; confirm no photo, frame, JPEG/PNG,
    base64 image or embedding text was written. Confirm the key is only in
    secure storage.
15. **Invalid school key (expected to fail today).** Attempt to bootstrap the
    school key with a non-decodable 64-character value. Today the server accepts
    it and cross-device sync fails (D12); record the failure and re-test after
    the validator/rotation fix.
16. **Model licence.** Retain the Apache-2.0 notice and do not treat the asset as
    commercially cleared until the training-data provenance review closes (D10).

Record PASS/FAIL, device model, Android version, app commit and screen
recordings that do not contain identifiable faces. Any unexecuted item remains
**NOT VERIFIED**.
