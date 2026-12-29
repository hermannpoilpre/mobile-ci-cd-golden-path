#!/usr/bin/env bash
# Verifies that Fastlane fails fast on bad input or missing credentials and
# never reaches a build, signing, network, or store operation by accident.
# All commands here are intentionally negative-path or dry-run tests.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
# Taskfile and CI may pass relative Bundler paths; resolve them against this
# repository so bundle exec still works from the temporary Appfile directory.
if [[ -z "${BUNDLE_GEMFILE:-}" || "${BUNDLE_GEMFILE}" != /* ]]; then
  export BUNDLE_GEMFILE="$REPO_ROOT/fastlane/Gemfile"
fi
if [[ -z "${BUNDLE_PATH:-}" || "${BUNDLE_PATH}" != /* ]]; then
  export BUNDLE_PATH="$REPO_ROOT/fastlane/vendor/bundle"
fi
cd "$REPO_ROOT"
export FASTLANE_SKIP_UPDATE_CHECK="${FASTLANE_SKIP_UPDATE_CHECK:-1}"
export FASTLANE_HIDE_CHANGELOG="${FASTLANE_HIDE_CHANGELOG:-1}"
export FASTLANE_DISABLE_COLORS="${FASTLANE_DISABLE_COLORS:-1}"

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

fail() {
  echo "Fastlane contract test FAILED: $*" >&2
  exit 1
}

assert_fails_with() {
  local name="$1"
  local expected="$2"
  shift 2
  local log="$TMP_DIR/$name.log"
  local status

  set +e
  "$@" >"$log" 2>&1
  status=$?
  set -e

  if [[ "$status" -eq 0 ]]; then
    cat "$log" >&2
    fail "$name should have failed"
  fi
  if ! grep -q "$expected" "$log"; then
    cat "$log" >&2
    fail "$name did not include expected text: $expected"
  fi
}

# Invalid platform must fail before touching any toolchain.
assert_fails_with "invalid-platform" "Unsupported platform 'windows'" \
  env DRY_RUN=false bundle exec fastlane ci_test platform:windows

# Invalid SemVer must fail before credential lookup.
assert_fails_with "invalid-version" "Invalid release version 'not-semver'" \
  env -u ASC_KEY_ID -u ASC_ISSUER_ID -u ASC_KEY_CONTENT \
      -u MATCH_GIT_URL -u MATCH_PASSWORD -u IOS_SCHEME \
      DRY_RUN=false bundle exec fastlane beta_ios version:not-semver

# Live iOS release fails fast when credentials/configuration are absent.
assert_fails_with "ios-missing-config" "Missing required environment variable(s)" \
  env -u ASC_KEY_ID -u ASC_ISSUER_ID -u ASC_KEY_CONTENT \
      -u MATCH_GIT_URL -u MATCH_PASSWORD -u IOS_SCHEME \
      -u IOS_WORKSPACE -u IOS_PROJECT -u IOS_BUNDLE_ID -u APPLE_TEAM_ID \
      DRY_RUN=false bundle exec fastlane beta_ios version:1.4.0

# iOS project configuration is validated before any keychain or Match operation.
assert_fails_with "ios-ambiguous-project" "Set only one of IOS_WORKSPACE or IOS_PROJECT" \
  env -u TESTFLIGHT_DISTRIBUTE_EXTERNAL -u TESTFLIGHT_SKIP_WAITING -u TESTFLIGHT_GROUPS \
      ASC_KEY_ID=dummy ASC_ISSUER_ID=dummy ASC_KEY_CONTENT=dummy \
      MATCH_GIT_URL=https://example.invalid/signing.git MATCH_PASSWORD=dummy \
      IOS_SCHEME=App IOS_BUNDLE_ID=com.example.app APPLE_TEAM_ID=ABCDE12345 \
      IOS_WORKSPACE=App.xcworkspace IOS_PROJECT=App.xcodeproj \
      DRY_RUN=false bundle exec fastlane beta_ios version:1.4.0

# External TestFlight distribution requires explicit groups and waits for processing.
assert_fails_with "ios-external-without-groups" "requires TESTFLIGHT_GROUPS" \
  env -u IOS_PROJECT -u TESTFLIGHT_GROUPS -u TESTFLIGHT_SKIP_WAITING \
      ASC_KEY_ID=dummy ASC_ISSUER_ID=dummy ASC_KEY_CONTENT=dummy \
      MATCH_GIT_URL=https://example.invalid/signing.git MATCH_PASSWORD=dummy \
      IOS_SCHEME=App IOS_WORKSPACE=App.xcworkspace IOS_BUNDLE_ID=com.example.app APPLE_TEAM_ID=ABCDE12345 \
      TESTFLIGHT_DISTRIBUTE_EXTERNAL=true \
      DRY_RUN=false bundle exec fastlane beta_ios version:1.4.0

assert_fails_with "ios-external-skip-waiting" "cannot be combined" \
  env -u IOS_PROJECT ASC_KEY_ID=dummy ASC_ISSUER_ID=dummy ASC_KEY_CONTENT=dummy \
      MATCH_GIT_URL=https://example.invalid/signing.git MATCH_PASSWORD=dummy \
      IOS_SCHEME=App IOS_WORKSPACE=App.xcworkspace IOS_BUNDLE_ID=com.example.app APPLE_TEAM_ID=ABCDE12345 \
      TESTFLIGHT_GROUPS=internal-beta TESTFLIGHT_SKIP_WAITING=true TESTFLIGHT_DISTRIBUTE_EXTERNAL=true \
      DRY_RUN=false bundle exec fastlane beta_ios version:1.4.0

# Live Android release fails fast when credentials/configuration are absent.
assert_fails_with "android-missing-config" "Missing required environment variable(s)" \
  env -u GOOGLE_PLAY_JSON_KEY -u ANDROID_KEYSTORE_PATH \
      -u ANDROID_KEYSTORE_PASSWORD -u ANDROID_KEY_ALIAS -u ANDROID_KEY_PASSWORD \
      -u ANDROID_PACKAGE_NAME \
      DRY_RUN=false bundle exec fastlane beta_android version:1.4.0

# The example package must be rejected before Gradle runs.
assert_fails_with "android-example-package" "Set ANDROID_PACKAGE_NAME" \
  env -u ANDROID_PACKAGE_NAME \
      GOOGLE_PLAY_JSON_KEY='{"type":"service_account"}' \
      ANDROID_KEYSTORE_PATH=/tmp/does-not-exist.jks \
      ANDROID_KEYSTORE_PASSWORD=dummy ANDROID_KEY_ALIAS=dummy ANDROID_KEY_PASSWORD=dummy \
      DRY_RUN=false bundle exec fastlane beta_android version:1.4.0

# Appfile.example must load for top-level lanes (no for_platform block needed).
APPFILE_CHECK="$TMP_DIR/appfile-check"
mkdir -p "$APPFILE_CHECK/fastlane"
cp "$REPO_ROOT/fastlane/Appfile.example" "$APPFILE_CHECK/fastlane/Appfile"
if ! (cd "$APPFILE_CHECK" && \
      ANDROID_PACKAGE_NAME=com.acme.test \
      IOS_BUNDLE_ID=com.acme.ios \
      APPLE_TEAM_ID=TEAM123456 \
      bundle exec ruby -e 'require "fastlane"; abort "package mismatch" unless CredentialsManager::AppfileConfig.try_fetch_value(:package_name) == "com.acme.test"; abort "bundle mismatch" unless CredentialsManager::AppfileConfig.try_fetch_value(:app_identifier) == "com.acme.ios"; abort "team mismatch" unless CredentialsManager::AppfileConfig.try_fetch_value(:team_id) == "TEAM123456"'); then
  fail "Appfile.example did not expose identifiers to top-level lanes"
fi

echo "Fastlane contract tests passed: invalid input, unsafe options, missing credentials, and Appfile loading"
