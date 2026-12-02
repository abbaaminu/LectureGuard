# LectureGuard — Independent QA Report (v3)

| | |
|---|---|
| Pass date | 2026-12-02 (all runs executed in this pass, 16:2x–18:1x WAT) |
| Repository | `/home/abba/LectureGuard`, branch `main` |
| HEAD | `cedf0b4` — "Add device identity modes and simplify enrolment" |
| Working tree | 23 uncommitted paths (see §7); database, app and docs were tested **as they exist on disk** |
| Artifacts | `/tmp/analyze.log`, `/tmp/test.log`, `/tmp/release_build.log`, `/tmp/script_build.log`, `/tmp/ci_sim_v3.log`, `/tmp/final_lg_*.log`, `/tmp/secret_sweep.log` |
| **Verdict** | **READY WITH RISKS** |

This report was produced from scratch. No result, count or verdict from
`qa/QA_REPORT.md` (the previous QA report) is reused: every number below comes
from a command executed in this pass against a fresh PostgreSQL cluster and a
fresh Flutter build.

---

## 1. Method and independence

* The database work ran on a **newly built PostgreSQL 16.16** cluster
  (`/tmp/pgdata`, port 55432). No system Postgres was used; every RLS run
  created an empty database and applied `supabase/migrations/*.sql` from
  scratch (11 files), so no state leaks between suites.
* Flutter analysis, the test suite and the release APK were produced by
  `flutter` 3.44.6 (the version pinned in CI) with output captured to log files
  that are quoted verbatim below.
* The new SQL suite `qa/rls_verify_v3.sql` was authored for this pass. It is
  independent of `supabase/tests/rls_test.sql`: different fixtures, explicit
  per-role row-count assertions, and it covers migration `011` which the
  committed suite never applies.
* Anything that required a physical camera, an emulator or a real Supabase
  project is marked **NOT VERIFIED** rather than assumed.

## 2. Environment

| Component | Value | Note |
|---|---|---|
| Flutter | 3.44.6 stable, revision `ee80f08bbf` | identical to `.github/workflows/flutter-ci.yml` |
| Dart / JDK | bundled Dart; JDK 21 (`/home/abba/toolchains/jdk21`) | **CI uses JDK 17** |
| Android SDK | build-tools (latest installed), `flutter build apk` release path | Gradle 9.1.0, R8 minification enabled |
| PostgreSQL | 16.16, built from source, `pgcrypto` 1.3 rebuilt locally | CI image is `postgres:16` |
| Host | 4 vCPU (i5-2520M), 7.8 GB RAM, 4.6 GB swap | swap thrash during parallel runs inflated all timings |
| Not available | camera, emulator/device, Supabase cloud project, sudo | face E2E and hosted-JWT behaviour cannot be executed here |

## 3. Gate results

| # | Gate | Command | Result |
|---|---|---|---|
| G1 | Static analysis | `flutter analyze --no-pub` (whole project) | **PASS** — `No issues found! (ran in 252.7s)`, exit 0 |
| G2 | Test suite | `flutter test --coverage --no-pub` | **PASS** — `24:27 +175: All tests passed!`, exit 0, 0 `[E]` lines, 32 test files |
| G3 | Coverage | `python3 qa/coverage_summary.py coverage/lcov.info` | **63.2 %** lines (4405/6973) over 43 measured files |
| G4 | Committed RLS suite (001–010) | `psql -f supabase/tests/rls_test.sql` | **PASS** — `rls_test.sql passed`, exit 0 |
| G5 | Independent QA suite (001–011) | `psql -f qa/rls_verify_v3.sql` | **PASS** — 79 assertions, exit 0, run exactly as the new CI step does (`createdb` + TCP `psql` on an empty database) |
| G6 | Legacy probes | `qa/rls_verify.sql`, `qa/diag_copilot_assertions.sql` | **PASS** — both completed without aborting (exit 0) |
| G7 | PIN default regression | `node qa/no_default_pin_regression.test.mjs` | **PASS** — exit 0 |
| G8 | Release APK | `bash tool/build_release_apks.sh` (runs `flutter build apk --release --no-pub --dart-define-from-file=env.json`) | **PASS** — `✓ Built build/app/outputs/flutter-apk/app-release.apk (212.6MB)`, Gradle `assembleRelease` 404.2 s (warm cache; the first cold build in this pass took 3270.4 s), exit 0 |
| G9 | APK integrity and contents | script's own `zipalign`/`apksigner` gates + binary inspection | **PASS** — zip-aligned; `v1/v2/v3 = true` (v3.1/v4 `false`, expected); signer `C=US, O=Android, CN=Android Debug`; 212,623,200 bytes; `SHA256SUMS.txt` = `cfb86352d21159f5939a1b245f60d5c5f9220e447cfeeb354650ac893845db8b`; `SUPABASE_URL` and the `sb_publishable_…` anon key are embedded in all three `libapp.so` ABIs |
| G10 | Schema shape | psql catalog queries on the migrated DB | 11 public tables, RLS enabled on **all 11**, 27 policies, 18 `SECURITY DEFINER` functions |

