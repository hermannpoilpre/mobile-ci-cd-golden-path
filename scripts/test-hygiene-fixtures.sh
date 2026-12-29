#!/usr/bin/env bash
# Verifies the mobile hygiene guardrail against safe and deliberately unsafe
# fixtures. Runtime-only fixtures keep fake keystores and private-key headers
# out of the tracked repository.

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CHECK="$REPO_ROOT/scripts/check-mobile-hygiene.sh"
FIXTURES="$REPO_ROOT/tests/fixtures/hygiene"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

fail() {
  echo "Hygiene fixture test FAILED: $*" >&2
  exit 1
}

# 1. A clean project passes.
if ! bash "$CHECK" "$FIXTURES/safe" >"$TMP_DIR/safe.out" 2>&1; then
  cat "$TMP_DIR/safe.out" >&2
  fail "safe fixture should pass"
fi
grep -q "Mobile hygiene check passed" "$TMP_DIR/safe.out" || fail "safe fixture did not report success"

# 2. An unsafe project fails and reports every expected rule.
cp -R "$FIXTURES/unsafe" "$TMP_DIR/unsafe"
: > "$TMP_DIR/unsafe/android/app/release.keystore"
set +e
bash "$CHECK" "$TMP_DIR/unsafe" >"$TMP_DIR/unsafe.out" 2>&1
unsafe_status=$?
set -e
if [[ "$unsafe_status" -eq 0 ]]; then
  cat "$TMP_DIR/unsafe.out" >&2
  fail "unsafe fixture should fail"
fi
for rule in HYG001 HYG003 HYG004 HYG005 HYG006 HYG007 HYG008; do
  if ! grep -q "$rule" "$TMP_DIR/unsafe.out"; then
    cat "$TMP_DIR/unsafe.out" >&2
    fail "unsafe fixture did not report $rule"
  fi
done

# 3. A private key block is detected without storing a key-like string in Git.
mkdir -p "$TMP_DIR/key/ios"
{
  printf '%s' '-----BEGIN '
  printf '%s' 'PRIVATE KEY-----'
  printf '\nMIIBdemo\n'
} > "$TMP_DIR/key/ios/leak.txt"
set +e
bash "$CHECK" "$TMP_DIR/key" >"$TMP_DIR/key.out" 2>&1
key_status=$?
set -e
if [[ "$key_status" -eq 0 ]] || ! grep -q "HYG002" "$TMP_DIR/key.out"; then
  cat "$TMP_DIR/key.out" >&2
  fail "private key fixture should report HYG002"
fi

echo "Hygiene guardrail tests passed: safe fixture clean; unsafe fixture reported HYG001-HYG008 as expected"
