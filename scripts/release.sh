#!/bin/bash
# Cuts a release: test, build, notarize, package, publish.
#
#   ./scripts/release.sh 0.2.0        (or: make release VERSION=0.2.0)
#
# Everything that can be checked locally is checked before anything irreversible happens, because
# the irreversible parts — a pushed tag, a published release — are annoying to undo. The one
# confirmation prompt is immediately before publishing.
#
# Order matters: the app is notarized and stapled *first*, then the package and zip are built from
# the stapled bundle. Done the other way round, the copy inside the installer would carry no ticket
# and would still need a network to pass Gatekeeper.
#
# In-app updates: the zip is EdDSA-signed with Sparkle's sign_update (private key in the login
# keychain) into update.json, which is attached to the release. The update host mirrors releases that
# carry one into the feed named by SUFeedURL, usually within five minutes.
#
#   SNAPPER_NOTARY_PROFILE   notarytool keychain profile, if not "snapper-notary"
#   UPDATE_MANIFEST_TOOL     where make_update_manifest.py lives
#   UPDATE_HOST              ssh host of the update server, to publish at once instead of waiting
set -euo pipefail

VERSION="${1:-$(cat VERSION 2>/dev/null || true)}"
NAME="Snapper"
DIST="dist"
APP="$DIST/$NAME.app"
PROFILE="${SNAPPER_NOTARY_PROFILE:-snapper-notary}"
MANIFEST_TOOL="${UPDATE_MANIFEST_TOOL:-$HOME/.claude/skills/distribute/updates-host/make_update_manifest.py}"

bold() { printf '\n\033[1m%s\033[0m\n' "$1"; }
ok()   { printf '  \033[32m✓\033[0m %s\n' "$1"; }
bad()  { printf '  \033[31m✗\033[0m %s\n' "$1"; }
die()  { printf '\033[31m%s\033[0m\n' "$1" >&2; exit 1; }

[ -n "$VERSION" ] || die "Usage: $0 <version>   e.g. $0 0.2.0"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?$ ]] \
  || die "'$VERSION' is not a version. Use MAJOR.MINOR.PATCH, optionally with a -beta.1 suffix."

TAG="v$VERSION"
PKG="$DIST/$NAME-$VERSION.pkg"
ZIP="$DIST/$NAME-$VERSION.zip"
SUMS="$DIST/$NAME-$VERSION-checksums.txt"
MANIFEST="$DIST/update.json"

# ---------------------------------------------------------------- preflight

bold "==> preflight"

command -v gh >/dev/null || die "The GitHub CLI is not installed. brew install gh"
gh auth status >/dev/null 2>&1 || die "Not logged in to GitHub. Run: gh auth login"
ok "GitHub CLI authenticated"

git rev-parse --git-dir >/dev/null 2>&1 || die "Not a git repository."

if [ -n "$(git status --porcelain)" ]; then
  bad "the working tree has uncommitted changes"
  git status --short | sed 's/^/    /'
  die "Commit or stash them first — a release should be reproducible from its tag."
fi
ok "working tree clean"
# What gets tagged, whatever is committed while the notarization round trips run.
COMMIT="$(git rev-parse HEAD)"

git rev-parse "$TAG" >/dev/null 2>&1 && die "Tag $TAG already exists. Bump the version or delete the tag."
gh release view "$TAG" >/dev/null 2>&1 && die "Release $TAG already exists on GitHub."
ok "$TAG is unused"

FILE_VERSION="$(cat VERSION 2>/dev/null || true)"
if [ "$FILE_VERSION" != "$VERSION" ]; then
  bad "the VERSION file says '$FILE_VERSION' but you asked for '$VERSION'"
  die "Update the VERSION file and commit it, so the tag and the bundle agree."
fi
ok "VERSION file matches"

# The Developer ID keychain is named by path and kept out of the search list (see the Makefile).
DIST_KEYCHAIN="${DIST_KEYCHAIN:-$HOME/Library/Keychains/developer-id.keychain-db}"
find_ids() { { security find-identity -v -p "$1" "$DIST_KEYCHAIN"; security find-identity -v -p "$1"; } 2>/dev/null; }