Two release builds were produced in this pass, deliberately: a bare
`flutter build apk --release` (no `--dart-define`) to check that the project
still compiles without configuration, and the sanctioned
`tool/build_release_apks.sh` run that embeds `env.json` and verifies/checksums
the result. The bare APK contains **no** `SUPABASE_URL` (0 occurrences in all
three `libapp.so`), which is exactly what the startup config gate is for; only
the script-built APK is installable as a working pilot build. Timings differ by
cache state (3270.4 s cold vs 404.2 s warm) on this 4-core host.

Coverage breakdown (`coverage/lcov.info`):

| Folder | Lines hit / found | Coverage |
|---|---|---|
| models | 227 / 241 | 94.2 % |
| services | 1698 / 2353 | 72.2 % |
| widgets | 190 / 252 | 75.4 % |
| providers | 451 / 700 | 64.4 % |
| screens | 1819 / 3355 | 54.2 % |
| root | 20 / 72 | 27.8 % |
| **total** | **4405 / 6973** | **63.2 %** |

Lowest files: `background_sync_service.dart` 0/22, `change_lecturer_pin_screen.dart` 0/59,
`class_history_screen.dart` 0/98, `face_enrollment_roster_screen.dart` 0/35,
`face_verification_service.dart` 0/95, `student_attendance_screen.dart` 1/78,
`biometric_service.dart` 1/24, `pass_mode_lock_service.dart` 2/12.

