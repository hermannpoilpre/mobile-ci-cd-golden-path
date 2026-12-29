#!/usr/bin/env bash
# Mobile hygiene guardrails for iOS, Android, and Flutter repositories.
#
# Usage: scripts/check-mobile-hygiene.sh [ROOT]
#
# This is a fast, high-signal pre-flight check, not a replacement for a full
# SAST/DAST program. It fails on:
#   HYG001 committed signing material (keystores, profiles, .p8/.p12, ...)
#   HYG002 private key blocks in tracked text
#   HYG003 Android cleartext traffic or android:debuggable="true"
#   HYG004 iOS ATS NSAllowsArbitraryLoads enabled
#   HYG005 plaintext HTTP endpoints in app source/config (loopback and XML
#          namespaces are allowed)
#   HYG006 hardcoded signing passwords or keystore file paths
#   HYG007 release signing wired to the Android debug signing config
#   HYG008 WebView remote debugging left enabled
#
# Documentation, templates, tests, fixtures, scripts, and dependency/build
# directories are intentionally excluded so the guardrail stays high-signal.
# Compatible with Bash 3.2 (default macOS) and Bash 5 (Linux).

set -u

ROOT="${1:-.}"
if [[ ! -d "$ROOT" ]]; then
  echo "check-mobile-hygiene: root directory not found: $ROOT" >&2
  exit 2
fi
if [[ "$ROOT" != "/" ]]; then
  ROOT="${ROOT%/}"
fi

VIOLATIONS=0

report() {
  local rule="$1"
  local file="$2"
  local line="$3"
  local message="$4"
  local rel="${file#"$ROOT"/}"

  if [[ "$line" == "-" ]]; then
    printf '::error file=%s::%s %s\n' "$rel" "$rule" "$message"
  else
    printf '::error file=%s,line=%s::%s %s\n' "$rel" "$line" "$rule" "$message"
  fi
  VIOLATIONS=$((VIOLATIONS + 1))
}

report_matches() {
  local rule="$1"
  local file="$2"
  local message="$3"
  local hits="$4"
  local match line_no

  [[ -n "$hits" ]] || return 0
  while IFS= read -r match; do
    [[ -n "$match" ]] || continue
    line_no="${match%%:*}"
    report "$rule" "$file" "$line_no" "$message"
  done <<< "$hits"
}

# Loopback, reserved documentation domains, and XML namespace identifiers are
# not production endpoints. Everything else over plain HTTP is flagged.
HTTP_ALLOW='http://(localhost|127\.0\.0\.1|\[::1\]|10\.0\.2\.2|0\.0\.0\.0|example\.(com|org)|schemas\.android\.com|schemas\.xmlsoap\.org|www\.w3\.org|xml\.org|www\.apple\.com|purl\.org|java\.sun\.com|xmlns\.)'

FILES="$(
  find "$ROOT" \
    \( -type d \( \
      -name .git -o -name .github -o -name docs -o -name templates \
      -o -name tests -o -name fixtures -o -name scripts \
      -o -name node_modules -o -name vendor -o -name Pods \
      -o -name .dart_tool -o -name build -o -name DerivedData \
      -o -name .bundle -o -name .gradle -o -name .idea -o -name .vscode \
    \) -prune \) -o \
    \( -type f -print \) | sort
)"