DEVELOPER_ID="$(find_ids codesigning \
  | sed -n 's/.*"\(Developer ID Application: [^"]*\)".*/\1/p' | head -1)"
[ -n "$DEVELOPER_ID" ] \
  || die "No Developer ID Application certificate. Run: make developer-id"
ok "$DEVELOPER_ID"

# The package needs its own certificate. Checked here rather than after the tests and two
# notarization round trips have already run.
#
# It has to belong to the same team as the app's. The in-app updater refuses any package whose
# signing team differs from the running copy's, so a release whose installer is signed by another
# team would publish fine and then be rejected by every copy that tried to install it. With
# certificates from more than one team on this machine, the first one listed is not good enough.
APP_TEAM="$(printf '%s\n' "$DEVELOPER_ID" | sed -n 's/.*(\([A-Z0-9]*\))$/\1/p')"
[ -n "$APP_TEAM" ] || die "Could not read a team ID from '$DEVELOPER_ID'."
INSTALLER_IDS="$(find_ids basic \
  | sed -n 's/.*"\(Developer ID Installer: [^"]*\)".*/\1/p' | awk '!seen[$0]++')"
[ -n "$INSTALLER_IDS" ] \
  || die "No Developer ID Installer certificate — an unsigned package cannot be notarized. Run: make installer-id"
INSTALLER_ID="$(printf '%s\n' "$INSTALLER_IDS" \
  | awk -v suffix="($APP_TEAM)" 'substr($0, length($0) - length(suffix) + 1) == suffix { print; exit }')"
if [ -z "$INSTALLER_ID" ]; then
  bad "no Developer ID Installer certificate for team $APP_TEAM, which signs the app"
  printf '%s\n' "$INSTALLER_IDS" | sed 's/^/    found: /'
  die "The updater only installs packages signed by the app's own team. Run 'make installer-id' with the Apple account for team $APP_TEAM."
fi
ok "$INSTALLER_ID"

xcrun notarytool history --keychain-profile "$PROFILE" >/dev/null 2>&1 \
  || die "No notarization credentials for profile '$PROFILE'. Run: ./scripts/setup-notarization.sh"
ok "notarization credentials accepted"

# Checked up front: a locked keychain makes codesign wait behind a password dialog for as long as
# nobody is looking at the screen. (`security -i` exits 0 even when the unlock fails, so the helper
# reads its output instead.)
if [ -f "$DIST_KEYCHAIN" ]; then
  ./scripts/unlock-distribution-keychain.sh \
    || die "The saved password does not unlock $DIST_KEYCHAIN, so signing would hang."
  ok "signing keychain unlocked"
fi

# Without update.json the release would publish fine and never reach an installed copy.
[ -f "$MANIFEST_TOOL" ] || die "make_update_manifest.py not found at $MANIFEST_TOOL — set UPDATE_MANIFEST_TOOL."
ok "update manifest tool"

# ---------------------------------------------------------------- build

bold "==> tests"
make test

bold "==> build and sign"
rm -rf "$DIST"
make app VERSION="$VERSION"

bold "==> notarize the app"
./scripts/notarize.sh "$APP"

bold "==> package"
# Both artefacts are cut from the stapled bundle, so each carries the ticket.
rm -f "$ZIP"
# --norsrc --noextattr: otherwise ditto adds "._" files, which some unzip tools leave inside
# Sparkle.framework, and Gatekeeper then rejects the app for unsealed contents.
/usr/bin/ditto -c -k --norsrc --noextattr --keepParent "$APP" "$ZIP"
# Captured first: `grep -q` closing the pipe early would fail the pipeline under pipefail.
ZIP_LISTING="$(zipinfo -1 "$ZIP")"
if grep -q '/\._' <<<"$ZIP_LISTING"; then die "$ZIP contains ._ metadata files"; fi
ok "$ZIP ($(du -h "$ZIP" | cut -f1))"

INSTALLER_IDENTITY="$INSTALLER_ID" ./scripts/make-pkg.sh "$APP" "$VERSION"

bold "==> notarize the installer"
# The package is a separate signed object; a notarized app inside an un-notarized installer still
# makes Gatekeeper refuse the installer.
./scripts/notarize.sh "$PKG"

bold "==> checksums"
( cd "$DIST" && shasum -a 256 "$(basename "$PKG")" "$(basename "$ZIP")" > "$(basename "$SUMS")" )
sed 's/^/  /' "$SUMS"

# ---------------------------------------------------------------- notes

NOTES_FILE="$(mktemp)"
UPDATE_NOTES="$(mktemp)"
trap 'rm -f "$NOTES_FILE" "$UPDATE_NOTES"' EXIT

# Everything between this version's heading and the next one. The heading has to name exactly this
# version — `## 0.2.0` or `## [0.2.0]`, optionally followed by a date — compared as a string, not as
# a pattern: a prefix match would take 0.2.0's notes from `## 0.2.0-beta.1`, and the dots in a
# version are regex wildcards. Exits non-zero when there is no such heading.
changelog_section() {
  awk -v v="$1" '
    /^## / {
      if (found) exit
      heading = substr($0, 4)
      sub(/[[:space:]].*$/, "", heading)
      gsub(/^\[|\]$/, "", heading)
      if (heading == v) found = 1
      next
    }
    found { print }
    END { if (!found) exit 1 }
  ' CHANGELOG.md
}

if [ -f CHANGELOG.md ] && changelog_section "$VERSION" > "$NOTES_FILE"; then
  ok "notes taken from CHANGELOG.md"
else
  # Built from the commit log rather than with gh's --generate-notes: that flag cannot be combined
  # with --notes-file, and the install section below has to be in the notes either way.
  PREVIOUS_TAG="$(git describe --tags --abbrev=0 2>/dev/null || true)"
  {
    echo "## What's changed"
    echo
    if [ -n "$PREVIOUS_TAG" ]; then
      git log --no-merges --pretty='- %s' "$PREVIOUS_TAG..HEAD"
    else
      git log --no-merges --pretty='- %s'
    fi
  } > "$NOTES_FILE"
  ok "notes built from the commit log${PREVIOUS_TAG:+ since $PREVIOUS_TAG}"
fi

cp "$NOTES_FILE" "$UPDATE_NOTES"
cat >> "$NOTES_FILE" <<NOTES

## Install

Download **$(basename "$PKG")** and open it. The installer puts Snapper in /Applications.

The app is signed with a Developer ID and notarized by Apple, so it opens without a Gatekeeper
warning. On first launch, grant **Screen Recording** in System Settings → Privacy & Security →
Screen & System Audio Recording, then relaunch — macOS only applies that permission to a fresh
launch.

Requires macOS 26 or later.

\`$(basename "$ZIP")\` is the same build as a zip archive.
NOTES

# ---------------------------------------------------------------- in-app update

bold "==> sign the in-app update"
# From the notes as written in the changelog, before the install instructions are appended: someone
# updating in place needs none of those.
SIGN_UPDATE="$(find .build/artifacts -path '*Sparkle/bin/sign_update' -type f | head -1)"
[ -x "$SIGN_UPDATE" ] || die "Sparkle's sign_update not found under .build/artifacts."
python3 -I "$MANIFEST_TOOL" --version "$VERSION" \
  --build "$(plutil -extract CFBundleVersion raw "$APP/Contents/Info.plist")" \
  --min-os "$(plutil -extract LSMinimumSystemVersion raw "$APP/Contents/Info.plist")" \
  --notes-file "$UPDATE_NOTES" --asset "$ZIP:macos:sparkle" \
  --sparkle-sign --sign-update "$SIGN_UPDATE" -o "$MANIFEST"
ok "$MANIFEST"

# ---------------------------------------------------------------- publish

bold "==> ready to publish"
cat <<SUMMARY
  tag:     $TAG
  commit:  $(git rev-parse --short "$COMMIT") on $(git rev-parse --abbrev-ref HEAD)
  remote:  $(git remote get-url origin 2>/dev/null || echo "none")
  assets:  $(basename "$PKG")
           $(basename "$ZIP")
           $(basename "$SUMS")
           $(basename "$MANIFEST")

This pushes the tag and publishes a public release. Both are visible immediately, and installed copies
are offered the update as soon as the feed picks it up.
SUMMARY
read -r -p "  Publish? [y/N] " reply
[[ "$reply" =~ ^[Yy]$ ]] || die "Stopped. Nothing was pushed; the artefacts are in $DIST/."

bold "==> tagging"
git tag -a "$TAG" -m "$NAME $VERSION" "$COMMIT"
git push origin "$TAG"
ok "pushed $TAG"

bold "==> publishing"
RELEASE_ARGS=(
  "$TAG"
  --title "$NAME $VERSION"
  --notes-file "$NOTES_FILE"
  --verify-tag
)
# A version with a suffix — 0.3.0-beta.1 — is published as a pre-release, which is exactly what
# the updater's "Include pre-releases" setting filters on.
case "$VERSION" in *-*) RELEASE_ARGS+=(--prerelease) ;; esac
RELEASE_ARGS+=("$PKG" "$ZIP" "$SUMS" "$MANIFEST")

gh release create "${RELEASE_ARGS[@]}"

echo
printf '\033[32mreleased %s\033[0m\n' "$TAG"
gh release view "$TAG" --json url --jq .url
echo
if [ -n "${UPDATE_HOST:-}" ]; then
  ssh "$UPDATE_HOST" 'sudo systemctl start app-updates-mirror' \
    || echo "could not reach $UPDATE_HOST; the feed picks the release up within five minutes anyway"
fi
echo "Verify the update feed has it:"
echo "  $APP/Contents/MacOS/$NAME --update-check"