Face-specific coverage (relevant to the product's core risk):

| File | Lines |
|---|---|
| `services/face_matching_service.dart` | 70 / 72 (97 %) |
| `services/face_match_evaluation.dart` | 107 / 110 |
| `services/face_verification_config.dart` | 25 / 26 |
| `services/face_liveness_service.dart` | 71 / 81 |
| `services/face_template_encryption_service.dart` | 40 / 49 |
| `services/face_enrollment_service.dart` | 152 / 365 |
| `screens/student_face_verification_screen.dart` | 194 / 362 |
| `screens/face_enrollment_screen.dart` | 158 / 209 |
| `screens/face_enrollment_roster_screen.dart` | 0 / 35 |
| `services/face_verification_service.dart` | 0 / 95 |

---

## 4. Requirement-by-requirement verdict

### R1 — Analysis and build hygiene
**PASS.** `flutter analyze --no-pub` over `lib`, `test`, `tool` and the app entry points: `No issues found!` (exit 0). The release build compiles with R8 minification and no new warnings beyond the pre-existing "SDK XML version 4" and KGP-plugin notices.

### R2 — Automated test coverage of app behaviour
**PASS.** 175 tests, 32 files, all green, 0 errors. Includes the identity-mode, PIN, override-reason, sync-poison-batch, roster, CSV-label, startup-guard and the new face-matching / liveness / evaluation suites.

### R3 — Release artifact is installable, verifiable and checksum-matched
**PASS (local, debug-signed).** 212,623,200-byte universal APK built by `tool/build_release_apks.sh`; zip-aligned; signature schemes v1+v2+v3 all `true`; `SHA256SUMS.txt` matches the binary; the configured `SUPABASE_URL` and publishable anon key are compiled into every ABI. The signature is the **Android debug key** because `android/key.properties` is absent locally — expected, and CI hard-fails a tag build in that state.

### R4 — Attendance identity recording (PIN gates, override reasons, labels)
**PASS.** Covered by `pin_security_test.dart`, the `identity_mode_*` suites, `teacher_override_dialog_test.dart`, `report_identity_labels_test.dart` and `session_lifecycle_test.dart`. The legacy `device_biometric` label is read-only and documented as such.

### R5 — Offline-first sync behaviour
**PASS.** `sync_engine_test.dart` covers batching and the poison-batch path; `local_database_test.dart` covers the SQLite write path. `background_sync_service.dart` itself has no direct coverage (0/22).

### R6 — RLS tenant isolation for teacher / student / admin / anon
**PASS.** 79 assertions in `qa/rls_verify_v3.sql` plus the committed suite. Verified per role: own-lecture / own-roster scoping, cross-teacher denial, student self-only rows and views, anon zero rows, admin school-wide reads, and `42501` denials on every privileged path tested.

### R7 — Face template confidentiality at the database boundary
**PASS.** `student_face_templates` is `INSERT, SELECT` only for `authenticated` — no `UPDATE`/`DELETE`; the `SELECT` policy (`face_templates_teacher_select`, migration 009) limits even that to the students of the caller's assigned lectures (a student cannot read their own template row, and the admin byte-read is denied with `42501`); `school_biometric_settings` has **no** client grant and no policy; admin and teacher paths can only purge through `SECURITY DEFINER` RPCs; `ensure_school_face_template_key` and the three withdrawal/purge RPCs are not executable by `anon`; the school key table is unreadable by `admin` (asserted, `42501`).

### R8 — Consent-gated enrolment and retention purge
**PASS (database level).** Enrolment without an active consent row is rejected (`42501`); withdrawal deletes template bytes, clears `face_enrolled_at`, writes audit and keeps history; the scheduler purge removes expired templates, audits the action, empties the table, leaves no active consent and clears `face_enrolled_at`.

### R9 — Audit trail is append-only for clients
**PASS.** `student_biometric_audit` grants `SELECT` only; no client role can `INSERT`/`UPDATE`/`DELETE`; the trigger writes rows as definer; no assertion finds embedding, nonce or key material in audit rows.

### R10 — Face match at check-in on a real device (liveness, thresholds, retries)
**NOT VERIFIED.** The orchestration in `services/face_verification_service.dart` (0/95 lines) and the roster enrolment screen (0/35) need a camera and the ONNX model at runtime; this host has neither. The logic underneath (matching, thresholds 0.363 / 0.45 + 0.08 margin, L2 normalisation, envelope encode/decode) is unit-tested.

### R11 — Enrolment quality gate and five-sample consistency
**NOT VERIFIED on device.** The constants match the README exactly (`minFaceWidthRatio 0.24`, `minFaceHeightRatio 0.28`, `maxHeadAngleDegrees 18.0`, `minBrightness 55.0`, `minSharpness 18.0`, `minimumPairwiseCosine 0.65`) and are unit-tested, but no live capture was performed here.

### R12 — CI executes the privacy migration (011) and the face RPC surface
**FAILED before this pass → FIXED in this pass.** `supabase/tests/rls_test.sql` stops at `010_teacher_revoke_student_face_templates.sql` (line 55), so migration `011` never ran in CI. A new step (`Run independent QA RLS suite (migrations 001-011)`) now applies every migration in a fresh database and runs the 79 assertions. Verified locally with the exact CI command; the workflow edit itself is unproven on a GitHub runner.

### R13 — Documentation does not overclaim biometric verification
**PASS (after the README fix in this tree).** The old text ("`local_auth` confirms that a fingerprint … was successfully used") is gone. The README now states that the device check proves only that *some* enrolled credential was presented, cannot identify the teacher or the finger, is labelled `Teacher device check` (never "biometric verified"), records nothing as a student identity method, and is still followed by the admin exit PIN. The only remaining occurrence of "biometric verified" in the README is that prohibition.

### R14 — Face workflow documented
**PASS.** The new "Student face workflow" section documents entry points, the consent gate (self/guardian, consenter name, checkbox written before the first frame), capture and quality gate, template encryption (`LGE1 | nonce | MAC | ciphertext`, AES-GCM), check-in verification and thresholds, retry/cooldown, `face_match` vs `teacher_pin_override` vs `manual`, the off-by-default 1:N quick scan, and the debug-only evaluation screen. Every constant quoted there matches the code (envelope magic bytes `76,71,69,49` at `sync_engine_service.dart:783`).

### R15 — Production signing
**NOT VERIFIED.** No keystore exists in this environment, and it must not. Verified instead: the build correctly warns and debug-signs when `key.properties` is missing, CI refuses to publish a debug-signed APK on a tag push, and `tool/build_release_apks.sh --verify-only` detects `CN=Android Debug` and prints the "cannot update a release-signed install" notice.


---

## 5. Defects and gaps

No **Critical** and no **High** defect was found: nothing in this pass allows a
student to be marked present by another student's face without a stored
override, exposes plaintext embeddings or the school key to a client role, or
lets an `anon` caller reach a face RPC. The only ciphertext a client can read is
the roster teacher's own students' templates, which that teacher needs in order
to decrypt and match them locally.

| ID | Severity | State | Finding | Evidence |
|---|---|---|---|---|
| D1 | Medium | **Fixed in this pass** | CI never executed migration `011` (school face key, purge, retention, cloud sync), so the whole privacy surface was unbuilt and untested in CI. | `supabase/tests/rls_test.sql:55` is the last `\ir` (010). New CI step runs `qa/rls_verify_v3.sql` (79 assertions) on a fresh database. |
| D2 | Medium | **Open** | The highest-risk path — camera face capture, liveness challenge, 3-attempt/2-minute cooldown, "Enroll now"/PIN fallback — has no automated coverage of its orchestration and no device run. | `face_verification_service.dart` 0/95, `face_enrollment_roster_screen.dart` 0/35, `student_face_verification_screen.dart` 194/362. No camera/emulator in this environment; `qa/DEVICE_CHECKLIST_FACE.md` is untracked and unexecuted. |
| D3 | Medium | **Open** | The QA'd state is not a commit: 5 modified, 9 staged deletions and 9 untracked paths (this report and the new suite included). Results cannot be reproduced from `cedf0b4` alone. | `git status --porcelain` (23 paths). |
| D4 | Low | **Open** | Every one of the 27 policies is `TO public`, and `anon` still holds table `SELECT` on 8 public tables (the 6 core tables plus consents and face templates). Exploitation needs a policy predicate that returns true without a JWT subject; none exists (anon sees 0 rows in every assertion), so this is defence-in-depth, not a leak. | `pg_policies.roles = {public}` ×27; anon grants: `attendance_records, attendance_sessions, enrollments, lectures, profiles, student_biometric_consents, student_face_templates, students`. |
| D5 | Low | **Open** | Five `SECURITY DEFINER` helpers remain executable by `PUBLIC` (`is_enrolled_in`, `teaches_lecture`, `my_student_id`, `current_user_role`, `teacher_can_manage_student_biometrics`). Each returns false/NULL without a JWT subject; no bypass found, but `REVOKE … FROM PUBLIC, GRANT … TO authenticated` would shrink the surface. | `pg_proc.proacl = {=X/postgres, …}` for those five. |
| D6 | Low | **Open (needs history rewrite)** | History still contains the 9 `supabase/.temp` files (project ref, linked-project JSON, pooler URL) across 3 commits, plus two ~93 MB `app.dill` build artifacts removed later in `10b344a`. No credential material: pickaxe over all 49 commits returns **0** hits for the JWT prefix `eyJhbGciOi`, no keystore/key.properties/`.env`/`env.json` was ever added, and `service_role` appears only as prose/SQL role names. | `/tmp/secret_sweep.log`; `git log --all -S'BEGIN PRIVATE KEY' --name-only` → only `flutter_app/.dart_tool/**/app.dill`. |
| D7 | Low | **Fixed in this pass** | `SHA256SUMS.txt` is only refreshed by `tool/build_release_apks.sh`, so a bare `flutter build apk --release` leaves the *previous* build's checksum beside the new APK — and a bare build without `--dart-define-from-file` also produces an APK with **no** `SUPABASE_URL` at all (verified: 0 hits in all three `libapp.so`), which fails the startup config gate. Observed sequence: checksums said `55e9e852…` over a `15e21182…` binary. | `tool/build_release_apks.sh:225` is the only writer; the sanctioned script run rebuilt and rewrote it to `cfb86352…`, with the URL and key present in every ABI. |
| D8 | Low | **Open** | `qa/no_default_pin_regression.test.mjs` passes but is not wired into any workflow, so it will silently rot. | `grep node .github/workflows/flutter-ci.yml` → no match. |
| D9 | Info | Accepted | Local build used JDK 21; CI pins JDK 17. Timings (analyze 252.7 s, tests 24:27, Gradle 3270.4 s) are inflated by 4 vCPU and swap thrash, not representative of CI. | §2 |
| D10 | Info | Accepted (documented) | SFace training-data provenance is unresolved, so commercial release remains blocked pending a rights review; the README states this. Not a code defect. | README "Attendance and biometric limitations" |
| D11 | Info | Open | Zero line coverage on `class_history_screen.dart` (0/98), `change_lecturer_pin_screen.dart` (0/59), `student_attendance_screen.dart` (1/78), `background_sync_service.dart` (0/22). These are secondary screens/services; no behavioural defect observed. | `qa/coverage_summary.py` |


---

## 6. Git hygiene and secret-material audit

### 6.1 `supabase/.temp/` (Supabase CLI local state)

| Check | Result |
|---|---|
| Tracked files at `HEAD` | 9 (`cli-latest`, `gotrue-version`, `linked-project.json`, `pooler-url`, `postgres-version`, `project-ref`, `rest-version`, `storage-migration`, `storage-version`) |
| Tracked now | **0** — `git rm -r --cached supabase/.temp` staged (index shows `D` for all 9) |
| Local files | **still present** (9 files untouched, `ls -la supabase/.temp/`) |
| Ignore rule | `.gitignore:26  supabase/.temp/` → `git check-ignore -v` confirms `supabase/.temp/project-ref` matches |
| History | 3 commits touch the path: `a02a2e8`, `20fdd85`, `ea7ec86` |

Those files are project metadata (project ref, pooler URL, versions), not a
credential, but they are machine-specific. The staged deletion must be
**committed** for the untracking to take effect.

### 6.2 Signing and environment material (requested check)

`git log --all -- <paths>` returns **0 commits** for every path below, and none
is tracked today:

| Path | On disk | Tracked | In history | Ignored by |
|---|---|---|---|---|
| `flutter_app/android/app/upload-keystore.jks` | no | no | no | `*.jks` (`.gitignore:21`) |
| `flutter_app/android/key.properties` | no | no | no | `flutter_app/android/.gitignore:12` |
| `.env` / `flutter_app/.env` | no | no | no | `.env*` (`.gitignore:7`) |
| `flutter_app/env.json` | **yes** | no | no | `env.json` (`.gitignore:20`) |
| `flutter_app/env.example.json` (template) | yes | **yes** (intended) | yes | — |

`flutter_app/env.json` contains exactly the keys `SUPABASE_URL` and
`SUPABASE_ANON_KEY` and nothing else; the anon key is the client-side,
RLS-constrained key that is compiled into the APK anyway. No `service_role` key,
JWT, private key or keystore material exists in the working tree or in any of
the 49 commits (pickaxe sweep in `/tmp/secret_sweep.log`).

### 6.3 History size

`.git` is 74 MB, dominated by two committed `.dart_tool/.../app.dill` artifacts
(93,449,328 and 94,661,240 bytes, deleted in `10b344a`). They contain no
credentials (`eyJhbGciOi` count = 0; the `SUPABASE_URL=` strings found are the
literal `String.fromEnvironment` names, not values). Removing them needs a
history rewrite and is optional.


---

## 7. Changes made during this pass

Everything the QA gate needed but did not find:

1. **`.gitignore`** — added the `supabase/.temp/` block (lines 23-26).
2. **Untracked `supabase/.temp/`** — `git rm -r --cached supabase/.temp`
   (staged, local files preserved).
3. **`README.md` — device check** — replaced the claim that `local_auth`
   "confirms that a fingerprint … was successfully used" with an explicit
   statement of what the check cannot prove and the `Teacher device check`
   label.
4. **`README.md` — face workflow** — added the "Student face workflow" section
   (entry points, consent, capture/quality gate, encryption envelope,
   verification thresholds, fallbacks, quick scan, debug-only evaluation).
5. **`README.md` — validation** — documents both SQL suites and how to run the
   QA suite locally.
6. **`qa/rls_verify_v3.sql`** (new) — 11 migrations applied from zero, 79
   assertions; the retention-purge check now asserts *no active consent
   remains* instead of a constant-zero row count.
7. **`.github/workflows/flutter-ci.yml`** — new step
   `Run independent QA RLS suite (migrations 001-011)` after the committed RLS
   suite (fresh database, `ON_ERROR_STOP=1`).
8. **Release artifact** — rebuilt through `tool/build_release_apks.sh` so the
   APK embeds `env.json` credentials and `SHA256SUMS.txt` describes the binary
   that is on disk (`cfb86352…`).

---

## 8. Reproduction

```bash
# PostgreSQL 16 (this host has no system Postgres; a local build was used)
export PATH=/tmp/pg16/bin:$PATH
pg_ctl -D /tmp/pgdata \
  -o '-p 55432 -k /tmp -c listen_addresses=127.0.0.1' -l /tmp/pg_server.log start

# committed suite (migrations 001-010)
createdb -h localhost -p 55432 -U postgres lg_repo
psql -X -v ON_ERROR_STOP=1 -h localhost -p 55432 -U postgres -d lg_repo \
     -f supabase/tests/rls_test.sql

# independent QA suite (001-011, 79 assertions) — same as the new CI step
createdb -h localhost -p 55432 -U postgres lectureguard_qa_v3
psql -X -v ON_ERROR_STOP=1 -h localhost -p 55432 -U postgres \
     -d lectureguard_qa_v3 -f qa/rls_verify_v3.sql

# app
cd flutter_app
flutter analyze --no-pub
flutter test --coverage --no-pub
bash tool/build_release_apks.sh                 # build + verify + checksum
bash tool/build_release_apks.sh --verify-only   # re-check an existing APK
cd .. && python3 qa/coverage_summary.py flutter_app/coverage/lcov.info
node qa/no_default_pin_regression.test.mjs
```


---

## 9. Verdict

**READY WITH RISKS.**

Every automated gate that can run on this machine is green: analysis clean,
175/175 tests passing, 63.2 % line coverage, the full migration set applied from
scratch with 79 privacy/RLS assertions passing, and a release APK that builds,
is zip-aligned, is v1+v2+v3 signed and has a matching SHA-256. The database-side
privacy model held under adversarial role impersonation: no client role outside
the roster teacher can read template ciphertext, the school key is unreachable
for every client role (including admin), students cannot write attendance,
consent is enforced before enrolment, and withdrawal/retention purge bytes,
flags and audit in one transaction.

The risks that keep this from a clean READY are about *what was not executed*,
not about a failing check:

1. **No device validation of face capture, liveness or the retry/cooldown path**
   (D2). This is the product's differentiator and its least-covered code. Run
   `qa/DEVICE_CHECKLIST_FACE.md` on a physical Android device and record the
   results.
2. **The tested state is not committed** (D3), and the `supabase/.temp`
   untracking has no effect until it is.
3. **The migration-011 CI step is new and has not run on a GitHub runner** (D1);
   confirm it on the next push before treating privacy regressions as gated.
4. **Production signing is untested here** (R15). It is proven only that a
   missing keystore degrades safely and loudly.

Recommended follow-ups, in order: commit the tree; run the device checklist; add
a frame-source seam to `face_verification_service.dart` so the
attempt/cooldown decision logic can be unit-tested without a camera; wire
`qa/no_default_pin_regression.test.mjs` into CI; optionally
`REVOKE … FROM PUBLIC` on the five definer helpers (D5) and scope the policies
`TO authenticated` (D4).

---

## 10. Sign-off

| Question | Answer |
|---|---|
| Are the privacy/RLS controls correct for migrations 001-011? | Yes — 79 assertions, exit 0, independently reproduced on a fresh cluster |
| Can the app be built and shipped from this tree? | Yes locally (debug-signed); production signing unverified by design |
| Is the documented behaviour honest about biometrics? | Yes after the README correction in this tree |
| Is the highest-risk feature (camera face verification) validated? | No — automated logic only, no device run |
| Are there leaked credentials in the repository? | No — keystore/key.properties/.env never tracked, no JWT anywhere in 49 commits |
| Overall | **READY WITH RISKS** — approve for a supervised pilot after the device checklist, not for unattended production |