while IFS= read -r file; do
  [[ -n "$file" ]] || continue
  base="$(basename "$file")"

  # HYG001: signing and store credential files must never be in the tree.
  case "$base" in
    *.p12|*.pfx|*.p8|*.pem|*.cer|*.mobileprovision|*.provisionprofile|*.keystore|*.jks|key.properties|keystore.properties|play-store-key.json)
      report HYG001 "$file" "-" "committed signing/store material ($base); remove it, rotate it, and inject it from CI secrets"
      ;;
  esac

  # HYG002: private key blocks in any text file.
  hits="$(grep -nIE -- '-----BEGIN (RSA |EC |DSA |OPENSSH |ENCRYPTED )?PRIVATE KEY-----' "$file" 2>/dev/null || true)"
  report_matches HYG002 "$file" "private key block committed to the repository; remove it and rotate the key" "$hits"

  # HYG003: insecure Android manifest flags.
  if [[ "$base" == "AndroidManifest.xml" ]]; then
    hits="$(grep -nE 'usesCleartextTraffic[[:space:]]*=[[:space:]]*"true"|android:debuggable[[:space:]]*=[[:space:]]*"true"' "$file" 2>/dev/null || true)"
    report_matches HYG003 "$file" "insecure Android manifest flag (cleartext traffic or debuggable=true)" "$hits"
  fi

  # HYG004: iOS App Transport Security exceptions that allow arbitrary loads.
  if [[ "$base" == "Info.plist" ]]; then
    ats_lines="$(
      awk '
        /<key>NSAllowsArbitraryLoads(InWebContent)?<\/key>/ { pending = NR; next }
        pending && /<true[[:space:]]*\/>/ { print pending; pending = 0; next }
        pending && /<false[[:space:]]*\/>/ { pending = 0; next }
        pending && NR > pending + 3 { pending = 0 }
      ' "$file" 2>/dev/null || true
    )"
    if [[ -n "$ats_lines" ]]; then
      while IFS= read -r line_no; do
        [[ -n "$line_no" ]] || continue
        report HYG004 "$file" "$line_no" "ATS NSAllowsArbitraryLoads is enabled; scope exceptions instead of disabling transport security"
      done <<< "$ats_lines"
    fi
  fi

  scan_text=0
  case "$base" in
    *.swift|*.m|*.mm|*.h|*.kt|*.kts|*.java|*.dart|*.gradle|*.properties|*.json|*.plist|*.xml|*.yaml|*.yml|*.toml|*.env|*.example|Fastfile|Appfile|Matchfile|Gymfile)
      scan_text=1
      ;;
  esac
  [[ "$scan_text" -eq 1 ]] || continue

  # HYG005: plaintext HTTP endpoints, excluding comments and known-safe hosts.
  if grep -qE 'http://' "$file" 2>/dev/null; then
    while IFS= read -r match; do
      [[ -n "$match" ]] || continue
      content="${match#*:}"
      trimmed="${content#"${content%%[![:space:]]*}"}"
      case "$trimmed" in
        //*|\#*|\**|/\*) continue ;;
      esac
      if printf '%s\n' "$content" | grep -Eq "$HTTP_ALLOW"; then
        continue
      fi
      line_no="${match%%:*}"
      report HYG005 "$file" "$line_no" "plaintext HTTP endpoint in app source/config; use HTTPS or a scoped debug-only exception"
    done <<< "$(grep -nE 'http://' "$file" 2>/dev/null || true)"
  fi

  # HYG006/HYG007: Android signing configuration.
  if [[ "$base" == *.gradle || "$base" == *.gradle.kts ]]; then
    hits="$(grep -nEI "(storePassword|keyPassword)[[:space:]]*[:=]?[[:space:]]*[\"'][^\"']+[\"']|storeFile[[:space:]]*[:=]?[[:space:]]*file\\(?[\"'][^\"']+\\.(jks|keystore)[\"']" "$file" 2>/dev/null || true)"
    report_matches HYG006 "$file" "hardcoded Android signing secret or keystore path; read it from environment variables or Gradle properties" "$hits"

    hits="$(grep -nE "signingConfigs\\.debug|signingConfigs\\.getByName\\([\"']debug[\"']\\)" "$file" 2>/dev/null || true)"
    report_matches HYG007 "$file" "Android release configuration references the debug signing config" "$hits"
  fi

  if [[ "$base" == "gradle.properties" ]]; then
    hits="$(grep -nEi '^(RELEASE_)?(STORE|KEY)_?(PASSWORD|PASS)[[:space:]]*[:=][[:space:]]*[^[:space:]]+' "$file" 2>/dev/null || true)"
    report_matches HYG006 "$file" "hardcoded signing password in gradle.properties; inject it from CI secrets" "$hits"
  fi

  if [[ "$base" == "Fastfile" || "$base" == "Appfile" || "$base" == "Matchfile" || "$base" == "Gymfile" ]]; then
    hits="$(grep -nEI "(storePassword|keyPassword|keychain_password|MATCH_PASSWORD)[[:space:]]*[:=][[:space:]]*[\"'][^\"']+[\"']" "$file" 2>/dev/null || true)"
    report_matches HYG006 "$file" "hardcoded signing secret in a Fastlane file; read it from ENV" "$hits"
  fi

  # HYG008: WebView debugging left enabled in app code.
  case "$base" in
    *.java|*.kt|*.swift|*.m|*.dart)
      hits="$(grep -nE 'setWebContentsDebuggingEnabled[[:space:]]*\([[:space:]]*true[[:space:]]*\)|isInspectable[[:space:]]*=[[:space:]]*true' "$file" 2>/dev/null || true)"
      report_matches HYG008 "$file" "WebView remote debugging appears enabled; gate it behind debug builds" "$hits"
      ;;
  esac
done <<< "$FILES"

if [[ "$VIOLATIONS" -gt 0 ]]; then
  echo "Mobile hygiene check FAILED: $VIOLATIONS violation(s) in $ROOT"
  exit 1
fi

echo "Mobile hygiene check passed: no committed signing material, insecure transport/debug flags, or hardcoded signing secrets found in $ROOT"
