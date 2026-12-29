#!/usr/bin/env bash
# Check one APK for the package/install invariants that can be verified offline.
#
#   tool/check_install_readiness.sh                 # gate before a build/publish
#   tool/check_install_readiness.sh --post-build    # verify the APK just built
#   tool/check_install_readiness.sh --apk=PATH      # check another copy
#
# --require-release-signing (or REQUIRE_RELEASE_SIGNING=true, the same contract
# build_release_apks.sh honours) turns a debug-signed APK into a hard failure;
# CI sets it on tag pushes.
#
# The versionCode rule follows build_release_apks.sh: that script writes the
# build number to tool/last_version_code.txt only after the build, signature,
# alignment and checksum checks succeed, so the APK it just produced carries
# versionCode == last_version_code.txt. A plain run therefore requires
# versionCode > recorded (it must be newer than anything already recorded);
# --post-build relaxes that to >= so the APK from the build that just ran can be
# verified. An APK older than the recorded number always fails either way.
set -euo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
APP_DIR=$(cd -- "$SCRIPT_DIR/.." && pwd)
cd "$APP_DIR"

APK="build/app/outputs/flutter-apk/app-release.apk"
LAST_VERSION_CODE="tool/last_version_code.txt"
REQUIRE_RELEASE_SIGNING=$(printf '%s' "${REQUIRE_RELEASE_SIGNING:-false}" | tr '[:upper:]' '[:lower:]')
POST_BUILD=false
for arg in "$@"; do
  case "$arg" in
    --require-release-signing) REQUIRE_RELEASE_SIGNING=true ;;
    --post-build) POST_BUILD=true ;;
    --apk=*) APK=${arg#*=} ;;
    -h | --help)
      echo "usage: bash tool/check_install_readiness.sh [--apk=PATH] [--require-release-signing] [--post-build]"
      exit 0
      ;;
    *) echo "error: unknown option '$arg'" >&2; exit 64 ;;
  esac
done

failures=0
pass() { printf 'PASS  %s\n' "$1"; }
fail() { printf 'FAIL  %s\n' "$1"; failures=$((failures + 1)); }

if [[ ! -f "$APK" ]]; then
  fail "APK exists: $APK"
  exit 1
fi
pass "APK exists: $APK"

SDK_DIR="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-$HOME/toolchains/android-sdk}}"
BUILD_TOOLS=$(
  find "$SDK_DIR/build-tools" -mindepth 1 -maxdepth 1 -type d 2>/dev/null |
    sort -V | tail -n 1 || true
)
AAPT2=$(command -v aapt2 || true)
APKSIGNER=$(command -v apksigner || true)
ZIPALIGN=$(command -v zipalign || true)
if [[ -n "$BUILD_TOOLS" ]]; then
  [[ -n "$AAPT2" ]] || AAPT2="$BUILD_TOOLS/aapt2"
  [[ -n "$APKSIGNER" ]] || APKSIGNER="$BUILD_TOOLS/apksigner"
  [[ -n "$ZIPALIGN" ]] || ZIPALIGN="$BUILD_TOOLS/zipalign"
fi
for tool in "$AAPT2" "$APKSIGNER" "$ZIPALIGN"; do
  if [[ -z "$tool" || ! -x "$tool" ]]; then
    fail "Android SDK tool available: ${tool:-missing}"
    exit 1
  fi
done
pass "Android SDK tools available"

if ! badging=$("$AAPT2" dump badging "$APK" 2>&1); then
  fail "aapt2 can read APK"
  printf '%s\n' "$badging" >&2
  exit 1
fi
pass "aapt2 can read APK"

package=$(sed -n "s/^package: name='\([^']*\)'.*/\1/p" <<<"$badging" | head -n 1)
version_code=$(sed -n "s/^package:.*versionCode='\([^']*\)'.*/\1/p" <<<"$badging" | head -n 1)
if [[ "$package" == "com.lectureguard.lecture_guard" ]]; then
  pass "applicationId is com.lectureguard.lecture_guard"
else
  fail "applicationId is com.lectureguard.lecture_guard (found '${package:-missing}')"
fi

if [[ "$badging" == *"application-debuggable='true'"* ]]; then
  fail "APK is not debuggable"
else
  pass "APK is not debuggable"
fi

if [[ "$badging" == *"native-code: '"*arm64-v8a*"'"* ]]; then
  pass "APK contains arm64-v8a"
else
  fail "APK contains arm64-v8a"
fi
if [[ "$badging" == *"native-code: '"*armeabi-v7a*"'"* ]]; then
  pass "APK contains armeabi-v7a"
else
  fail "APK contains armeabi-v7a"
fi

if [[ "$version_code" =~ ^[0-9]+$ && -f "$LAST_VERSION_CODE" ]]; then
  last=$(tr -d '[:space:]' <"$LAST_VERSION_CODE")
  if [[ "$last" =~ ^[0-9]+$ ]] && (( 10#$version_code > 10#$last)); then
    pass "versionCode $version_code is greater than recorded $last"
  elif [[ "$POST_BUILD" == true && "$last" =~ ^[0-9]+$ ]] && (( 10#$version_code == 10#$last)); then
    pass "versionCode $version_code matches recorded $last (post-build)"
  elif [[ "$last" =~ ^[0-9]+$ ]] && (( 10#$version_code < 10#$last )); then
    fail "versionCode $version_code is not older than recorded $last (stale APK: rebuild with tool/build_release_apks.sh)"
  elif [[ "$last" =~ ^[0-9]+$ ]]; then
    fail "versionCode $version_code is greater than recorded $last (pass --post-build to accept versionCode == recorded)"
  else
    fail "$LAST_VERSION_CODE contains one integer (found '${last:-empty}')"
  fi
else
  fail "versionCode is numeric and $LAST_VERSION_CODE exists"
fi

if "$ZIPALIGN" -c -v 4 "$APK" >/dev/null 2>&1; then
  pass "APK is zipaligned"
else
  fail "APK is zipaligned"
fi

if ! certs=$("$APKSIGNER" verify -v --print-certs --min-sdk-version 21 "$APK" 2>&1); then
  fail "APK signature is valid"
  printf '%s\n' "$certs" >&2
else
  pass "APK signature is valid"
fi
if grep -q 'Verified using v1 scheme (JAR signing): true' <<<"$certs" &&
   grep -q 'Verified using v2 scheme (APK Signature Scheme v2): true' <<<"$certs"; then
  pass "APK has v1+v2 signatures"
else
  fail "APK has v1+v2 signatures"
fi
debug_signed=false
if grep -q 'CN=Android Debug' <<<"$certs"; then
  debug_signed=true
fi
if [[ "$REQUIRE_RELEASE_SIGNING" == true && "$debug_signed" == true ]]; then
  fail "release signing required; APK is debug-signed"
elif [[ "$debug_signed" == true ]]; then
  pass "APK is debug-signed (release signing not required)"
else
  pass "APK is release-signed"
fi

if (( failures > 0)); then
  printf '\nFAIL  %d readiness check(s) failed.\n' "$failures"
  exit 1
fi
printf '\nPASS  All install readiness checks passed.\n'
