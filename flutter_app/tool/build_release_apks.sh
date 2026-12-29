#!/usr/bin/env bash
# Build, verify and checksum the single installable LectureGuard release APK.
#
#   tool/build_release_apks.sh                          # build app-release.apk
#   tool/build_release_apks.sh --require-release-signing
#   tool/build_release_apks.sh --verify-only            # re-check the built APK
#
# Exactly ONE artifact is published: the universal app-release.apk. Per-ABI
# split APKs are no longer built, and copies left behind by an older
# --split-per-abi run are deleted. Their offset versionCodes (2002/3002/4002)
# look like a downgrade next to the universal APK's versionCode (3), so Android
# rejects the switch with "App not installed" and the install loses its data.
#
# Supabase credentials come from the environment (CI passes SUPABASE_URL and
# SUPABASE_ANON_KEY), otherwise from flutter_app/env.json (see env.example.json).
#
# The APK is built signed (v1 + v2 + v3, see android/app/build.gradle.kts),
# zip-aligned and verified with apksigner, then listed in SHA256SUMS.txt next to
# the binary so a download can be checked before it is copied to a phone.
# --require-release-signing (or REQUIRE_RELEASE_SIGNING=true, which CI sets on
# tag pushes) turns missing or broken release signing into a hard failure
# instead of a debug-signed APK that Android refuses to install as an update.
set -euo pipefail

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
APP_DIR=$(cd -- "$SCRIPT_DIR/.." && pwd)
cd "$APP_DIR"

OUT="build/app/outputs/flutter-apk"
UNIVERSAL_APK="$OUT/app-release.apk"
CHECKSUMS="$OUT/SHA256SUMS.txt"
PUBSPEC="pubspec.yaml"
LAST_VERSION_CODE="tool/last_version_code.txt"
KEY_PROPERTIES="android/key.properties"
# storeFile in key.properties is resolved relative to android/app (the Gradle
# module directory), not the Flutter project root.
KEYSTORE_DIR="android/app"

VERIFY_ONLY=false
REQUIRE_RELEASE_SIGNING=$(printf '%s' "${REQUIRE_RELEASE_SIGNING:-false}" | tr '[:upper:]' '[:lower:]')
for arg in "$@"; do
  case "$arg" in
    --verify-only) VERIFY_ONLY=true ;;
    --require-release-signing) REQUIRE_RELEASE_SIGNING=true ;;
    # Kept as a no-op: the universal APK is the only artifact now.
    --universal-only) ;;
    -h | --help)
      sed -n '2,/^[^#]/p' "${BASH_SOURCE[0]}" | sed -e '/^[^#]/d' -e 's/^# \{0,1\}//'
      exit 0
      ;;
    *)
      echo "error: unknown option '$arg'" >&2
      exit 64
      ;;
  esac
done

