#!/bin/bash
# Unlocks the Developer ID keychain before signing, from the password saved by
# setup-developer-id.sh. Fails loudly instead of letting codesign wait behind a password dialog.
#
# The keychain is named by its full path and kept OUT of the keychain search list: on macOS 27 a
# keychain that is in the search list at login rejects its own password for the rest of that login
# session. Callers pass --keychain to codesign/productbuild instead.
#
# The password goes to `security -i` on stdin, never as an argument, so `ps` never shows it.
# `security -i` exits 0 even when a command fails, so success is read from its output.
set -euo pipefail

KEYCHAIN="${DIST_KEYCHAIN:-$HOME/Library/Keychains/developer-id.keychain-db}"
PWFILE="${DIST_PW:-$HOME/Library/Application Support/com.zikopoulos.snapper/distribution/keychain-password}"

fail() { printf '\033[31m%s\033[0m\n' "$1" >&2; exit 1; }
[ -f "$KEYCHAIN" ] || fail "No Developer ID keychain at $KEYCHAIN (set DIST_KEYCHAIN)."
[ -f "$PWFILE" ]   || fail "No keychain password file at $PWFILE (set DIST_PW)."
case "$KEYCHAIN" in *[[:space:]]*) fail "The keychain path must not contain spaces." ;; esac

out="$(printf 'unlock-keychain -p %s %s\n' "$(cat "$PWFILE")" "$KEYCHAIN" | security -i 2>&1 | grep -v -- ' -p ' || true)"
if printf '%s' "$out" | grep -q -i -E 'not correct|returned|error'; then
  fail "The saved password does not unlock $KEYCHAIN. Is it in the keychain search list? (security list-keychains -d user)"
fi
