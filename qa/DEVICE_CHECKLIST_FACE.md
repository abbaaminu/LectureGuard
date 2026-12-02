# Device checklist — face enrolment, verification and match evaluation

Status: **NOT EXECUTED**. Every box starts unchecked. Copy this file into the QA
run folder, tick items as they are performed, and attach the requested
measurements and screenshots.

This checklist covers the face-specific paths only. The general PIN, session,
sync and kiosk checks remain in `qa/QA_REPORT.md` §6.

## Scope

| Area | Build under test | Why |
| --- | --- | --- |
| Consent-gated enrolment | Debug and profile | Five in-memory samples, encrypted template saved only after consent |
| 1:1 face verification | Debug and profile | Tapped-student check-in in Face preferred / Face required |
| Optional 1:N quick scan | Debug and profile | Off by default; threshold + margin behaviour |
| Match evaluation screen | **Debug only** | Score distributions and FAR/FRR exploration |
| 300-student roster, latency and memory | Profile (and debug for comparison) | Pass Mode start, scrolling and per-verification cost |
| Privacy and retention | Debug and profile | No image persistence, no embedding leakage |

## Prerequisites

- [ ] Android: one API 29-class device and one API 34-class device, both with a
      working camera. Record model, OS, RAM and whether it is low-end.
- [ ] iPhone/iPad: one Face ID device and one camera-only device, if available.
      Record model and iOS version.
- [ ] A 300-student test roster assigned to the signed-in teacher, with at least
      10 students available for consented enrolment.
- [ ] The bundled SFace model present for the face-mode tests, and a second
      build/device without it for the missing-model check.
- [ ] Written consent from every participant (or guardian) for the debug
      evaluation captures. The app does not record that consent.
- [ ] A stopwatch or screen recorder with timestamps, and a way to capture
      `adb shell dumpsys meminfo <package>` (Android).
- [ ] Test teacher account and PIN. Never use production student data.
- [ ] Confirm no screen recording or screenshot of the debug evaluation screen
      leaves the test device unless the QA folder is access-controlled.

## A. Enrolment and consent

- [ ] Open Lecture Picker → select the 300-student lecture → **Manage face
      enrolment**. The roster opens without a long freeze.
- [ ] Open a student with no template. The consent section shows self/guardian
      options, a consenter name field and an explicit consent checkbox.
- [ ] Without the explicit consent checkbox, **Continue to camera** is
      disabled and the camera stays closed. Complete the institutional consent
      process before ticking it.
- [ ] Tick consent and open the camera. The OS camera permission prompt appears
      on first use; deny it once and confirm a readable error and no partial
      template.
- [ ] Grant permission and capture five samples. The counter advances
      `Capture sample 1 of 5` → `5 of 5`; after the fifth accepted sample the
      template saves automatically and the camera closes.
- [ ] Cover the lens, move out of frame, or use a photo: the sample is rejected
      with a specific message and does not count toward five.
- [ ] Complete five samples. The roster row shows the student as enrolled after
      returning, and reopening the screen shows the saved state and a **Delete
      face data** action.
- [ ] Use **Delete face data**, confirm the dialog, and verify local deletion
      plus a queued revocation. The student must not verify until re-enrolled.
- [ ] Kill and relaunch the app. The template still verifies the same student
      (it is persisted encrypted, not held only in RAM).
- [ ] Withdraw consent for that student as the teacher. Confirm future uploads
      stop, the local template becomes unusable, and a re-enrolment is required.
- [ ] As an administrator, purge the student's templates in **Biometrics &
      Privacy**. Confirm the audit entry exists and contains no embedding bytes,
      nonce, MAC or key.
- [ ] Change the model version (or use a build with a different
      `faceEmbeddingModelVersion`). Old templates are ignored with a clear
      "re-enrol" state, not a crash or a false match.

## B. 1:1 face verification

- [ ] In Teacher Monitor, open the identity settings. **Teacher attested** must
      still be the default for a new teacher/device.
- [ ] Select **Face preferred**. For a student with a template, tapping the name
      opens the face screen; for a student without one, the lecturer
      attestation fallback is offered without a dead end.
- [ ] Select **Face required**. A student without a template cannot check in
      without the lecturer-PIN-with-reason override, and that override is
      recorded as `teacher_pin_override`, not `face_match`.
- [ ] Verify the correct student in good light: the challenge completes, the
      match is accepted at or above the default `0.363`, and the record is
      `identity_method = face_match`.
- [ ] Verify the wrong live face against the tapped student: the match is
      rejected and no attendance record is written.