# Flutter derives versionCode from the build number in pubspec.yaml
# (version: x.y.z+N). Never allow a release build to reuse or lower N.
if [[ "$VERIFY_ONLY" != true ]]; then
  version_line=$(sed -n 's/^version:[[:space:]]*//p' "$PUBSPEC" | head -n 1)
  if [[ ! "$version_line" =~ ^[^+]+\+[0-9]+$ ]]; then
    echo "error: $PUBSPEC must use version: x.y.z+N with an integer build number." >&2
    exit 1
  fi
  build_number=${version_line##*+}
  if [[ ! -f "$LAST_VERSION_CODE" ]]; then
    echo "error: $LAST_VERSION_CODE is missing." >&2
    exit 1
  fi
  last_version_code=$(tr -d '[:space:]' <"$LAST_VERSION_CODE")
  if [[ ! "$last_version_code" =~ ^[0-9]+$ ]]; then
    echo "error: $LAST_VERSION_CODE must contain one integer." >&2
    exit 1
  fi
  if (( 10#$build_number <= 10#$last_version_code )); then
    echo "error: pubspec build number $build_number is not greater than $LAST_VERSION_CODE ($last_version_code)." >&2
    echo "       Bump version: x.y.z+N in $PUBSPEC before building." >&2
    exit 1
  fi
  echo "==> versionCode guard: $build_number > $last_version_code"
fi

read_property() {
  local key=$1 file=$2 value
  value=$(sed -n "s/^[[:space:]]*${key}[[:space:]]*=[[:space:]]*//p" "$file" | tail -n 1)
  value=${value%$'\r'}
  value=${value#"${value%%[![:space:]]*}"}
  value=${value%"${value##*[![:space:]]}"}
  printf '%s' "$value"
}

# --- release signing preflight -------------------------------------------
# Without key.properties Gradle falls back to the debug key. Such an APK
# installs on a fresh phone, but its signature differs from every published
# build, so Android refuses it as an update ("App not installed as package
# appears to be invalid" / INSTALL_FAILED_UPDATE_INCOMPATIBLE). Warn for local
# builds, fail hard for CI tag builds.
release_signing_ready=false
if [[ -f "$KEY_PROPERTIES" ]]; then
  missing_properties=()
  for property in storePassword keyPassword keyAlias storeFile; do
    [[ -n "$(read_property "$property" "$KEY_PROPERTIES")" ]] || missing_properties+=("$property")
  done
  if [[ ${#missing_properties[@]} -gt 0 ]]; then
    echo "error: $KEY_PROPERTIES is incomplete (missing: ${missing_properties[*]})." >&2
    echo "       Set storePassword, keyPassword, keyAlias and storeFile, or delete the" >&2
    echo "       file to fall back to a debug-signed local build." >&2
    exit 1
  fi

  store_file=$(read_property storeFile "$KEY_PROPERTIES")
  if [[ "$store_file" = /* ]]; then
    keystore=$store_file
  else
    keystore="$KEYSTORE_DIR/$store_file"
  fi
  if [[ ! -s "$keystore" ]]; then
    echo "error: release keystore '$keystore' (storeFile in $KEY_PROPERTIES) is missing or empty." >&2
    echo "       Put the upload keystore in $KEYSTORE_DIR/ (CI decodes ANDROID_KEYSTORE_BASE64" >&2
    echo "       there), or delete $KEY_PROPERTIES for a debug-signed local build." >&2
    exit 1
  fi

  # Fail here rather than deep inside Gradle when the keystore is corrupt or
  # key.properties does not match it (wrong passwords or alias).
  if command -v keytool >/dev/null 2>&1; then
    store_password=$(read_property storePassword "$KEY_PROPERTIES")
    key_alias=$(read_property keyAlias "$KEY_PROPERTIES")
    if ! keytool -list -keystore "$keystore" -storepass "$store_password" -alias "$key_alias" >/dev/null 2>&1; then
      echo "error: keytool cannot open '$keystore' with this storePassword/keyAlias." >&2
      echo "       The keystore is corrupt, or $KEY_PROPERTIES does not match it." >&2
      exit 1
    fi
  fi
  release_signing_ready=true
  echo "==> release signing: $keystore"
elif [[ "$REQUIRE_RELEASE_SIGNING" == true ]]; then
  echo "error: release signing is required but $KEY_PROPERTIES is missing." >&2
  echo "       Provide ANDROID_KEYSTORE_BASE64, ANDROID_STORE_PASSWORD, ANDROID_KEY_ALIAS" >&2
  echo "       and ANDROID_KEY_PASSWORD and decode them as .github/workflows/flutter-ci.yml" >&2
  echo "       does before building a publishable APK." >&2
  exit 1
else
  echo "warning: $KEY_PROPERTIES is missing; this APK will be signed with the debug key." >&2
  echo "         It installs on a phone, but it can never replace a release-signed install." >&2
  echo "         See the README for the keystore setup." >&2
fi

defines=()
if [[ "$VERIFY_ONLY" == true ]]; then
  : # credentials are only needed to build
elif [[ -n "${SUPABASE_URL:-}" && -n "${SUPABASE_ANON_KEY:-}" ]]; then
  defines+=(
    --dart-define="SUPABASE_URL=$SUPABASE_URL"
    --dart-define="SUPABASE_ANON_KEY=$SUPABASE_ANON_KEY"
  )
elif [[ -f env.json ]]; then
  defines+=(--dart-define-from-file=env.json)
else
  echo "error: set SUPABASE_URL and SUPABASE_ANON_KEY, or create" >&2
  echo "       flutter_app/env.json (copy env.example.json and fill it in)." >&2
  exit 1
fi

SDK_DIR="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-$HOME/toolchains/android-sdk}}"
BUILD_TOOLS=$(
  find "$SDK_DIR/build-tools" -mindepth 1 -maxdepth 1 -type d 2>/dev/null |
    sort -V | tail -n 1 || true
)
if [[ -z "$BUILD_TOOLS" ]]; then
  echo "error: no Android build-tools found under $SDK_DIR/build-tools" >&2
  exit 1
fi

APKSIGNER="$BUILD_TOOLS/apksigner"
ZIPALIGN="$BUILD_TOOLS/zipalign"
if [[ ! -x "$APKSIGNER" && -f "$APKSIGNER.bat" ]]; then
  APKSIGNER="$APKSIGNER.bat"
fi
for tool in "$APKSIGNER" "$ZIPALIGN"; do
  if [[ ! -e "$tool" ]]; then
    echo "error: $tool missing from $BUILD_TOOLS (install Android build-tools)" >&2
    exit 1
  fi
done

if [[ "$VERIFY_ONLY" == true ]]; then
  echo "==> skipping build (--verify-only)"
else
  echo "==> flutter build apk --release (universal, single APK)"
  flutter build apk --release --no-pub "${defines[@]}"
fi

# Remove per-ABI APKs left by an earlier --split-per-abi run so a stale split
# file can never be uploaded or attached to a release by accident.
shopt -s nullglob
stale_apks=("$OUT"/app-*-release.apk*)
shopt -u nullglob
if [[ ${#stale_apks[@]} -gt 0 ]]; then
  echo "==> removing stale split APKs"
  for stale in "${stale_apks[@]}"; do
    echo "    $(basename "$stale")"
    rm -f -- "$stale"
  done
fi

if [[ ! -f "$UNIVERSAL_APK" ]]; then
  echo "error: $UNIVERSAL_APK was not produced; the release build failed." >&2
  exit 1
fi

debug_signed=false
apk=$UNIVERSAL_APK
name=$(basename "$apk")

echo "==> verifying $name"
if ! "$ZIPALIGN" -c -v 4 "$apk" >/dev/null 2>&1; then
  echo "error: $name is not zip-aligned (install fails with INSTALL_PARSE_FAILED)" >&2
  exit 1
fi

# --min-sdk-version 21 makes apksigner validate the v1 (JAR) signature as well;
# with the APK's own minSdk (24) it only checks v2/v3 and reports
# "Verified using v1 scheme (JAR signing): false" for a perfectly good APK.
if ! certs=$("$APKSIGNER" verify -v --print-certs --min-sdk-version 21 "$apk" 2>&1); then
  echo "error: $name is not signed correctly:" >&2
  echo "$certs" >&2
  exit 1
fi
# Surface the signer so a debug key can never be published unnoticed.
grep -E 'Verified using|Signer #1 certificate DN' <<<"$certs" | sed 's/^/    /'

if ! grep -q 'Verified using v1 scheme (JAR signing): true' <<<"$certs"; then
  echo "error: v1 (JAR) signature missing from $name" >&2
  echo "       android/app/build.gradle.kts must keep enableV1Signing = true;" >&2
  echo "       v2-only APKs are rejected by some OEM package installers." >&2
  exit 1
fi

if grep -q 'CN=Android Debug' <<<"$certs"; then
  debug_signed=true
  if [[ "$REQUIRE_RELEASE_SIGNING" == true ]]; then
    echo "error: $name is signed with the Android debug key, not the upload key." >&2
    echo "       Fix android/key.properties and android/app/upload-keystore.jks before" >&2
    echo "       publishing; a debug-signed APK cannot update a release-signed install." >&2
    exit 1
  fi
fi

# SHA256SUMS.txt lists exactly the one published binary; the file is rewritten
# (not appended to) so checksums of deleted split APKs cannot linger.
printf '%s  %s\n' "$(sha256sum "$apk" | cut -d' ' -f1)" "$name" >"$CHECKSUMS"

# A split APK left in the output directory would be picked up by broad artifact
# globs; refuse to finish while one exists.
shopt -s nullglob
leftovers=("$OUT"/app-*-release.apk)
shopt -u nullglob
if [[ ${#leftovers[@]} -gt 0 ]]; then
  echo "error: split APKs are still present in $OUT:" >&2
  printf '       %s\n' "${leftovers[@]##*/}" >&2
  echo "       Only $name may be published." >&2
  exit 1
fi

# Record the build number only after the build, signing, alignment and checksum
# checks all succeeded. A failed release build never advances the guard.
if [[ "$VERIFY_ONLY" != true ]]; then
  printf '%s\n' "$build_number" >"$LAST_VERSION_CODE"
fi

echo
echo "Release APK in $APP_DIR/$OUT"
printf '  %-28s %s\n' "$name" "$(du -h "$apk" | cut -f1)"
printf '  %-28s %s\n' "SHA-256 checksums:" "$CHECKSUMS"
cat "$CHECKSUMS" | sed 's/^/  /'
echo
if [[ "$debug_signed" == true ]]; then
  echo "NOTICE: $name is signed with the debug key because android/key.properties"
  echo "        is missing. It installs on a fresh phone, but it can never be"
  echo "        published or used to update a release-signed install. Uninstall any"
  echo "        existing LectureGuard build (different signature) before installing"
  echo "        this file. See the README for the keystore setup."
elif [[ "$release_signing_ready" == true ]]; then
  echo "OK: $name is signed with the upload key from $KEY_PROPERTIES."
  echo "    If an older build signed with another key is already installed,"
  echo "    uninstall com.lectureguard.lecture_guard once, then install this APK."
fi