- [ ] Repeat three failed comparisons: the student locks out (two-minute
      cooldown), a lockout message appears, and the lecturer-PIN fallback opens.
      Kill and relaunch mid-cooldown: the tracker is in memory only, so the
      lockout resets with the session — record this as a known residual risk.
- [ ] Complete a blink challenge. On a run that draws a head-turn challenge,
      ignore or fail the turn and confirm no sample is captured from a
      non-frontal frame. (Each verification draws one challenge.)
- [ ] Try a printed photo and a phone-screen replay. Record whether liveness
      rejects them; do not treat a pass as proof of presentation-attack
      resistance.
- [ ] Test bright backlight, low light, glasses, a face mask and a partially
      turned head. Record which conditions fail and whether the fallback is
      usable.
- [ ] Hold the camera 20–60 cm away and repeat. Confirm the oval guide and
      messages are readable and the sample is accepted at a typical distance.
- [ ] Deny camera permission, then grant it via system settings and retry. No
      record is created by the denied attempt.
- [ ] Background the app during the challenge. The camera closes, the
      unfinished check cancels, and no record appears.
- [ ] Rotate the device / change orientation during capture. The preview does
      not stretch or crop the oval incorrectly and the result is consistent.
- [ ] On iPhone/iPad, revoke Face ID/camera permission for the app and confirm a
      readable error with no crash.

## C. 1:N quick scan (off by default)

- [ ] Fresh install/settings: **Face quick scan in Pass Mode** is OFF and the
      scanner button is absent in Pass Mode.
- [ ] With no face model installed, the quick-scan switch is disabled and the
      reason is shown.
- [ ] Enable the switch under Face preferred or Face required. The scanner
      button appears in Pass Mode.
- [ ] Scan an enrolled student with a clear frontal face: the unique best match
      checks that student in. Confirm the record's identity method and that the
      name is correct.
- [ ] Scan someone not enrolled: no check-in occurs and a "not recognized"
      message appears.
- [ ] Scan with two enrolled students in view, or use a lookalike: ambiguous
      results are rejected in favour of tapping a name, never guessed.
- [ ] Temporarily lower `quickScanThreshold` and `quickScanMargin` in a debug
      build and repeat: confirm the ambiguity guard still rejects a narrow
      margin, then restore the defaults.
- [ ] Measure 20 quick scans on the 300-student roster. Record median and worst
      wall-clock time from shutter to result; flag anything over 2 s on the
      low-end Android device.
- [ ] Disable the switch again and confirm the scanner disappears and no stale
      state remains.

## D. Debug match-evaluation screen

This screen exists only in debug builds (`kDebugMode`). It is not an accuracy
certificate; two enrolments per person cannot validate a production threshold.

- [ ] In a **release/profile** build, open Teacher Monitor. The biotech-outline
      (face-evaluation) AppBar icon is absent.
- [ ] In a debug build, open Teacher Monitor. The icon is present with tooltip
      **Face match evaluation (debug)** and opens the screen.
- [ ] Without ticking the consent checkbox, the primary button is labelled
      **Capture first person**, is disabled, and the camera does not open.
- [ ] Tick **Each participant has consented to this development capture.** The
      button enables and opens the front camera.
- [ ] With consent, add one person: capture enrolment A, then enrolment B. The
      preview, capture and cancel controls are usable at 360 dp width.
- [ ] Tap **Cancel** mid-draft: the camera closes, the draft is discarded, and
      the person count stays 0.
- [ ] Add at least 10 consented people (10 genuine and 180 different-person
      comparisons). Confirm `People`, `Same-person comparisons` and
      `Different-person comparisons` match `n`, `n` and `2n(n−1)`.
- [ ] With one person only, the table renders and FAR shows **—** rather than 0
      or NaN.
- [ ] The histogram renders bins across the score range and does not overflow.
- [ ] Tap threshold rows from 0.00 to 1.00. The selected threshold, FAR, FRR and
      the detail line update together; tapping **Use production default** returns
      to `0.363`.
- [ ] Compare the FAR/FRR at the production default with the measured curve.
      Record the values but do not change the production threshold from this
      screen.
- [ ] Add a person whose first/second captures are very different (turn away,
      change lighting). The genuine score drops and the table updates after the
      second capture.
- [ ] Discard one person: counts drop by 1 genuine and `4(n−1)` cross
      comparisons, and the table recomputes without stale rows.
- [ ] Clear all: the threshold table and histogram disappear and the screen
      returns to the empty state.
- [ ] Background the app while the camera is open: the draft camera closes and
      the unfinished draft is discarded. Returning does not reopen it.
- [ ] Press system Back from the screen: the camera closes and captured people
      are zeroed. No confirmation of retained data appears because nothing is
      persisted.
- [ ] After using the screen, inspect the device for image files, cache entries
      or temp files created during the session. Gallery, app cache and shared
      storage must contain no captured frame or embedding.
- [ ] Capture logs with `adb logcat` during capture and evaluation. No embedding
      values, template bytes, nonce, MAC or key may appear.
- [ ] Force-stop the app during a capture. Relaunch and confirm there is no
      restored evaluation state.

## E. 300-student performance and memory

Run on the low-end Android device in profile mode; repeat on the newest device
for comparison. Record every number in the table below.

- [ ] Load the 300-student lecture. Record time from tapping the lecture to the
      first usable frame.
- [ ] Scroll the roster fast to the last student and back. Record visible jank
      and whether the app keeps the row height stable (no jumping or blank
      rows).
- [ ] Type in search while a 300-row roster is loaded. Record input latency and
      confirm the list filters without freezing.
- [ ] Enter Pass Mode with 300 students and 300 templates. Record time from the
      start action until the roster is usable and the checked-in count appears.
- [ ] During Pass Mode, record `adb shell dumpsys meminfo <package>` before
      load, after template load, and after 10 check-ins. Record the PSS/private
      dirty delta; the stated decrypted-template budget is 1 MiB.
- [ ] Verify the app does not retain a full-resolution frame: memory must not
      grow by an image-sized amount per check-in.
- [ ] Perform 20 tapped 1:1 verifications. Record median and worst time from
      sample capture to accept/reject.
- [ ] Perform 20 1:N quick scans on the 300-template roster. Record median and
      worst time and whether the result is stable across repeats.
- [ ] Leave Pass Mode idle for 10 minutes, then verify one student. No
      progressive slowdown or memory growth that survives a screen-off/on
      cycle.
- [ ] Background/foreground during Pass Mode. Templates reload or remain
      usable; the roster and checked-in count are intact.
- [ ] End the session and confirm the decrypted template cache is released
      (memory drops and quick scan no longer has templates).

### Measurement record

| Check | Device | Build | Median | Worst | Memory delta | Result |
| --- | --- | --- | --- | --- | --- | --- |
| Roster first frame (300) |  |  |  |  |  |  |
| Roster fast scroll |  |  |  |  |  |  |
| Pass Mode start (300 templates) |  |  |  |  |  |  |
| 1:1 verify |  |  |  |  |  |  |
| 1:N quick scan |  |  |  |  |  |  |
| 10-minute idle verify |  |  |  |  |  |  |
| Template load memory (PSS) |  |  |  |  |  |  |

## F. Privacy, storage and sync

- [ ] Enrol a student, then inspect the SQLite database. `face_templates` holds
      only ciphertext, nonce, MAC and metadata — no plaintext embedding and no
      image path.
- [ ] Inspect the device key store. The AES key is not in SQLite, logs,
      preferences, CSV exports or the audit table.
- [ ] Export attendance history/CSV. It contains the identity method and a
      coarse match band, never a raw similarity score, embedding or template
      byte.
- [ ] With airplane mode on, enrol a student. The template saves locally and a
      pending operation is queued; nothing is lost when the app is killed.
- [ ] Re-enable the network. Only templates for the teacher's assigned roster
      with active consent upload, and the queue drains.
- [ ] Sign in as a different teacher without that roster. The template cannot
      be downloaded or decrypted through the app.
- [ ] Withdraw consent while offline, then go online. Future uploads stop and
      the local/server cleanup is queued as specified.
- [ ] Enrol on device A, then enrol/verify the same student on device B as the
      same teacher. Confirm the school key path works and no plaintext key is
      displayed or logged.
- [ ] Change the school key (admin flow or test fixture), then verify old
      templates fail closed with a re-enrol message rather than a false accept.
- [ ] Confirm the app never writes a face image to the photo gallery, app
      documents, cache or a share sheet during enrolment, verification or
      evaluation.

## G. Sign-off

| Field | Value |
| --- | --- |
| Tester |  |
| Date |  |
| App version / git commit |  |
| Android device(s) and OS |  |
| iPhone/iPad and iOS |  |
| Face model present? |  |
| Roster size |  |
| Production threshold used | 0.363 |
| Quick scan threshold / margin | 0.45 / 0.08 |
| Decrypted-template budget | 1 MiB |
| Host benchmark command | `flutter test test/face_performance_benchmark_test.dart` |
| Open defects |  |

Result: **NOT VERIFIED** until every applicable box is ticked and the
measurement table is complete. Attach logs and memory captures to the QA run
folder; do not attach face images or embeddings.

